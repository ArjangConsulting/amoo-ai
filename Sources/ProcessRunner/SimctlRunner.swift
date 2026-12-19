import AmooCore
import AmooLogging
import Foundation
import SwiftyShell
#if os(macOS)
import MobileDevices
import XcrunKit
#endif

public protocol SimctlRunning: Sendable {
    @discardableResult
    func run(_ arguments: [String]) async throws -> ProcessResult

    // Device lifecycle
    func bootStatus(device: String) async throws
    func shutdown(device: String) async throws
    func listDevices() async throws -> String

    // App management
    func install(device: String, appPath: String) async throws
    func launch(
        device: String,
        appID: String,
        arguments: [String],
        environment: [String: String]
    ) async throws
    func terminate(device: String, appID: String) async throws
    func uninstall(device: String, appID: String) async throws
    func listApps(device: String) async throws -> String

    // Capture
    func screenshot(device: String, format: ImageFormat) async throws -> Data
    func startRecording(device: String, outputPath: String) async throws -> Int32
    func stopRecording(pid: Int32) async throws

    // Configuration
    func setPermission(device: String, action: String, permission: String, appID: String) async throws
    func setLocation(device: String, latitude: Double, longitude: Double) async throws
    func clearLocation(device: String) async throws
    func setAppearance(device: String, appearance: Appearance) async throws
    func openURL(device: String, url: String) async throws

    /// App inspection
    func listInstalledAppIDs(device: String) async throws -> [String]

    /// The simulator's unified log in compact style, through `simctl spawn <device> log show`:
    /// entries matching `predicate` over `last`, a `log show --last` value such as `2m` or `boot`.
    /// The process is stopped after `timeoutSeconds`.
    func showLog(device: String, predicate: String, last: String, timeoutSeconds: TimeInterval) async throws -> String
}

/// `simctl spawn <device> log show` arguments for ``SimctlRunning/showLog(device:predicate:last:timeoutSeconds:)``.
func showLogArguments(device: String, predicate: String, last: String) -> [String] {
    ["spawn", device, "log", "show", "--last", last, "--style", "compact", "--predicate", predicate]
}

public extension SimctlRunning {
    /// Runs through ``run(_:)``, which has no process deadline; ``SimctlRunner`` bounds it.
    func showLog(
        device: String,
        predicate: String,
        last: String,
        timeoutSeconds _: TimeInterval
    ) async throws -> String {
        try await run(showLogArguments(device: device, predicate: predicate, last: last)).stdout
    }
}

#if os(macOS)
public struct SimctlRunner: SimctlRunning {
    private static let logger = AmooLogger.forType(Self.self)
    private let context: ShellContext

    public init(context: ShellContext = .init()) {
        self.context = context
    }

    private var simulators: SimulatorManager {
        SimulatorManager(shell: context)
    }

    @discardableResult
    public func run(_ arguments: [String]) async throws -> ProcessResult {
        guard let subcommand = arguments.first else {
            throw ProcessRunnerError.emptyCommand
        }

        do {
            return try await Simctl(context: context)
                .custom(subcommand, arguments: Array(arguments.dropFirst()))
                .run()
                .processResult
        } catch let error as ShellError {
            throw processRunnerError(
                error, command: (["xcrun", "simctl"] + arguments).joined(separator: " ")
            )
        }
    }

    // MARK: - Device Lifecycle

    /// Waits at most 60 seconds for boot, honoring shorter context and request deadlines. A named
    /// simulator that misses the window is shut down and booted once more, since a wedged boot
    /// recovers from a restart and not from a longer wait.
    public func bootStatus(device: String = "booted") async throws {
        do {
            try await bootStatusAttempt(device: device)
        } catch {
            let recoverable = error is ProcessRunnerError || error is ShellError
            let hasBudget = OperationDeadline.current.map { ContinuousClock.now < $0 } ?? true
            guard recoverable, device != "booted", !Task.isCancelled, hasBudget else {
                await StartupProgress.report("Simulator boot failed or timed out; inspect device state before retrying")
                throw error
            }
            Self.logger.info("Restarting simulator after a failed boot", context: "stage=boot_recovery")
            await StartupProgress.report("Simulator did not finish booting; shutting it down and booting again")
            try? await simulators.shutdown(device, timeout: OperationDeadline.remaining(cappedAt: .seconds(30)))
            do {
                try await bootStatusAttempt(device: device)
            } catch {
                await StartupProgress.report("Simulator boot failed twice; inspect device state before retrying")
                throw error
            }
        }
    }

