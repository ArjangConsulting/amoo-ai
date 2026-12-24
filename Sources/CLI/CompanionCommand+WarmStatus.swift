import AmooCore
import Foundation
import ProcessRunner

// Split from CompanionCommand.swift to keep that file under the length limit.

func runIOSCompanionWarm(
    options: CompanionCommandOptions,
    processRunner: any ProcessRunner = SystemProcessRunner()
) async -> CLIResult {
    let config = CompanionConfig(
        port: options.port ?? CompanionConfig.defaultPort,
        companionDir: options.companionDir,
        deviceUDID: options.deviceID,
        readyTimeoutSeconds: options.readyTimeoutSeconds ?? CompanionConfig.readyTimeoutFromEnvironment(),
        targetAppID: options.appID
    )
    let store = CompanionStatusStore(companionDir: config.companionDir)
    let device = config.deviceUDID
    let port = config.port
    store.write(warmRecord(.building, platform: "ios", device: device, port: port, detail: "building bundle"))
    let manager = CompanionManager(processRunner: processRunner)
    do {
        try await manager.install(config: config, force: options.force)
        let reachable = await isCompanionReady(host: config.host, port: port)
        let phase: CompanionPhase = reachable ? .ready : .built
        let detail = reachable ? "companion API responding on port \(port)" : nil
        store.write(warmRecord(phase, platform: "ios", device: device, port: port, detail: detail))
        print(
            "companion warm: \(phase.rawValue) (ios, port \(port)). "
                + (reachable ? "" : "Run 'amoo companion start' to bring it up.")
        )
        return CLIResult(output: "", exitCode: 0)
    } catch {
        let message = (error as? CompanionError)?.description ?? "Companion warm failed: \(error)"
        store.write(warmRecord(.failed, platform: "ios", device: device, port: port, detail: message))
        return CLIResult(output: message, exitCode: 1)
    }
}

func runAndroidCompanionWarm(
    options: CompanionCommandOptions,
    processRunner: any ProcessRunner = SystemProcessRunner(),
    currentDirectory: String = FileManager.default.currentDirectoryPath
) async -> CLIResult {
    let companionDir = options.companionDir
        ?? AndroidCompanionConfig.defaultCompanionDir(currentDirectoryPath: currentDirectory)
    let config = AndroidCompanionConfig(
        port: options.port ?? AndroidCompanionConfig.defaultPort,
        companionDir: companionDir,
        serial: options.deviceID,
        readyTimeoutSeconds: options.readyTimeoutSeconds ?? AndroidCompanionConfig.readyTimeoutFromEnvironment()
    )
    let store = CompanionStatusStore(companionDir: config.companionDir)
    let device = config.serial ?? ""
    let port = config.port
    store.write(warmRecord(.building, platform: "android", device: device, port: port, detail: "building APKs"))
    let manager = AndroidCompanionManager(processRunner: processRunner)
    do {
        try await manager.install(config: config, force: options.force)
        let reachable = await isCompanionReady(host: config.host, port: port)
        let phase: CompanionPhase = reachable ? .ready : .built
        let detail = reachable ? "companion API responding on port \(port)" : nil
        store.write(warmRecord(phase, platform: "android", device: device, port: port, detail: detail))
        print(
            "companion warm: \(phase.rawValue) (android, port \(port)). "
                + (reachable ? "" : "Run 'amoo companion start' to bring it up.")
        )
        return CLIResult(output: "", exitCode: 0)
    } catch {
        let message = (error as? AndroidCompanionError)?.description ?? "Android companion warm failed: \(error)"
        store.write(warmRecord(.failed, platform: "android", device: device, port: port, detail: message))
        return CLIResult(output: message, exitCode: 1)
    }
}

