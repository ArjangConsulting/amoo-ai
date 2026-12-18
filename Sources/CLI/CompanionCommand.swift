import AmooCore
import Foundation
import GradleKit
import IOSDriver
import ProcessRunner
import SwiftyShell
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

// MARK: - Parsing

enum CompanionPlatform: String {
    case ios
    case android
    /// This Mac's desktop. Runs the iOS companion paths with the Mac's device id and port.
    case macos
}

struct CompanionCommandOptions {
    var action: CompanionAction
    var platform: CompanionPlatform
    var deviceID: String
    var companionDir: String?
    var force: Bool
    /// Bundle ID / package name of the app under test, bound as the gesture target.
    var appID: String?
    /// Seconds to wait for the companion to start listening. `nil` uses the platform default.
    var readyTimeoutSeconds: Int?
    /// Port the companion listens on. `nil` uses the platform default. A second simulator needs its
    /// own port: one companion per port, and each serves exactly one device.
    var port: Int?
    /// `start` only: hand the process to a background process and return once the companion is ready.
    var detach = false
    /// `stop` only: stop every registered companion instead of one matched by `--port` / `--device`.
    var all = false
    /// `start --platform macos` only: how input reaches the app. `nil` is foreground.
    var macInput: MacInputMode?
}

enum CompanionAction {
    /// Compile the companion from its sources: the only command that builds one. Starts never do.
    case build
    case install
    case start
    /// Build + install the companion test bundle now (the slow, minutes-long part) without
    /// holding a process open, so a later `start` / `start_session` only has to launch and wait.
    case warm
    /// Report where a `warm` is (building / built / ready / failed / not_started) without blocking.
    case status
    /// List the companions started with `start`, with pid, port, device and state.
    case list
    /// Stop the companion(s) matching `--port` / `--device` without touching the others.
    case stop
}

enum CompanionCommandParseError: Error, CustomStringConvertible {
    case missingAction
    case unknownAction(String)
    case unknownPlatform(String)
    case invalidReadyTimeout(String)
    case invalidPort(String)
    case invalidMacInput(String)
    case macInputNeedsMac

    var description: String {
        switch self {
        case .missingAction:
            renderCompanionHelp()
        case let .unknownAction(action):
            "Unknown companion action '\(action)'. Run 'amoo companion' for usage."
        case let .unknownPlatform(p):
            "Unknown platform '\(p)'. Expected 'ios', 'android' or 'macos'."
        case let .invalidReadyTimeout(value):
            "--ready-timeout expects a positive number of seconds, got '\(value)'."
        case let .invalidPort(value):
            "--port expects a port number between 1 and 65535, got '\(value)'."
        case let .invalidMacInput(value):
            "--mac-input expects 'foreground' or 'background', got '\(value)'."
        case .macInputNeedsMac:
            "--mac-input applies to 'companion start --platform macos' only."
        }
    }
}

