import AmooCore
import Foundation
import ProcessRunner
import SwiftyShell
import SwiftyTerminal
import XcodeBuildKit
import XcodeGenKit

// MARK: - Configuration

struct CompanionConfig: Equatable {
    var buildMode: SessionBuildMode = .auto
    var bootSimulator = false
    var host: String
    var port: Int
    var companionDir: String
    var deviceUDID: String
    /// Selects Xcode's physical-device destination instead of the simulator destination.
    var isPhysicalDevice: Bool
    /// How long to wait for the runner to start listening.
    ///
    /// This is a wait on `xcodebuild test-without-building`, which installs the runner, boots it,
    /// and starts the XCUITest session before any of our code runs — and stays completely silent
    /// while it does, so there is no progress to watch. Measured on a warm simulator with the
    /// build already done, that takes well over a minute; the previous 30s default timed out every
    /// time and reported it as if the companion were broken. See `Self.defaultReadyTimeoutSeconds`.
    var readyTimeoutSeconds: Int
    /// Bundle ID of the app under test, handed to the runner so gestures resolve to it rather
    /// than to whatever happens to be frontmost when a command arrives.
    var targetAppID: String?

    /// The port an iOS companion listens on unless told otherwise.
    static let defaultPort = 22087

    init(
        host: String = "127.0.0.1",
        port: Int = Self.defaultPort,
        companionDir: String? = nil,
        deviceUDID: String,
        isPhysicalDevice: Bool = false,
        readyTimeoutSeconds: Int = Self.defaultReadyTimeoutSeconds,
        targetAppID: String? = nil
    ) {
        self.host = host
        self.port = port
        self.companionDir = companionDir ?? Self.defaultCompanionDir()
        self.deviceUDID = deviceUDID
        self.isPhysicalDevice = isPhysicalDevice
        self.readyTimeoutSeconds = readyTimeoutSeconds
        self.targetAppID = targetAppID
    }

    /// Generous on purpose: waiting too long only costs time on a genuinely broken run, whereas
    /// waiting too little reports a working companion as broken, which is what 30s did. Override
    /// with `amoo companion start --ready-timeout <seconds>` or `AMOO_COMPANION_READY_TIMEOUT`.
    static let defaultReadyTimeoutSeconds = 300

    /// Reads the `AMOO_COMPANION_READY_TIMEOUT` override, falling back to the default. A value
    /// that is not a positive integer is ignored rather than failing the launch.
    static func readyTimeoutFromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Int {
        guard let raw = environment["AMOO_COMPANION_READY_TIMEOUT"],
              let seconds = Int(raw), seconds > 0
        else { return defaultReadyTimeoutSeconds }
        return seconds
    }

    /// The companion lives next to the amoo installation, not next to whoever invoked it.
    ///
    /// This used to resolve against the current working directory, so every invocation from
    /// another project failed with "No project spec found at <that project>/CompanionApps/iOS" —
    /// a path the caller has no reason to have. The executable's own location is walked upward
    /// instead, with the CWD kept as a last resort for running out of a source checkout.
    static func defaultCompanionDir(
        executableURL: URL? = Bundle.main.executableURL,
        currentDirectoryPath: String = FileManager.default.currentDirectoryPath
    ) -> String {
        let fileManager = FileManager.default
        var searchRoots: [URL] = []

        // `CommandLine.arguments[0]` is often only "amoo" when invoked through PATH, which
        // incorrectly resolves relative to the caller's working directory. Bundle supplies the
        // actual executable URL for command-line tools, including Homebrew-style symlinks.
        if var executableDir = executableURL?
            .resolvingSymlinksInPath()
            .deletingLastPathComponent() {
            for _ in 0 ..< 6 {
                searchRoots.append(executableDir)
                executableDir.deleteLastPathComponent()
            }
        }
        searchRoots.append(URL(fileURLWithPath: currentDirectoryPath))

        for root in searchRoots {
            let candidate = root.appendingPathComponent("CompanionApps/iOS")
            if fileManager.fileExists(atPath: candidate.appendingPathComponent("project.yml").path) {
                return candidate.path
            }
        }

        return currentDirectoryPath + "/CompanionApps/iOS"
    }
}

