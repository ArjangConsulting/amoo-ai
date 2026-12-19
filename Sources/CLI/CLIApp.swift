import AmooCore
import AmooTools
import AuditEngine
import Foundation
import StudioProtocol
import TestCodeGenerator
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct CLIResult: Sendable, Equatable {
    public var output: String
    public var exitCode: Int32

    public init(output: String, exitCode: Int32) {
        self.output = output
        self.exitCode = exitCode
    }
}

public struct CLIApp {
    /// The version reported by `amoo --version`.
    ///
    /// `AmooVersion.current` comes from Git locally and is stamped by release CI. Keeping the
    /// CLI on that shared value ensures every public protocol reports the same version.
    public static var versionString: String {
        AmooVersion.current
    }

    private let toolCatalog: ToolCatalog
    private let preflightChecker: any PreflightChecking
    private let auditRunner: any AuditRunning
    private let launchREPL: @Sendable ([String]) async -> Void
    private let isInteractiveTerminal: @Sendable () -> Bool

    /// - Parameter launchREPL: the interactive mode `amoo` enters when given only flags (no
    ///   subcommand). It selects a booted device and builds and starts a real companion on it, so
    ///   tests replace it.
    /// - Parameter isInteractiveTerminal: whether stdin is a terminal. Bare `amoo` enters the REPL only
    ///   when it is, so a client that spawns `amoo` over a pipe gets help instead of a hung process.
    public init(
        toolCatalog: ToolCatalog = .init(),
        preflightChecker: any PreflightChecking = DefaultPreflightChecker(),
        auditRunner: any AuditRunning = DefaultAuditRunner(),
        launchREPL: (@Sendable ([String]) async -> Void)? = nil,
        isInteractiveTerminal: (@Sendable () -> Bool)? = nil
    ) {
        self.toolCatalog = toolCatalog
        self.preflightChecker = preflightChecker
        self.auditRunner = auditRunner
        self.launchREPL = launchREPL ?? { await startREPLMode(args: $0) }
        self.isInteractiveTerminal = isInteractiveTerminal ?? { isatty(STDIN_FILENO) == 1 }
    }

    public func run(args: [String]) async -> CLIResult {
        // Pin the launched binary's identity before anything can rebuild it underneath us.
        _ = AmooBuildInfo.current
        if args.isEmpty {
            // Bare `amoo` is the interactive REPL — but only at a terminal. A client that spawns it
            // over a pipe (an old MCP registration) would otherwise hang a process that picks
            // whatever simulator is booted and builds a companion on it; it gets help instead.
            guard isInteractiveTerminal() else {
                return CLIResult(output: renderCLIHelp(), exitCode: 0)
            }
            await launchREPL(args)
            return CLIResult(output: "", exitCode: 0)
        }

        if args == ["--version"] {
            return CLIResult(output: Self.versionString, exitCode: 0)
        }

        if args == ["version", "--json"] || args == ["--version", "--json"] {
            return CLIResult(output: Self.versionJSON(AmooBuildInfo.current), exitCode: 0)
        }

        if args == ["version"] || args == ["--version", "--verbose"] {
            return CLIResult(output: Self.verboseVersion(AmooBuildInfo.current), exitCode: 0)
        }

        if isHelpToken(args.first) {
            return CLIResult(output: renderCLIHelp(), exitCode: 0)
        }

        if args.contains("--tools") {
            return CLIResult(output: toolCatalog.cliToolDefinitions().map(\.name).joined(separator: ","), exitCode: 0)
        }

        if let result = await dispatchSubcommand(args: args) {
            return result
        }

        // Only flags (`--platform ios --device …`) configure the interactive mode. A bare word is a
        // mistyped or not-yet-supported subcommand: say so instead of silently selecting a device
        // and starting a companion (which is also what crashed older builds on `amoo doctor`).
        if let first = args.first, !first.hasPrefix("-") {
            return CLIResult(
                output: "amoo: unknown command '\(first)'\n\n" + renderCLIHelp(),
                exitCode: 2
            )
        }

        // The REPL picks a device and builds a companion, so it starts only for flags it understands,
        // at a terminal. A misplaced global flag or `--runtime-id` must never end up here.
        let interactive = isInteractiveTerminal()
        if let refusal = replStartRefusal(args: args, isInteractiveTerminal: interactive) { return refusal }
        await launchREPL(args)
        return CLIResult(output: "", exitCode: 0)
    }