// One help literal; splitting it would only scatter the usage text.
// swiftlint:disable:next function_body_length
func renderCompanionHelp() -> String {
    """
    Usage: amoo companion <action> [options]

    Actions:
      build      Compile the companion from its sources. Nothing else builds it: env up, flow,
                 device and start only install the newest existing build, and warn when it is
                 older than its sources. Skips an up-to-date build unless --force.
                 Options:
                   --platform ios|android|macos  Target platform (default: ios)
                   --device <id>           iOS: simulator whose destination to build for (default: booted)
                   --companion-dir <path>  Override companion app directory
                   --force                 Rebuild even when the build is current

      install    Install the newest existing companion build on a device/simulator
                 Options:
                   --platform ios|android|macos  Target platform (default: ios)
                   --device <id>           Simulator UDID or ADB serial (default: booted)
                   --port <port>           Port the companion listens on (default: ios 22087,
                                           android 22088). One companion serves one device, so a
                                           second simulator needs its own port.
                   --companion-dir <path>  Override companion app directory
                   --force                 Reinstall even when the device holds this build

      start      Install the newest existing build if needed, then run the companion and wait until it is
                 reachable, so `amoo device <tool>` can be used directly
                 Options:
                   --platform ios|android|macos  Target platform (default: ios)
                   --device <id>           Simulator UDID or ADB serial (default: booted)
                   --app <bundle-id>       App under test, bound as the gesture target
                   --port <port>           Port to listen on; pass the same to 'amoo device --port'
                   --companion-dir <path>  Override companion app directory
                   --force                 Restart and reinstall before starting
                   --mac-input foreground|background
                                           macOS only. background clicks, types and captures
                                           from the host (Accessibility, ScreenCaptureKit), so
                                           your cursor and the app you are using stay put;
                                           steps it cannot do run in the foreground with a
                                           warning. Needs Accessibility and Screen Recording
                                           for the app amoo runs in. Default: foreground.
                   --detach                Start the companion in the background and return once
                                           it is ready, printing its pid, port and log path.
                                           Stop it later with `kill <pid>`. Without it, start
                                           stays in the foreground holding the companion open.
                   --ready-timeout <secs>  How long to wait for the companion to listen
                                           (default: ios 300, android 180). xcodebuild is
                                           silent while it installs and boots the runner, so
                                           a slow first start looks identical to a hang.
                                           Also settable via AMOO_COMPANION_READY_TIMEOUT.

      warm       Install the existing companion bundle now without holding a process open.
                 Run it as step 0 (background it with '&'), poll 'companion status', then
                 'companion start'. Same --platform / --device / --port / --companion-dir /
                 --force options as install.

      status     Print one line: 'ready' (a companion is listening), 'built' (bundle ready,
                 not launched), 'stale' (built, but older than its sources: run 'companion build'),
                 'building' / 'launching' (a warm is in progress), 'failed', or 'not_started'.
                 Non-blocking. Exit code 0 = usable, 2 = in progress, 1 = needs action.
                 Same --platform / --device / --port / --companion-dir options.

      list       Show the companions started with `start` (pid, platform, port, state,
                 device, app). Reads a per-process record, so it only lists companions
                 started through `amoo companion start` / `--detach`.

      stop       Stop one companion without touching the others (other sessions' included).
                 Options:
                   --port <port>           Stop the companion listening on this port
                   --device <id>           Stop the companion serving this device
                   --all                   Stop every registered companion
                 One of --port, --device or --all is required; a bare `stop` does nothing.
    """
}

private struct CompanionCommandFlags {
    var platform: CompanionPlatform = .ios
    var deviceID = "booted"
    var companionDir: String?
    var force = false
    var appID: String?
    var readyTimeoutSeconds: Int?
    var port: Int?
    var detach = false
    var all = false
    var macInput: MacInputMode?
}

/// Consumes and returns the next token in `remaining`, if any, without failing when absent
/// (unrecognized-but-present flags with a missing value are silently ignored, matching the
/// original parser's leniency).
private func consumeOptionalValue(remaining: inout [String]) -> String? {
    guard let value = remaining.first else { return nil }
    remaining.removeFirst()
    return value
}

/// Applies a flag whose value must parse into something other than a plain string. Split out from
/// `applyCompanionFlag` so adding a validated flag does not push its switch over the complexity
/// limit; the plain string assignments stay where they read most clearly.
private func applyValidatedCompanionFlag(
    _ flag: String,
    value: String,
    flags: inout CompanionCommandFlags
) -> CompanionCommandParseError? {
    switch flag {
    case "--platform":
        guard let platform = CompanionPlatform(rawValue: value) else {
            return .unknownPlatform(value)
        }
        flags.platform = platform
    case "--ready-timeout":
        guard let seconds = Int(value), seconds > 0 else {
            return .invalidReadyTimeout(value)
        }
        flags.readyTimeoutSeconds = seconds
    case "--port":
        guard let port = Int(value), (1 ... 65535).contains(port) else {
            return .invalidPort(value)
        }
        flags.port = port
    case "--mac-input":
        guard let mode = MacInputMode(rawValue: value) else {
            return .invalidMacInput(value)
        }
        flags.macInput = mode
    default:
        break
    }
    return nil
}

/// Applies one `--flag [value]` token to `flags`, consuming its value from `remaining` when
/// present. Returns a parse error only for a recognized flag with an invalid value.
private func applyCompanionFlag(
    _ flag: String,
    remaining: inout [String],
    flags: inout CompanionCommandFlags
) -> CompanionCommandParseError? {
    switch flag {
    case "--platform", "--ready-timeout", "--port", "--mac-input":
        guard let value = consumeOptionalValue(remaining: &remaining) else { return nil }
        return applyValidatedCompanionFlag(flag, value: value, flags: &flags)
    case "--device":
        flags.deviceID = consumeOptionalValue(remaining: &remaining) ?? flags.deviceID
    case "--companion-dir":
        flags.companionDir = consumeOptionalValue(remaining: &remaining) ?? flags.companionDir
    case "--app":
        flags.appID = consumeOptionalValue(remaining: &remaining) ?? flags.appID
    case "--force":
        flags.force = true
    case "--detach":
        flags.detach = true
    case "--all":
        flags.all = true
    default:
        break
    }
    return nil
}