func runIOSCompanionStatus(options: CompanionCommandOptions) async -> CLIResult {
    let config = CompanionConfig(
        port: options.port ?? CompanionConfig.defaultPort,
        companionDir: options.companionDir,
        deviceUDID: options.deviceID,
        targetAppID: options.appID
    )
    let manager = CompanionManager()
    return await companionStatusResult(
        platform: config.isMac ? "macos" : "ios",
        host: config.host,
        port: config.port,
        store: CompanionStatusStore(companionDir: config.companionDir),
        hasBuild: { manager.hasBuild(config: config) },
        isBuildCurrent: { manager.isBuildCurrent(config: config) },
        builtAt: { manager.builtAt(config: config) }
    )
}

func runAndroidCompanionStatus(
    options: CompanionCommandOptions,
    processRunner: any ProcessRunner = SystemProcessRunner(),
    currentDirectory: String = FileManager.default.currentDirectoryPath
) async -> CLIResult {
    let companionDir = options.companionDir
        ?? AndroidCompanionConfig.defaultCompanionDir(currentDirectoryPath: currentDirectory)
    let port: Int
    do {
        port = try await resolveAndroidCompanionPort(
            deviceID: options.deviceID,
            explicitPort: options.port,
            processRunner: processRunner
        )
    } catch {
        return CLIResult(output: "Companion status failed: \(error)", exitCode: 1)
    }
    let config = AndroidCompanionConfig(
        port: port,
        companionDir: companionDir,
        serial: options.deviceID
    )
    let manager = AndroidCompanionManager(processRunner: processRunner)
    return await companionStatusResult(
        platform: "android",
        host: config.host,
        port: config.port,
        store: CompanionStatusStore(companionDir: config.companionDir),
        hasBuild: { manager.hasBuild(config: config) },
        isBuildCurrent: { manager.isBuildCurrent(config: config) },
        builtAt: { manager.builtAt(config: config) }
    )
}

/// Shared status resolution: a live companion always wins, then an unfinished or failed `warm`;
/// otherwise the build on disk decides between `built`, `stale` and `not_started`. `companion build`
/// and `make companion-build` write no `warm` record, so the disk is what tells their result.
///
/// - Parameters:
///   - hasBuild: asks the companion manager whether a build exists. Without it, only a `warm` record
///     says so.
///   - isBuildCurrent: asks the companion manager whether that build is up to date with its sources.
///     An older one is reported as `stale` instead of `built`.
///   - builtAt: asks the companion manager when that build was made. One made after a `warm` failed
///     answers for itself; the failure is history.
func companionStatusResult(
    platform: String,
    host: String,
    port: Int,
    store: CompanionStatusStore,
    hasBuild: (@Sendable () -> Bool)? = nil,
    isBuildCurrent: (@Sendable () -> Bool)? = nil,
    builtAt: (@Sendable () -> Date?)? = nil
) async -> CLIResult {
    let reachable = await isCompanionReady(host: host, port: port)
    let record = store.read()
    let phase: CompanionPhase
    let detail: String?
    if reachable {
        phase = .ready
        detail = "companion API responding on port \(port)"
    } else if let record, ![.ready, .built].contains(record.phase), !isOutdatedFailure(record, builtAt: builtAt?()) {
        phase = record.phase
        detail = record.detail
    } else if !(hasBuild?() ?? (record != nil)) {
        phase = .notStarted
        detail = nil
    } else if isBuildCurrent?() == false {
        phase = .stale
        detail = "bundle was built, but the companion sources changed since; a start uses it as it is"
            + " (run 'amoo companion build --platform \(platform)' to update it)"
    } else {
        phase = .built
        detail = "bundle built; call start_session to launch and bind the app"
    }
    let line = "companion status: \(phase.rawValue)"
        + (detail.map { " — \($0)" } ?? "")
        + " (\(platform), port \(port))"
    return CLIResult(output: line, exitCode: phase.exitCode)
}

/// Whether `record` tells of a failure that a build made since has overtaken. The record's time is kept in
/// whole seconds, so a build made within the same second may still be the one that failed.
private func isOutdatedFailure(_ record: CompanionStatusRecord, builtAt: Date?) -> Bool {
    guard record.phase == .failed, let builtAt else { return false }
    return builtAt >= record.updatedAt.addingTimeInterval(1)
}