    // swiftlint:disable:next cyclomatic_complexity - one flat case per subcommand.
    private func dispatchSubcommand(args: [String]) async -> CLIResult? {
        let remaining = Array(args.dropFirst())
        switch args.first {
        case "capabilities": return runCapabilitiesCommand(remaining)
        case "preflight": return await handlePreflightCommand(remaining: remaining)
        case "device": return await handleDeviceCommand(remaining: remaining)
        case "companion": return await handleCompanionCommand(remaining: remaining)
        case "shots": return runShotsCommand(args: remaining)
        case "flow": return await handleFlowCommand(remaining: remaining)
        case "audit": return await handleAuditCommand(remaining: remaining)
        case "chat": return await handleChatCommand(remaining: remaining)
        case "mcp": return CLIResult(output: mcpRemovedMessage, exitCode: 64)
        case "studio": return await handleStudioCommand(remaining: remaining)
        case "generate": return handleGenerateCommand(remaining: remaining)
        case "env": return await handleEnvCommand(remaining: remaining)
        case "init": return await handleInitCommand(remaining: remaining)
        case "probe": return await handleProbeCommand(remaining: remaining)
        case "doctor": return await handleDoctorCommand(remaining: remaining)
        case "agent": return handleAgentCommand(remaining: remaining)
        case "usage": return await handleUsageCommand(remaining: remaining)
        case "config": return handleConfigCommand(remaining: remaining)
        case "credentials": return await handleCredentialsCommand(remaining: remaining)
        default: return nil
        }
    }

    private func handleGenerateCommand(remaining: [String]) -> CLIResult {
        if remaining.first == "context" {
            let commandArgs = Array(remaining.dropFirst())
            if isHelpRequest(commandArgs) {
                return CLIResult(output: renderGenerateContextHelp(), exitCode: 0)
            }
            do {
                return try runGenerateContextCommand(options: parseGenerateContextOptions(args: commandArgs))
            } catch let error as GeneratePlanParseError {
                return CLIResult(output: "\(error)\n\n\(renderGenerateContextHelp())", exitCode: 64)
            } catch {
                return CLIResult(output: String(describing: error), exitCode: 65)
            }
        }
        if remaining.first == "plan" {
            let commandArgs = Array(remaining.dropFirst())
            if isHelpRequest(commandArgs) {
                return CLIResult(output: renderGeneratePlanHelp(), exitCode: 0)
            }
            do {
                return try runGeneratePlanCommand(options: parseGeneratePlanOptions(args: commandArgs))
            } catch {
                return CLIResult(output: String(describing: error), exitCode: 64)
            }
        }
        guard remaining.first == "test" else {
            // Only an explicit help request succeeds; a missing or unknown subcommand is a usage error.
            return CLIResult(output: renderGenerateHelp(), exitCode: isHelpRequest(remaining) ? 0 : 64)
        }
        let commandArgs = Array(remaining.dropFirst())
        if isHelpRequest(commandArgs) {
            return CLIResult(output: renderGenerateHelp(), exitCode: 0)
        }
        do {
            let options = try parseGenerateTestOptions(args: commandArgs)
            let emitters = Self.makeCodeEmitters()
            return try runGenerateTestCommand(
                options: options,
                emitters: emitters
            )
        } catch {
            return CLIResult(output: String(describing: error), exitCode: 64)
        }
    }

    /// Every emitter `amoo generate test` and Studio can pick from. A macOS session emits XCUITest
    /// with pointer and scroll-wheel input, so it has its own entry rather than reusing iOS's.
    static func makeCodeEmitters() -> StudioCodeEmitters {
        var emitters = StudioCodeEmitters()
        emitters.register(XCUITestEmitter(), for: .init(platform: .ios))
        emitters.register(XCUITestEmitter(target: .macos), for: .init(platform: .macos))
        emitters.register(EspressoEmitter(), for: .init(platform: .android))
        emitters.register(ComposeEspressoEmitter(), for: .init(platform: .android, toolkit: .compose))
        return emitters
    }

    private func handleStudioCommand(remaining: [String]) async -> CLIResult {
        if isHelpRequest(remaining) {
            return CLIResult(output: "Usage: amoo studio serve", exitCode: 0)
        }
        guard remaining == ["serve"] else {
            return CLIResult(output: "Usage: amoo studio serve", exitCode: 64)
        }
        let workspace = LiveStudioDeviceWorkspace()
        let emitters = Self.makeCodeEmitters()
        let notifications = StudioNotificationCenter()
        let deviceLocks = StudioDeviceLocks()
        let toolExecutor = CLIStudioToolExecutor()
        let sessions = CLIStudioSessions()
        let deviceSessions = StudioDeviceSessions()
        let automation = LiveStudioAutomationService(
            workspace: workspace,
            toolExecutor: toolExecutor,
            codeEmitters: emitters,
            notifications: notifications,
            deviceLocks: deviceLocks,
            toolCatalogProvider: AmooStudioToolCatalog(),
            elementSuggester: toolExecutor,
            testGenerator: CLIStudioTestGenerator(pipeline: StudioTestGenerationPipeline(emitters: emitters)),
            sessionDriver: sessions,
            deviceSessions: deviceSessions
        )
        let agents = StudioAgentService(
            session: sessions,
            catalog: AmooStudioToolCatalog(),
            notifications: notifications,
            deviceLocks: deviceLocks,
            deviceSessions: deviceSessions
        )
        await StudioService(
            workspace: workspace,
            automation: automation,
            notifications: notifications,
            deviceLocks: deviceLocks,
            agents: agents
        ).run(output: studioProtocolOutput())
        // Input closed: end agent runs and console recordings so their sessions are written.
        await agents.cancelAll()
        await automation.stopAllRecordings()
        await sessions.shutdown()
        return CLIResult(output: "", exitCode: 0)
    }