/// Consumes `--flag [value]` tokens from `remaining` until exhausted.
private func parseCompanionFlags(
    remaining: inout [String]
) -> Result<CompanionCommandFlags, CompanionCommandParseError> {
    var flags = CompanionCommandFlags()

    while !remaining.isEmpty {
        let flag = remaining.removeFirst()
        if let error = applyCompanionFlag(flag, remaining: &remaining, flags: &flags) {
            return .failure(error)
        }
    }

    return .success(flags)
}

func parseCompanionCommandOptions(
    args: [String]
) -> Result<CompanionCommandOptions, CompanionCommandParseError> {
    var remaining = args

    guard let actionStr = remaining.first else {
        return .failure(.missingAction)
    }
    remaining.removeFirst()

    let actions: [String: CompanionAction] = [
        "build": .build, "install": .install, "start": .start, "warm": .warm,
        "status": .status, "list": .list, "stop": .stop
    ]
    guard let action = actions[actionStr] else {
        return .failure(.unknownAction(actionStr))
    }

    let flags: CompanionCommandFlags
    switch parseCompanionFlags(remaining: &remaining) {
    case let .success(parsed): flags = parsed
    case let .failure(error): return .failure(error)
    }
    if flags.macInput != nil, action != .start || flags.platform != .macos {
        return .failure(.macInputNeedsMac)
    }

    return .success(
        CompanionCommandOptions(
            action: action,
            platform: flags.platform,
            deviceID: flags.deviceID,
            companionDir: flags.companionDir,
            force: flags.force,
            appID: flags.appID,
            readyTimeoutSeconds: flags.readyTimeoutSeconds,
            port: flags.port,
            detach: flags.detach,
            all: flags.all,
            macInput: flags.macInput
        )
    )
}

// MARK: - Execution

// A flat (action × platform) dispatch — four two-line cases, no branching logic worth extracting.
// swiftlint:disable:next cyclomatic_complexity function_body_length
func runCompanionCommand(
    options: CompanionCommandOptions,
    processRunner: any ProcessRunner = SystemProcessRunner(),
    currentDirectory: String = FileManager.default.currentDirectoryPath
) async -> CLIResult {
    switch options.action {
    case .build:
        await runCompanionBuild(options: options, processRunner: processRunner, currentDirectory: currentDirectory)
    case .install:
        switch options.platform {
        case .ios:
            await runIOSCompanionInstall(options: options, processRunner: processRunner)
        case .macos:
            await runIOSCompanionInstall(options: options.forMac(), processRunner: processRunner)
        case .android:
            await runAndroidCompanionInstall(
                options: options,
                processRunner: processRunner,
                currentDirectory: currentDirectory
            )
        }
    case .list:
        await runCompanionList()
    case .stop:
        await runCompanionStop(options: options)
    case .start where options.detach:
        await runDetachedCompanionStart(options: options)
    case .start:
        switch options.platform {
        case .ios:
            await runIOSCompanionStart(options: options, processRunner: processRunner)
        case .macos:
            await runIOSCompanionStart(options: options.forMac(), processRunner: processRunner)
        case .android:
            await runAndroidCompanionStart(
                options: options,
                processRunner: processRunner,
                currentDirectory: currentDirectory
            )
        }
    case .warm:
        switch options.platform {
        case .ios:
            await runIOSCompanionWarm(options: options, processRunner: processRunner)
        case .macos:
            await runIOSCompanionWarm(options: options.forMac(), processRunner: processRunner)
        case .android:
            await runAndroidCompanionWarm(
                options: options,
                processRunner: processRunner,
                currentDirectory: currentDirectory
            )
        }
    case .status:
        switch options.platform {
        case .ios:
            await runIOSCompanionStatus(options: options)
        case .macos:
            await runIOSCompanionStatus(options: options.forMac())
        case .android:
            await runAndroidCompanionStatus(
                options: options,
                processRunner: processRunner,
                currentDirectory: currentDirectory
            )
        }
    }
}