// MARK: - Errors

enum CompanionError: Error, CustomStringConvertible {
    case buildFailed(String)
    case launchFailed(String)
    case readyTimeout(Int)
    case unsupportedPlatform
    case xcodegeneNotFound

    var description: String {
        switch self {
        case let .buildFailed(reason):
            "Companion build failed: \(reason)"
        case let .launchFailed(reason):
            "Companion launch failed: \(reason)"
        case let .readyTimeout(seconds):
            "Companion did not become reachable after \(seconds)s."
        case .unsupportedPlatform:
            "Companion management is only supported on macOS."
        case .xcodegeneNotFound:
            "xcodegen not found. Install it with: brew install xcodegen"
        }
    }
}

// MARK: - CompanionManager

final class CompanionManager: @unchecked Sendable {
    /// Companions this manager launched, keyed by device UDID. See `CompanionManager+Tracking.swift`.
    var running: [String: RunningCompanion] = [:]
    let stateLock = NSLock()
    /// Pending stops for idle companions, keyed by device UDID. See `scheduleIdleShutdown`.
    var pendingIdleShutdowns: [String: Task<Void, Never>] = [:]
    /// Companions an earlier amoo left running that a session here reused, keyed by device UDID. This
    /// manager did not launch them, but it took them over and so must end them. See `CompanionManager+HandOff.swift`.
    var adopted: [String: CompanionConfig] = [:]
    private let shellContext: ShellContext
    let processRunner: any ProcessRunner

    init(processRunner: any ProcessRunner = SystemProcessRunner()) {
        self.processRunner = processRunner
        shellContext = ShellContext(
            executor: ProcessRunnerCommandExecutor(processRunner: processRunner)
        )
    }

