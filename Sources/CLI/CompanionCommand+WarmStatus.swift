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
        platform: "ios",
        host: config.host,
        port: config.port,
        store: CompanionStatusStore(companionDir: config.companionDir),
        isBuildCurrent: { manager.isBuildCurrent(config: config) }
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
        isBuildCurrent: { manager.isBuildCurrent(config: config) }
    )
}

/// Shared status resolution: a live companion always wins; otherwise report the last `warm` record.
///
/// - Parameter isBuildCurrent: asks the companion manager whether a start would reuse the existing
///   build. A "built" record the manager would rebuild is reported as `stale` instead, so `status`
///   never promises a quick start that `start` then spends a build on.
func companionStatusResult(
    platform: String,
    host: String,
    port: Int,
    store: CompanionStatusStore,
    isBuildCurrent: (@Sendable () -> Bool)? = nil
) async -> CLIResult {
    let reachable = await isCompanionReady(host: host, port: port)
    let record = store.read()
    let phase: CompanionPhase
    let detail: String?
    if reachable {
        phase = .ready
        detail = "companion API responding on port \(port)"
    } else if let record {
        let recorded: CompanionPhase = record.phase == .ready ? .built : record.phase
        if recorded == .built, isBuildCurrent?() == false {
            phase = .stale
            detail = "bundle was built, but the companion sources changed since; the next start rebuilds it"
                + " (run 'amoo companion warm' to rebuild ahead of time)"
        } else {
            phase = recorded
            detail = phase == .built ? "bundle built; call start_session to launch and bind the app" : record.detail
        }
    } else {
        phase = .notStarted
        detail = nil
    }
    let line = "companion status: \(phase.rawValue)"
        + (detail.map { " — \($0)" } ?? "")
        + " (\(platform), port \(port))"
    return CLIResult(output: line, exitCode: phase.exitCode)
}