    private func handlePreflightCommand(remaining: [String]) async -> CLIResult {
        if isHelpRequest(remaining) {
            return CLIResult(output: renderPreflightHelp(), exitCode: 0)
        }
        switch parsePreflightPlatform(args: remaining) {
        case let .failure(message):
            return CLIResult(output: message, exitCode: 64)
        case let .success(platform):
            let report = await preflightChecker.run(platform: platform)
            let output = renderPreflightReport(report)
            return CLIResult(output: output, exitCode: report.hasFailures ? 2 : 0)
        }
    }

    private func handleDeviceCommand(remaining: [String]) async -> CLIResult {
        // Internal: the detached process `start_recording` leaves holding a native recording.
        if remaining.first == "record-daemon" {
            return await runRecordDaemon(arguments: Array(remaining.dropFirst()))
        }
        if remaining.first == "stream" {
            let streamArgs = Array(remaining.dropFirst())
            if isHelpRequest(streamArgs) {
                return CLIResult(output: renderDeviceStreamHelp(), exitCode: 0)
            }
            switch parseDeviceStreamOptions(args: streamArgs) {
            case let .failure(error):
                return CLIResult(output: error.description, exitCode: 64)
            case let .success(options):
                return await runDeviceStream(options: options)
            }
        }
        if isHelpRequest(remaining) {
            return CLIResult(output: renderDeviceHelp(), exitCode: 0)
        }
        switch parseDeviceCommandOptions(args: remaining) {
        case let .failure(error):
            return CLIResult(output: error.description, exitCode: 64)
        case let .success(options):
            return await runDeviceCommand(options: options)
        }
    }

    private func handleCompanionCommand(remaining: [String]) async -> CLIResult {
        if isHelpRequest(remaining) {
            return CLIResult(output: renderCompanionHelp(), exitCode: 0)
        }
        // Internal: the detached process a server leaves behind to end a companion nobody picked up.
        if remaining.first == "reap" {
            return await runCompanionReap(arguments: Array(remaining.dropFirst()))
        }
        switch parseCompanionCommandOptions(args: remaining) {
        case let .failure(error):
            return CLIResult(output: error.description, exitCode: 64)
        case var .success(options):
            do {
                options = try await resolvingAndroidCompanionDevice(options)
            } catch {
                return CLIResult(output: "\(error)", exitCode: 1)
            }
            if options.action != .status {
                do {
                    let store = DeviceRuntimeStore()
                    try enforceDeviceAccess(
                        deviceID: options.deviceID,
                        runtime: presentedRuntime(flag: nil, store: store),
                        store: store
                    )
                } catch {
                    return CLIResult(output: "\(error)", exitCode: 3)
                }
            }
            return await runCompanionCommand(options: options)
        }
    }

    private func handleFlowCommand(remaining: [String]) async -> CLIResult {
        if remaining.first == "check" {
            return await runFlowCheckCommand(Array(remaining.dropFirst()))
        }
        if isHelpRequest(remaining) || remaining.isEmpty {
            return CLIResult(output: renderFlowHelp(), exitCode: remaining.isEmpty ? 64 : 0)
        }
        var flags = EnvFlagReader(remaining)
        do {
            let overrides = try parseFlowOverrides(&flags)
            let paths = flags.remainingPositionals()
            try flags.finish()
            guard paths.count == 1 else { return CLIResult(output: renderFlowHelp(), exitCode: 64) }
            return await runFlowCommand(path: paths[0], overrides: overrides)
        } catch let EnvCommandParseError.usage(message) {
            return CLIResult(output: message + "\n\n" + renderFlowHelp(), exitCode: 64)
        } catch {
            return CLIResult(output: "\(error)", exitCode: 64)
        }
    }

    private func handleAuditCommand(remaining: [String]) async -> CLIResult {
        if isHelpRequest(remaining) {
            return CLIResult(output: renderAuditHelp(), exitCode: 0)
        }
        do {
            let options = try parseAuditOptions(args: remaining)
            let execution = try await runAuditCommand(options: options, runner: auditRunner)
            return CLIResult(output: execution.output, exitCode: execution.exitCode)
        } catch let error as AuditCommandParseError {
            return CLIResult(output: error.description, exitCode: 64)
        } catch {
            return CLIResult(output: "Audit command failed: \(error)", exitCode: 1)
        }
    }