    private func bootStatusAttempt(device: String) async throws {
        try Task.checkCancellation()
        if let deadline = OperationDeadline.current, ContinuousClock.now >= deadline {
            throw OperationDeadline.DeadlineExceeded()
        }
        let timeout = OperationDeadline.remaining(cappedAt: min(context.defaultTimeout ?? .seconds(60), .seconds(60)))
        Self.logger.info("Starting simulator boot", context: "stage=bootstatus")
        await StartupProgress.report("Booting simulator and waiting for readiness (at most 60 seconds)")
        do {
            _ = try await run(.custom("bootstatus", arguments: [device, "-b"]), timeout: timeout)
            Self.logger.info("Simulator boot completed", context: "stage=bootstatus")
            await StartupProgress.report("Simulator boot completed")
        } catch {
            Self.logger.error("Simulator boot failed", error: error, context: "stage=bootstatus")
            throw error
        }
    }

    public func shutdown(device: String = "booted") async throws {
        try await translatingMobileKitErrors { try await simulators.shutdown(device) }
    }

    /// Stays on the raw wrapper: the protocol returns simctl's JSON verbatim for the CLI's own
    /// parsers (`DeviceSelector`, `CompanionManager`, preflight), and `SimulatorManager.list`
    /// returns a lossy `[Simulator]` model, so delegating would change what callers receive.
    public func listDevices() async throws -> String {
        let result = try await run(.list(.devices, json: true, searchTerm: "available"))
        return result.stdout
    }

    // MARK: - App Management

    public func install(device: String, appPath: String) async throws {
        try await translatingMobileKitErrors { try await simulators.install(appAt: appPath, on: device) }
    }

    public func launch(
        device: String,
        appID: String,
        arguments: [String] = [],
        environment: [String: String] = [:]
    ) async throws {
        // `SimulatorManager` re-exports `environment` as `SIMCTL_CHILD_<KEY>` and passes
        // `--terminate-running-process`, so launching starts a fresh process as it does on a
        // physical device (devicectl's `--terminate-existing`) instead of re-activating a running
        // app that keeps its old state.
        _ = try await translatingMobileKitErrors {
            try await simulators.launch(
                bundleID: appID, on: device, arguments: arguments, environment: environment
            )
        }
    }

    public func terminate(device: String, appID: String) async throws {
        try await translatingMobileKitErrors { try await simulators.terminate(bundleID: appID, on: device) }
    }

    public func uninstall(device: String, appID: String) async throws {
        try await translatingMobileKitErrors { try await simulators.uninstall(bundleID: appID, from: device) }
    }

    public func listApps(device: String) async throws -> String {
        try await translatingMobileKitErrors { try await simulators.listApps(on: device) }
    }

    // MARK: - Capture

    public func screenshot(device: String, format: ImageFormat = .png) async throws -> Data {
        try await translatingMobileKitErrors {
            try await simulators.screenshot(device, format: format.simulatorFormat)
        }
    }

    public func startRecording(device: String, outputPath: String) async throws -> Int32 {
        try await translatingMobileKitErrors {
            try await simulators.startRecording(on: device, to: outputPath)
        }
    }

    public func stopRecording(pid: Int32) async throws {
        try await translatingMobileKitErrors { try await simulators.stopRecording(pid: pid) }
    }

    // MARK: - Configuration

    public func setPermission(device: String, action: String, permission: String, appID: String)
        async throws {
        guard let privacyAction = SimulatorPrivacyAction(rawValue: action) else {
            let supported = SimulatorPrivacyAction.allCases.map(\.rawValue).joined(separator: ", ")
            throw ProcessRunnerError.nonZeroExit(
                command: "xcrun simctl privacy \(device) \(action) \(permission) \(appID)",
                exitCode: 64,
                stderr: "Unknown permission action '\(action)'; expected one of: \(supported)."
            )
        }
        try await translatingMobileKitErrors {
            try await simulators.privacy(privacyAction, service: permission, bundleID: appID, on: device)
        }
    }

    public func setLocation(device: String, latitude: Double, longitude: Double) async throws {
        try await translatingMobileKitErrors {
            try await simulators.setLocation(latitude: latitude, longitude: longitude, on: device)
        }
    }

    public func clearLocation(device: String) async throws {
        try await translatingMobileKitErrors { try await simulators.clearLocation(on: device) }
    }

    public func setAppearance(device: String, appearance: Appearance) async throws {
        try await translatingMobileKitErrors {
            try await simulators.setAppearance(appearance.simulatorAppearance, on: device)
        }
    }

    public func openURL(device: String, url: String) async throws {
        try await translatingMobileKitErrors { try await simulators.openURL(url, on: device) }
    }

    // MARK: - App Inspection

