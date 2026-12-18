import AmooCore
import Foundation
import IOSDriver

// MARK: - REPL startup options

struct REPLOptions {
    var port: Int
    var deviceHint: String?
    var platform: Platform?
}

/// Why `args` cannot start the interactive REPL, nil when they can.
///
/// The REPL takes only `--port`, `--device` and `--platform`, each with a value. Anything else is
/// refused rather than ignored: a leading flag such as `amoo --json device --runtime-id <id> …`
/// used to fall through to here, drop the runtime and drive whichever simulator was booted.
func replArgumentsError(_ args: [String]) -> String? {
    let valueFlags: Set = ["--port", "--device", "--platform"]
    var index = 0
    while index < args.count {
        let token = args[index]
        guard token.hasPrefix("-") else {
            return "amoo: unexpected argument '\(token)' before the subcommand.\n"
                + "Global flags go after the subcommand, not before it: put the subcommand first, e.g. "
                + "`amoo device --json --runtime-id <id> <tool>`."
        }
        if token == "--runtime-id" || token.hasPrefix("--runtime-id=") {
            return "amoo: --runtime-id is not an option of the interactive mode and is never ignored. "
                + "Put the subcommand first, e.g. `amoo device --json --runtime-id <id> <tool>`."
        }
        guard valueFlags.contains(token) else {
            return "amoo: unknown option '\(token)' for the interactive mode "
                + "(it takes only --port, --device and --platform). "
                + "If it belongs to a subcommand, put the subcommand first, "
                + "e.g. `amoo device --json --runtime-id <id> <tool>`."
        }
        guard index + 1 < args.count, !args[index + 1].hasPrefix("-") else {
            return "amoo: \(token) needs a value."
        }
        index += 2
    }
    return nil
}

/// The usage error that stops `args` from starting the interactive REPL (exit 64), nil when it may start.
func replStartRefusal(args: [String], isInteractiveTerminal: Bool) -> CLIResult? {
    if let problem = replArgumentsError(args) {
        return CLIResult(output: problem + "\n\n" + renderCLIHelp(), exitCode: 64)
    }
    guard isInteractiveTerminal else {
        return CLIResult(
            output: "amoo: the interactive mode needs a terminal. "
                + "Pass a subcommand, e.g. `amoo device --json --runtime-id <id> <tool>`.\n\n" + renderCLIHelp(),
            exitCode: 64
        )
    }
    return nil
}

func parseREPLOptions(args: [String]) -> REPLOptions {
    var port: Int?
    var deviceHint: String?
    var platform: Platform?
    var remaining = args

    while let first = remaining.first, first.hasPrefix("--") {
        switch first {
        case "--port":
            remaining.removeFirst()
            if let value = remaining.first, let parsed = Int(value) {
                port = parsed
                remaining.removeFirst()
            }
        case "--device":
            remaining.removeFirst()
            if let value = remaining.first {
                deviceHint = value
                remaining.removeFirst()
            }
        case "--platform":
            remaining.removeFirst()
            if let value = remaining.first {
                platform = Platform(rawValue: value.lowercased())
                remaining.removeFirst()
            }
        default:
            remaining.removeFirst()
        }
    }

    // Resolve default port based on explicit platform flag, or leave nil so REPL can
    // pick it up after device selection.
    let resolvedPort: Int = if let port {
        port
    } else if let platform {
        platform == .android ? 22088 : 22087
    } else {
        // will be overridden after device selection when Android is chosen
        22087
    }

    return REPLOptions(port: resolvedPort, deviceHint: deviceHint, platform: platform)
}

// MARK: - REPL mode entry point

func startREPLMode(args: [String]) async {
    var options = parseREPLOptions(args: args)
    let selector = PlatformDeviceSelector()

    let device: AvailableDevice
    do {
        device = try await selector.selectDevice(hint: options.deviceHint, platform: options.platform)
    } catch let error as DeviceSelectionError {
        print(error.description)
        return
    } catch {
        print("Device selection failed: \(error)")
        return
    }

    // Adjust port to match the selected platform when the user didn't explicitly set one
    if options.deviceHint == nil, args.allSatisfy({ $0 != "--port" }) {
        switch device.platform {
        case .ios:
            options.port = 22087
        case .android:
            options.port = 22088
        case .macos:
            options.port = CompanionConfig.defaultMacPort
        }
    }

    await runREPL(device: device, port: options.port)
}