    private func handleChatCommand(remaining: [String]) async -> CLIResult {
        if isHelpRequest(remaining) {
            return CLIResult(output: renderChatHelp(), exitCode: 0)
        }
        switch parseChatCommandOptions(args: remaining) {
        case let .failure(error):
            return CLIResult(output: error.description, exitCode: 64)
        case let .success(options):
            return await runChatCommand(options: options)
        }
    }

    /// `amoo mcp serve` is gone; an AI client configured with it gets this instead of the help.
    private var mcpRemovedMessage: String {
        "amoo no longer runs an MCP server: the CLI is its only interface. Drive devices with"
            + " `amoo device --runtime-id <id> --json <tool>` and `amoo flow`, after `amoo env up`."
            + " Remove the amoo MCP server from this client's configuration."
    }
}

/// Keeps stdout exclusively framed for Studio even when lower-level build or companion code logs
/// with `print`. The protocol retains a duplicate of the original descriptor; ordinary stdout is
/// redirected to stderr for the remainder of this long-lived service process.
private func studioProtocolOutput() -> FileHandle {
    let protocolDescriptor = dup(STDOUT_FILENO)
    precondition(protocolDescriptor >= 0, "Could not duplicate Studio protocol output")
    precondition(dup2(STDERR_FILENO, STDOUT_FILENO) >= 0, "Could not reserve Studio protocol output")
    return FileHandle(fileDescriptor: protocolDescriptor, closeOnDealloc: true)
}

func isHelpToken(_ token: String?) -> Bool {
    matchesHelpToken(token)
}

func isHelpRequest(_ args: [String]) -> Bool {
    guard let first = args.first else { return false }
    if matchesHelpToken(first) {
        return true
    }

    return args.count == 2 && matchesHelpToken(args[1])
}

private func matchesHelpToken(_ token: String?) -> Bool {
    guard let token else { return false }
    return token == "help" || token == "-h" || token == "--help"
}

func renderCLIHelp() -> String {
    """
    Usage: amoo <command> [options]

    Commands:
      help                         Show this help
      shots montage|diff ...       Contact sheet / baseline diff of a screenshot folder
      version                      Show the version, source commit and build time of this binary
      preflight [--platform ...]   Check local tooling and environment
      doctor [--json]              Health check of this CLI, devices, companions and runtimes
      device ...                   Run a device tool against iOS or Android
      capabilities ...             Query installed tool schemas, assertion support and runtime identity as JSON
      companion ...                Build or install a companion app
      env up|down|list ...         Start or stop amoo on a simulator/emulator
      config validate [--path <file>]  Check amoo.config.json (sign-in credential profiles)
      credentials add|check|remove Add, check or remove a sign-in account for agents
      init ...                    Guided device setup + AI client skills (app build optional)
      probe run <file.js>...       Run WebView JavaScript probes and judge {pass}
      agent install|render         Install the amoo subagents/skills for AI clients (guided; Claude, Codex, …)
      usage report [--since 7d]    Token, latency, retry and generated-test health from local telemetry
      flow <path.amoo.json>        Run a reusable checked-in device flow
      generate plan ...            Recompile a recorded session report into plan.json
      generate test ...            Emit a standalone XCUITest/Espresso test from a plan
      generate context ...         Show the test context generation would use, and empty bindings
      audit ...                    Run app audit rules
      chat                         Interactive AI chat (Ollama + amoo tools)
      studio serve                 Run the Studio JSON-RPC service over stdio

    Shortcuts:
      amoo --help                  Show top-level help
      amoo --tools                 List tool names only (comma-separated)

    Guidance:
      Run 'amoo <command>' without enough arguments to see command-specific usage.
      Examples: 'amoo device', 'amoo companion', 'amoo env'
    """
}

private enum ParsedPreflightPlatform {
    case success(PreflightPlatform)
    case failure(String)
}

private func parsePreflightPlatform(args: [String]) -> ParsedPreflightPlatform {
    guard !args.isEmpty else {
        return .success(.all)
    }

    guard args.count == 2, args[0] == "--platform" else {
        return .failure("Usage: amoo preflight [--platform ios|android|macos|all]")
    }

    guard let platform = PreflightPlatform(rawValue: args[1].lowercased()) else {
        return .failure("Invalid platform '\(args[1])'. Expected ios, android, macos, or all.")
    }

    return .success(platform)
}

func renderPreflightHelp() -> String {
    "Usage: amoo preflight [--platform ios|android|macos|all]"
}