    // swiftlint:disable function_body_length - one linear startup lifecycle, timed phase by phase.
    /// Ensures the companion is running, launching the newest existing build. It never compiles one
    /// unless the caller asked for `build_mode=rebuild`: building belongs to `amoo companion build`.
    func ensureRunning(config: CompanionConfig, force: Bool = false) async throws {
        if force {
            await shutdown(deviceUDID: config.deviceUDID)
        }
        cancelIdleShutdown(deviceUDID: config.deviceUDID)
        await StartupProgress.report("Checking iOS companion")
        let phases = CompanionStartPhases.shared
        var phaseStart = ContinuousClock.now
        let bundled = hasBundledProducts(config: config)
        // Only an explicit rebuild compiles or replaces a running companion; staleness only warns.
        let sourcesChanged = config.buildMode == .rebuild
        let stale = !sourcesChanged && self.sourcesChanged(config: config, bundled: bundled)
        let own = tracked(deviceUDID: config.deviceUDID)
        phases.record("check", outcome: sourcesChanged ? "rebuild" : stale ? "stale" : "current", since: phaseStart)
        if stale {
            await announce(staleNotice(config: config, bundled: bundled))
        }
        if config.isPhysicalDevice, own?.config == config, !force, !sourcesChanged {
            print("Companion already running on physical device \(config.deviceUDID).")
            return
        }
        // A companion this manager launched for another device already owns the port: reusing it
        // would drive that device, and relaunching would collide with it.
        try refusePortHeldByAnotherDevice(config: config)
        if !force, !sourcesChanged, await isCompanionReady(host: config.host, port: config.port) {
            if own == nil {
                try await refuseOtherSimulatorsCompanion(config: config, processRunner: processRunner)
                adopt(config: config)
            }
            await StartupProgress.report("Reusing the iOS companion running on port \(config.port); not rebuilt")
            print("Companion already running on port \(config.port).")
            phases.record("runner", outcome: "reused", since: phaseStart)
            return
        }

        try await freePortForLaunch(config: config, ownedRunner: own != nil, force: force)

        async let simulatorReady: Void = prepareSimulator(config: config)
        let productsDir = companionProductsDirectory(config: config, bundled: bundled)
        var xctestrunPath = findXCTestRun(productsDir: productsDir, config: config)

        if !sourcesChanged, xctestrunPath == nil {
            throw CompanionError.buildFailed(Self.missingBuildMessage(config: config))
        }
        // `force` restarts and reinstalls; only an explicit rebuild compiles.
        if sourcesChanged {
            xctestrunPath = try await buildRecordingPhase(config: config)
        } else {
            await announce(bundled ? "Using the prebuilt iOS companion from \(productsDir)." : nil)
            phases.record("build", outcome: bundled ? "prebuilt" : "cached", since: .now)
        }

        guard let testrun = xctestrunPath else {
            throw CompanionError.buildFailed("No .xctestrun found after build.")
        }
        phases.recordIdentity(CompanionBuildIdentity(
            source: bundled ? "prebuilt" : "local",
            path: testrun,
            builtAt: CompanionBuildIdentity.timestamp(of: testrun),
            sourceCommit: CompanionSourceCommit.read(
                directory: bundled ? URL(fileURLWithPath: productsDir).deletingLastPathComponent().path
                    : config.companionDir + "/build"
            ),
            sourceFingerprint: bundled ? nil
                : CompanionBuildIdentity.recordedFingerprint(at: fingerprintPath(config: config)),
            stale: stale
        ))

        phaseStart = .now
        try await simulatorReady
        phases.record("simulator", outcome: "ready", since: phaseStart)
        phaseStart = .now
        let launchTestRun = try await signedTestRunIfNeeded(testrun, config: config)
        await StartupProgress.report("Launching iOS companion; Xcode may take several minutes")
        print("Starting companion on port \(config.port)...")
        try await launchCompanion(xctestrunPath: launchTestRun, config: config)

        // A physical device does not share the host's loopback interface. Session bootstrap
        // opens iproxy after xcodebuild has launched the runner, then performs a gRPC probe.
        if config.isPhysicalDevice {
            return
        }

        try await withSpinner("Waiting for companion on port \(config.port)") {
            try await waitUntilReachable(
                host: config.host,
                port: config.port,
                timeoutSeconds: config.readyTimeoutSeconds
            )
        }
        // xcodebuild installs the runner app as part of this launch; it cannot be split out.
        phases.record("launch", outcome: "launched", since: phaseStart)
        print(styled("Companion ready.", .bold, .green))
    }

    // swiftlint:enable function_body_length

    /// Returns once the runner this manager spawned exits, reporting its exit code and log.
    /// Never returns when this process spawned none — it is only attached to another process's
    /// companion, whose lifetime is not its to manage.
    func waitForRunnerExit() async {
        guard let entry = soleTracked() else {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
            return
        }
        let output = await entry.process.waitForExit()
        guard !Task.isCancelled else { return }
        let log = " Log: \(Self.launchLogPath(port: entry.config.port))"
        print(styled("Companion runner exited (code \(output.exitCode)).", .bold, .red) + log)
    }

    /// Detect a dead simulator API even when Xcode keeps its child process alive after a crash.
    /// Attached companions and physical-device tunnels are owned by a different lifecycle.
    func waitForRunnerUnavailable() async {
        let entry = soleTracked()
        await Self.watchOwnedRunner(ownsRunner: entry != nil, config: entry?.config)
    }

    // MARK: - Private