// MARK: - Start

/// Brings the companion up and leaves it running.
///
/// Without this, the only ways to start a companion were a session server + `start_session`, `chat`, and
/// the REPL — so anyone driving `amoo device <tool>` straight from a shell got a bare
/// "Connection refused" on port 22087 with nothing telling them what to run.
func runIOSCompanionStart(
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
    if let missing = macInputPermissionProblem(options) {
        return CLIResult(output: missing, exitCode: 1)
    }
    let manager = CompanionManager(processRunner: processRunner)
    let unregister = registerCompanionProcess(
        platform: options.platform,
        deviceID: options.deviceID,
        port: config.port,
        appID: options.appID,
        macInput: options.macInput
    )
    defer { unregister() }

    do {
        try await holdCompanion(
            start: { try await manager.ensureRunning(config: config, force: options.force) },
            announce: {
                let target = options.appID.map { " driving \($0)" } ?? ""
                let input = options.macInput == .background ? " with background input" : ""
                print("Companion ready on port \(config.port)\(target)\(input).")
                print("Holding it open — Ctrl-C to stop, or run this in the background.")
            },
            shutdown: { await manager.shutdown() },
            runnerExit: { await manager.waitForRunnerExit() },
            runnerUnavailable: { await manager.waitForRunnerUnavailable() }
        )
        return CLIResult(output: "", exitCode: 0)
    } catch is CancellationError {
        return CLIResult(output: "", exitCode: 0)
    } catch let error as CompanionError {
        return CLIResult(output: error.description, exitCode: 1)
    } catch {
        return CLIResult(output: "Companion start failed: \(error)", exitCode: 1)
    }
}

func runAndroidCompanionStart(
    options: CompanionCommandOptions,
    processRunner: any ProcessRunner = SystemProcessRunner(),
    currentDirectory: String = FileManager.default.currentDirectoryPath
) async -> CLIResult {
    let companionDir =
        options.companionDir
            ?? AndroidCompanionConfig.defaultCompanionDir(currentDirectoryPath: currentDirectory)
    let config = AndroidCompanionConfig(
        port: options.port ?? AndroidCompanionConfig.defaultPort,
        companionDir: companionDir,
        serial: options.deviceID,
        readyTimeoutSeconds: options.readyTimeoutSeconds
            ?? AndroidCompanionConfig.readyTimeoutFromEnvironment()
    )
    let manager = AndroidCompanionManager(processRunner: processRunner)
    let unregister = registerCompanionProcess(
        platform: .android, deviceID: options.deviceID, port: config.port, appID: options.appID
    )
    defer { unregister() }

    do {
        try await holdCompanion(
            start: { try await manager.ensureRunning(config: config, force: options.force) },
            announce: {
                print("Companion ready on port \(config.port).")
                print("Holding it open — Ctrl-C to stop, or run this in the background.")
            },
            shutdown: { await manager.shutdown() },
            runnerExit: { await manager.waitForRunnerExit() }
        )
        return CLIResult(output: "", exitCode: 0)
    } catch is CancellationError {
        return CLIResult(output: "", exitCode: 0)
    } catch let error as AndroidCompanionError {
        return CLIResult(output: error.description, exitCode: 1)
    } catch {
        return CLIResult(output: "Android companion start failed: \(error)", exitCode: 1)
    }
}

/// Why `--mac-input background` cannot start: the permissions background input lacks, or nil.
func macInputPermissionProblem(
    _ options: CompanionCommandOptions,
    input: any MacBackgroundInputting = SystemMacBackgroundInput()
) -> String? {
    guard options.macInput == .background else { return nil }
    let missing = input.missingPermissions()
    guard !missing.isEmpty else { return nil }
    return "--mac-input background needs \(missing.joined(separator: " and ")) for the app amoo runs in"
        + " (your terminal, or the app hosting your agent). Grant it in System Settings > Privacy & Security,"
        + " restart that app, and start the companion again; or start it without --mac-input."
}

extension CompanionCommandOptions {
    /// These options aimed at this Mac: its device id, and the Mac companion's port unless one was given.
    func forMac() -> Self {
        var options = self
        options.deviceID = MacHostBackend.deviceID
        options.port = port ?? CompanionConfig.defaultMacPort
        return options
    }
}