    public func listInstalledAppIDs(device: String) async throws -> [String] {
        try await translatingMobileKitErrors { try await simulators.installedAppBundleIDs(on: device) }
    }

    // MARK: - Logs

    /// `log show` inside the simulator, stopped after `timeoutSeconds`: a wide window over a long
    /// uptime can take seconds, and a wedged simulator must not hold the caller.
    public func showLog(
        device: String,
        predicate: String,
        last: String,
        timeoutSeconds: TimeInterval
    ) async throws -> String {
        let arguments = showLogArguments(device: device, predicate: predicate, last: last)
        let command = SimctlCommand.custom("spawn", arguments: Array(arguments.dropFirst()))
        Self.logger.debug("Reading simulator log", context: "action=showLog device=\(device) last=\(last)")
        do {
            let result = try await run(command, timeout: .seconds(timeoutSeconds))
            Self.logger.debug("Simulator log read", context: "action=showLog device=\(device) last=\(last)")
            return result.stdout
        } catch {
            Self.logger.error(
                "Simulator log read failed", error: error, context: "action=showLog device=\(device) last=\(last)"
            )
            throw error
        }
    }

    private func run(_ command: SimctlCommand, timeout: Swift.Duration? = nil) async throws -> ProcessResult {
        do {
            var invocation = Simctl(context: context).command(command)
            if let timeout {
                invocation = invocation.timeout(timeout)
            }
            return try await invocation.run().processResult
        } catch let error as ShellError {
            throw processRunnerError(
                error, command: (["xcrun", "simctl"] + command.arguments).joined(separator: " ")
            )
        }
    }
}

private func processRunnerError(_ error: ShellError, command: String) -> Error {
    if case let .exitFailure(_, output) = error {
        return ProcessRunnerError.nonZeroExit(
            command: command, exitCode: output.exitCode, stderr: output.stderr
        )
    }
    return error
}

private extension ImageFormat {
    var simulatorFormat: SimulatorImageFormat {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        }
    }
}

private extension Appearance {
    var simulatorAppearance: SimulatorAppearance {
        switch self {
        case .light: .light
        case .dark: .dark
        }
    }
}

#else

/// `xcrun simctl` only exists on macOS (it ships with Xcode), and ShipItKit's `Simctl` command
/// builder is itself `#if os(macOS)`-gated. This stub keeps `SimctlRunner` linkable on Linux so
/// the rest of the CLI (which references the type unconditionally) still compiles there — every
/// call fails at runtime with a clear error instead of the binary failing to build at all, the
/// same pattern `preflight` already uses for other macOS-only tooling.
public struct SimctlRunner: SimctlRunning {
    public init(context: ShellContext = .init()) {}

    private func unsupported() -> Error {
        ProcessRunnerError.nonZeroExit(
            command: "xcrun simctl",
            exitCode: 127,
            stderr: "simctl is only available on macOS."
        )
    }

    @discardableResult
    public func run(_ arguments: [String]) async throws -> ProcessResult {
        throw unsupported()
    }

    public func bootStatus(device: String = "booted") async throws {
        throw unsupported()
    }

    public func shutdown(device: String = "booted") async throws {
        throw unsupported()
    }

    public func listDevices() async throws -> String {
        throw unsupported()
    }

    public func install(device: String, appPath: String) async throws {
        throw unsupported()
    }

    public func launch(
        device: String,
        appID: String,
        arguments: [String] = [],
        environment: [String: String] = [:]
    ) async throws {
        throw unsupported()
    }

    public func terminate(device: String, appID: String) async throws {
        throw unsupported()
    }

    public func uninstall(device: String, appID: String) async throws {
        throw unsupported()
    }

    public func listApps(device: String) async throws -> String {
        throw unsupported()
    }

    public func screenshot(device: String, format: ImageFormat = .png) async throws -> Data {
        throw unsupported()
    }

    public func startRecording(device: String, outputPath: String) async throws -> Int32 {
        throw unsupported()
    }

    public func stopRecording(pid: Int32) async throws {
        throw unsupported()
    }

    public func setPermission(device: String, action: String, permission: String, appID: String)
        async throws {
        throw unsupported()
    }

    public func setLocation(device: String, latitude: Double, longitude: Double) async throws {
        throw unsupported()
    }

    public func clearLocation(device: String) async throws {
        throw unsupported()
    }

    public func setAppearance(device: String, appearance: Appearance) async throws {
        throw unsupported()
    }

    public func openURL(device: String, url: String) async throws {
        throw unsupported()
    }

    public func listInstalledAppIDs(device: String) async throws -> [String] {
        throw unsupported()
    }
}

#endif