    func findXCTestRun(productsDir: String, config: CompanionConfig) -> String? {
        guard
            let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: productsDir),
                includingPropertiesForKeys: nil,
                options: .skipsSubdirectoryDescendants
            )
        else { return nil }

        let candidates = enumerator.compactMap { item -> URL? in
            guard let url = item as? URL, url.pathExtension == "xctestrun",
                  url.lastPathComponent.lowercased().contains(config.productPlatform)
            else { return nil }
            return url
        }
        return candidates.max(by: { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return left < right
        })?.path
    }

    func buildForTesting(config: CompanionConfig) async throws {
        #if os(macOS)
        let buildLock = try await CompanionBuildLock.acquire(directory: config.companionDir + "/build")
        defer { buildLock.release() }
        // Another process may have finished this exact build while we waited for the lock.
        if config.buildMode != .rebuild, sourceFingerprintMatches(config: config),
           findXCTestRun(productsDir: config.companionDir + "/build/Build/Products", config: config) != nil {
            return
        }
        // Hash before building so a source edit made during the build leaves the fingerprint stale.
        let fingerprint = currentSourceFingerprint(config: config)
        let genResult: ProcessResult
        do {
            genResult = try await XcodeGen(context: shellContext)
                .generate()
                .spec(config.companionDir + "/project.yml")
                .run()
                .processResult
        } catch let error as ShellError {
            if case .commandNotFound = error {
                throw CompanionError.xcodegeneNotFound
            }
            throw error
        }
        if genResult.exitCode != 0 {
            throw CompanionError.buildFailed("xcodegen failed: \(genResult.stderr)")
        }

        var build = XcodeBuild(context: shellContext)
            .buildForTesting()
            .project(config.companionDir + "/AmooCompanion.xcodeproj")
            .option(.scheme(config.scheme))
        if Self.buildsForAnySimulator(config) {
            // No simulator was named, so none is borrowed: another session may own the booted one, and
            // there may be none. Only the host's architecture is built, as for a named simulator.
            build = build.option(.destination(.generic(platform: .iOSSimulator)))
                .buildSetting("ARCHS", Self.hostArchitecture)
        } else {
            build = build.option(.destination(xcodeDestination(for: config, deviceUDID: config.deviceUDID)))
        }
        build = build.option(.derivedDataPath(config.companionDir + "/build"))
        let buildResult = try await build.run().processResult

        if buildResult.exitCode != 0 {
            let message = buildResult.stderr.isEmpty ? buildResult.stdout : buildResult.stderr
            throw CompanionError.buildFailed(message)
        }
        try await signSimulatorProducts(config: config)
        try writeSourceFingerprint(config: config, fingerprint: fingerprint)
        CompanionSourceCommit.record(companionDir: config.companionDir, directory: config.companionDir + "/build")
        #else
        _ = config
        throw CompanionError.unsupportedPlatform
        #endif
    }

    /// Whether a build of `config` needs no particular simulator.
    static func buildsForAnySimulator(_ config: CompanionConfig) -> Bool {
        !config.isPhysicalDevice && !config.isMac && (config.deviceUDID.isEmpty || config.deviceUDID == "booted")
    }

    #if arch(arm64)
    private static let hostArchitecture = "arm64"
    #else
    private static let hostArchitecture = "x86_64"
    #endif

    private func xcodeDestination(for config: CompanionConfig, deviceUDID: String) -> XcodeBuildDestinationSpecifier {
        if config.isMac {
            return XcodeBuildDestinationSpecifier("platform=macOS")
        }
        return .id(platform: config.isPhysicalDevice ? .iOS : .iOSSimulator, id: deviceUDID)
    }

    /// Turns the `booted` placeholder into a concrete simulator UDID.
    ///
    /// `booted` is `--device`'s default and is what `simctl` accepts, but `xcodebuild` has no such
    /// alias — it rejected `id=booted` outright and dumped its whole destination list, so every
    /// `amoo companion start` on the default device failed. Physical devices are always addressed
    /// by real UDID already, so only the simulator path needs resolving.
    private func resolvedDeviceUDID(for config: CompanionConfig) async throws -> String {
        guard config.isPhysicalDevice == false, !config.isMac,
              config.deviceUDID.isEmpty || config.deviceUDID == "booted"
        else { return config.deviceUDID }

        let json = try? await SimctlRunner(context: shellContext).listDevices()
        let booted = json.map(parseBootedDevices(json:)) ?? []
        guard let device = booted.first else {
            throw CompanionError.launchFailed(
                "No booted simulator found. Boot one (`xcrun simctl boot <udid>`) or pass"
                    + " `--device <udid>` — xcodebuild does not understand `--device booted`."
            )
        }
        if booted.count > 1 {
            print("Multiple booted simulators; using \(device.name) (\(device.udid)).")
            print("Pass --device <udid> to choose a different one.")
        }
        return device.udid
    }

    private func launchCompanion(xctestrunPath: String, config: CompanionConfig) async throws {
        #if os(macOS)
        let logPath = Self.launchLogPath(port: config.port)
        try Data().write(to: URL(fileURLWithPath: logPath), options: .atomic)

        let deviceUDID = try await resolvedDeviceUDID(for: config)

        do {
            let process = try await XcodeBuild(context: shellContext)
                .testWithoutBuilding()
                .option(.xctestrun(xctestrunPath))
                .option(.destination(xcodeDestination(for: config, deviceUDID: deviceUDID)))
                .option(.onlyTesting("\(config.testBundle)/CompanionRunner/testRunCompanion"))
                .option(.testTimeoutsEnabled(false))
                // xcodebuild does NOT forward its own environment into the test runner process:
                // only `TEST_RUNNER_`-prefixed variables cross that boundary, arriving with the
                // prefix stripped. The unprefixed pair is kept for any path that execs the runner
                // directly. This was silently broken for COMPANION_PORT too — unnoticed only
                // because the value it failed to deliver matched the runner's default.
                .env("TEST_RUNNER_COMPANION_PORT", String(config.port))
                .env("TEST_RUNNER_COMPANION_TARGET_APP", config.targetAppID ?? "")
                .env("COMPANION_PORT", String(config.port))
                .env("COMPANION_TARGET_APP", config.targetAppID ?? "")
                // The file is freshly created above; use append for both streams so SwiftyShell
                // can safely share one destination without competing overwrite handles.
                .stdout(.file(path: logPath, append: true))
                .stderr(.file(path: logPath, append: true))
                .spawn(teardown: .graceful)
            track(RunningCompanion(process: process, config: config))
        } catch {
            throw CompanionError.launchFailed(error.localizedDescription)
        }
        #else
        _ = xctestrunPath
        _ = config
        throw CompanionError.unsupportedPlatform
        #endif
    }

    private func waitUntilReachable(host: String, port: Int, timeoutSeconds: Int) async throws {
        let started = Date()
        let deadline = started.addingTimeInterval(Double(timeoutSeconds))
        while Date() < deadline {
            if await isCompanionReady(host: host, port: port) {
                return
            }
            // A warm launch is ready within a few seconds, so poll tightly there; a cold one takes
            // long enough that the coarser interval costs nothing.
            let early = Date().timeIntervalSince(started) < 10
            try await Task.sleep(for: .milliseconds(early ? 100 : 500))
        }
        let logPath = Self.launchLogPath(port: port)
        if let log = try? String(contentsOfFile: logPath, encoding: .utf8), !log.isEmpty {
            print("--- companion launch log (last 3000 chars) ---")
            print(log.suffix(3000))
            print("----------------------------------------------")
        }
        throw CompanionError.readyTimeout(timeoutSeconds)
    }
}

extension CompanionManager {
    /// One log per port: companions for different devices run side by side, and a shared file let
    /// each launch truncate the other's output — leaving nothing to read when a runner died.
    static func launchLogPath(port: Int) -> String {
        NSTemporaryDirectory() + "companion-launch-\(port).log"
    }
}
