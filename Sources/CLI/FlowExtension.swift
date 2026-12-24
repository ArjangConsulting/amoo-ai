import AmooCore
import AmooLogging
import AmooTools
import Foundation
import ProcessRunner
import SwiftyShell
import TestSession

private let logger = AmooLogger.forType(FlowExtensionSession.self)

/// A flow tool owned by an extension program: `moq.select_variant` is step `select_variant` of the
/// program `amoo-ext-moq`. amoo knows nothing about what an extension does; see
/// `docs/flow-extensions.md` for the protocol.
struct FlowExtensionTool: Equatable {
    var prefix: String
    var step: String

    /// `nil` for a device tool or a flow-only step, which never contain a dot.
    init?(toolName: String) {
        let parts = toolName.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, Self.isName(parts[0]), Self.isName(parts[1]) else { return nil }
        prefix = String(parts[0])
        step = String(parts[1])
    }

    var executableName: String {
        "amoo-ext-\(prefix)"
    }

    /// Whether `part` can name a prefix, a step or an argument an extension declares.
    static func isName(_ part: some StringProtocol) -> Bool {
        guard let first = part.first, first.isASCII, first.isLowercase else { return false }
        return part.allSatisfy { ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "_" }
    }
}

/// The protocol version amoo asks for in each request.
let flowExtensionProtocolVersion = 1

/// Every protocol version amoo can read a reply in. Each request lists them as `protocols`, so an
/// extension that speaks several can answer in one amoo knows; a reply in any other is rejected.
let flowExtensionSupportedProtocols = [1]

/// The protocol versions `emit` reads a reply in. Version 2 adds `var_expressions`, a step's
/// `expressions` and `expression_forms`, and a setup reply's `launch_environment`; the run-time verbs
/// are unchanged by it.
let flowExtensionEmitProtocols = [1, 2]

/// Runs one request against an extension program and returns its decoded reply.
protocol FlowExtensionInvoking: Sendable {
    func invoke(prefix: String, verb: String, request: Value, timeout: Swift.Duration) async throws -> Value
}

enum FlowExtensionError: Error, CustomStringConvertible, Equatable {
    case notFound(executable: String, searched: [String])
    case failed(executable: String, verb: String, exitCode: Int32, stderr: String)
    case malformedReply(executable: String, verb: String, detail: String)
    case unsupportedProtocol(executable: String, version: Int?)
    /// A `describe` reply whose known property at `path` has the wrong shape. Never quotes the value.
    case invalidDescription(executable: String, path: String, problem: String)
    case unknownStep(tool: String, offered: FlowExtensionDescription)

    var description: String {
        switch self {
        case let .notFound(executable, searched):
            "Flow extension \(executable) is not installed: it is not on PATH or in AMOO_EXTENSION_PATH"
                + " (searched \(searched.count) directories). Install it, or put its directory in AMOO_EXTENSION_PATH."
        case let .failed(executable, verb, exitCode, stderr):
            "\(executable) \(verb) exited \(exitCode)"
                + (stderr.isEmpty ? "." : ": \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        case let .malformedReply(executable, verb, detail):
            "\(executable) \(verb) did not reply with a JSON object on stdout: \(detail)"
        case let .unsupportedProtocol(executable, version):
            "\(executable) speaks flow-extension protocol \(version.map(String.init) ?? "(none)"),"
                + " but this amoo reads "
                + flowExtensionSupportedProtocols.map(String.init).joined(separator: ", ") + "."
        case let .invalidDescription(executable, path, problem):
            "\(executable) describe replied with a description amoo cannot use: \(path) \(problem)."
                + " Update the extension; docs/flow-extensions.md, \"Describing steps\", has the format."
        case let .unknownStep(tool, offered):
            "\(tool) is not a step its extension offers. It offers: \(offered.offered)."
        }
    }
}

/// Why a run's extensions did not start, and which one stopped them.
struct FlowExtensionStartError: Error, CustomStringConvertible {
    var prefix: String
    var underlying: any Error
    /// Whether a signal ended the run before it could start. The extensions already started then still
    /// need their `flow_end`.
    var interrupted = false

    var description: String {
        "\(underlying)"
    }
}

/// Finds `amoo-ext-<prefix>` in `AMOO_EXTENSION_PATH`, then `PATH`, and runs it with the request on stdin.
struct ProcessFlowExtensionInvoker: FlowExtensionInvoking {
    var environment: [String: String] = ProcessInfo.processInfo.environment
    var runner: any ProcessRunner = SystemProcessRunner()
    /// Masked in the stderr an error quotes before it is shortened, so a cut cannot leave part of one.
    var secrets = ArtifactRedactor()

    /// How much of a failed program's stderr its error quotes: the end, where the cause usually is.
    static let quotedStderrLength = 2000

    func executablePath(for prefix: String) throws -> String {
        let name = "amoo-ext-\(prefix)"
        let directories = searchDirectories()
        for directory in directories {
            let candidate = URL(fileURLWithPath: directory).appending(path: name).path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        throw FlowExtensionError.notFound(executable: name, searched: directories)
    }

    func searchDirectories() -> [String] {
        let extra = environment["AMOO_EXTENSION_PATH"]?.split(separator: ":").map(String.init) ?? []
        let path = environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return (extra + path).map { ($0 as NSString).expandingTildeInPath }
    }

    func invoke(prefix: String, verb: String, request: Value, timeout: Swift.Duration) async throws -> Value {
        let executable = try executablePath(for: prefix)
        let name = "amoo-ext-\(prefix)"
        let body = try String(bytes: JSONEncoder().encode(request), encoding: .utf8) ?? "{}"
        let command = Command(executable).args([verb]).stdin(.string(body)).timeout(timeout)
        let result: ProcessResult
        do {
            result = try await runner.run(ProcessExecutionRequest(command: command, context: ShellContext()))
        } catch let ShellError.exitFailure(_, output) {
            // The runner throws on a non-zero exit, with an error that leaves out what the program said.
            result = output.processResult
        }
        guard result.exitCode == 0 else {
            throw FlowExtensionError.failed(
                executable: name, verb: verb, exitCode: result.exitCode, stderr: quotedStderr(result.stderr)
            )
        }
        let reply: Value
        do {
            reply = try JSONDecoder().decode(Value.self, from: Data(result.stdout.utf8))
        } catch {
            throw FlowExtensionError.malformedReply(executable: name, verb: verb, detail: "\(error)")
        }
        guard reply.objectValue != nil else {
            throw FlowExtensionError.malformedReply(executable: name, verb: verb, detail: "not an object")
        }
        return reply
    }

    func quotedStderr(_ stderr: String) -> String {
        let text = secrets.redact(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        return text.count > Self.quotedStderrLength ? "…" + text.suffix(Self.quotedStderrLength) : text
    }
}

/// Identifies one flow run on one device to its extensions.
struct FlowExtensionRun: Sendable, Equatable {
    var id: String
    var flowPath: String?
    var outputDirectory: String?
    var platform: String
    var deviceID: String?

    var value: Value {
        var fields: [String: Value] = ["id": .string(id), "platform": .string(platform)]
        fields["flow"] = flowPath.map(Value.string)
        fields["output_dir"] = outputDirectory.map(Value.string)
        fields["device_id"] = deviceID.map(Value.string)
        return .object(fields)
    }
}

/// What an extension said when the run ended: a note when `ok`, a teardown warning otherwise.
/// Neither changes the run's pass/fail result. A run whose extensions did not start
/// (`verdict_reason` `extension_not_started`) has one note instead: why, from the one that failed.
struct FlowTeardownNote: Encodable, Equatable {
    var `extension`: String
    var ok: Bool
    var message: String
    /// `result.failure_kind` of the extension's `flow_end` reply; `nil`, so left out, when it sent none.
    var failureKind: String?

    enum CodingKeys: String, CodingKey {
        case `extension`, ok, message
        case failureKind = "failure_kind"
    }

    var line: String {
        ok ? "• flow_end \(`extension`): \(message)" : "⚠ flow_end \(`extension`) teardown warning: \(message)"
    }
}

/// The extensions one flow run uses: their opaque state, and the launch environment and variables
/// they contributed. Each extension is described and started before the first step and ended after
/// the last one, so it can open and release per-run resources such as a mock-server session.
actor FlowExtensionSession {
    private let invoker: any FlowExtensionInvoking
    private let run: FlowExtensionRun
    private var states: [String: Value] = [:]
    private var started: [String] = []
    private(set) var launchEnvironment: [String: String] = [:]
    private(set) var variables: [String: String] = [:]
    /// What an extension says can quote a value the flow gave it; ``call`` masks these in every reply.
    private var secrets = ArtifactRedactor()

    init(invoker: any FlowExtensionInvoking, run: FlowExtensionRun) {
        self.invoker = invoker
        self.run = run
    }

    static let defaultTimeout = Swift.Duration.seconds(60)

    /// Masks `secrets` in what the extensions say from now on.
    func maskReplies(with secrets: ArtifactRedactor) {
        self.secrets = secrets
    }

    /// Describes and starts each of `prefixes`: the flow's declared extensions and those its `steps`
    /// use. Throws on the first one that is missing, speaks another protocol, does not offer a step,
    /// or fails to start; the ones already started are ended first.
    func start(
        prefixes: [String],
        steps: [FlowStep],
        variables flowVariables: [String: String],
        interruption: FlowInterruption
    ) async throws(FlowExtensionStartError) {
        let tools = steps.compactMap { FlowExtensionTool(toolName: $0.tool) }
        for prefix in prefixes {
            do {
                let offered = try await interruption.limited(to: FlowInterruptionLimit.step) {
                    try await self.describe(prefix: prefix)
                }
                for tool in tools where tool.prefix == prefix && offered.step(named: tool.step) == nil {
                    throw FlowExtensionError.unknownStep(tool: "\(tool.prefix).\(tool.step)", offered: offered)
                }
                guard !interruption.isInterrupted else { throw FlowInterrupted() }
                let reply = try await interruption.limited(to: FlowInterruptionLimit.extensionStart) {
                    try await self.call(prefix: prefix, verb: "flow_start", fields: [
                        "vars": .object(flowVariables.mapValues(Value.string))
                    ])
                }
                started.append(prefix)
                try requireOK(reply, prefix: prefix, verb: "flow_start")
            } catch {
                logger.error("Extension did not start", error: error, context: "action=start prefix=\(prefix)")
                guard !(error is FlowInterrupted) else {
                    throw FlowExtensionStartError(prefix: prefix, underlying: error, interrupted: true)
                }
                _ = await end(verdict: .fail, interruption: interruption)
                throw FlowExtensionStartError(prefix: prefix, underlying: error)
            }
        }
    }

    /// What `prefix` says about itself and the steps it offers.
    func describe(prefix: String) async throws -> FlowExtensionDescription {
        let reply = try await call(prefix: prefix, verb: "describe", fields: [:])
        return try FlowExtensionDescription(reply: reply, prefix: prefix, secrets: secrets)
    }

    /// Runs one extension step. A failed or unreachable extension is a failed step, never a crash.
    func runStep(
        _ tool: FlowExtensionTool,
        name: String?,
        number: Int,
        arguments: Value
    ) async -> ToolResult {
        var timeout = Self.defaultTimeout
        // The extension's own arguments; an extension that writes them in camelCase says timeoutMs.
        let fields = arguments.objectValue
        if let milliseconds = (fields?["timeout_ms"] ?? fields?["timeoutMs"])?.intValue, milliseconds > 0 {
            timeout = max(timeout, .milliseconds(milliseconds) + .seconds(10))
        }
        do {
            var step: [String: Value] = [
                "tool": .string(tool.step), "number": .int(number), "arguments": arguments
            ]
            step["name"] = name.map(Value.string)
            let reply = try await call(
                prefix: tool.prefix,
                verb: "step",
                fields: ["step": .object(step)],
                timeout: timeout
            )
            let fields = reply.objectValue ?? [:]
            let message = fields["message"]?.stringValue ?? "\(tool.prefix).\(tool.step)"
            return ToolResult(
                content: message,
                isError: fields["ok"]?.boolValue != true,
                structuredContent: fields["result"]
            )
        } catch {
            logger.error(
                "Extension step failed",
                error: error,
                context: "action=step prefix=\(tool.prefix) step=\(tool.step)"
            )
            return .error("\(error)")
        }
    }

    /// Ends every started extension, newest first, and returns what each said. A failed end is a
    /// teardown warning, not a failed step: the run's result is already decided and was sent to the
    /// extension as `verdict` (and `passed`, true only for a pass).
    ///
    /// Once a signal ended the run, the calls share ``FlowInterruptionLimit/extensionEnd``.
    func end(
        verdict: ToolVerdict,
        appsLaunched: Int = 0,
        appTerminated: Bool = false,
        interruption: FlowInterruption
    ) async -> [FlowTeardownNote] {
        var notes: [FlowTeardownNote] = []
        while let prefix = started.popLast() {
            do {
                let limit = interruption.share(of: FlowInterruptionLimit.extensionEnd, among: started.count + 1)
                let reply = try await interruption.limited(to: limit) {
                    try await self.call(prefix: prefix, verb: "flow_end", fields: [
                        "passed": .bool(verdict == .pass),
                        "verdict": .string(verdict.rawValue),
                        "apps_launched": .int(appsLaunched),
                        "app_terminated": .bool(appTerminated)
                    ])
                }
                let fields = reply.objectValue ?? [:]
                let ok = fields["ok"]?.boolValue == true
                let message = fields["message"]?.stringValue
                let failureKind = fields["result"]?.objectValue?["failure_kind"]?.stringValue
                if !ok {
                    let failure = FlowExtensionError.failed(
                        executable: "amoo-ext-\(prefix)",
                        verb: "flow_end",
                        exitCode: 0,
                        stderr: message ?? "no message"
                    )
                    logger.error(
                        "Extension reported a teardown problem",
                        error: failure,
                        context: "action=flow_end prefix=\(prefix)"
                    )
                }
                if !ok || message?.isEmpty == false || failureKind != nil {
                    notes.append(FlowTeardownNote(
                        extension: prefix, ok: ok, message: message ?? "no message", failureKind: failureKind
                    ))
                }
            } catch {
                logger.error("Extension did not end cleanly", error: error, context: "action=flow_end prefix=\(prefix)")
                notes.append(FlowTeardownNote(extension: prefix, ok: false, message: secrets.redact("\(error)")))
            }
        }
        return notes
    }

    /// Every request goes through here, so what a reply says for people (`message`, `result`) is masked for
    /// every verb before it can be logged, printed or reported. What it hands to the run and to its own
    /// later requests (`state`, `vars`, `launch_environment`) must arrive as sent.
    private func call(
        prefix: String,
        verb: String,
        fields: [String: Value],
        timeout: Swift.Duration = defaultTimeout
    ) async throws -> Value {
        var request = fields
        request["protocol"] = .int(flowExtensionProtocolVersion)
        request["protocols"] = .array(flowExtensionSupportedProtocols.map(Value.int))
        request["verb"] = .string(verb)
        request["run"] = run.value
        request["state"] = states[prefix] ?? .null
        logger.debug("Calling extension: prefix=\(prefix) verb=\(verb)")
        let reply = try await invoker.invoke(prefix: prefix, verb: verb, request: .object(request), timeout: timeout)
        var replyFields = reply.objectValue ?? [:]
        for key in ["message", "result"] {
            replyFields[key] = replyFields[key]?.redacted(using: secrets)
        }
        let version = replyFields["protocol"]?.intValue
        guard let version, flowExtensionSupportedProtocols.contains(version) else {
            throw FlowExtensionError.unsupportedProtocol(executable: "amoo-ext-\(prefix)", version: version)
        }
        if let state = replyFields["state"] {
            states[prefix] = state
        }
        for (key, value) in replyFields["launch_environment"]?.objectValue ?? [:] {
            launchEnvironment[key] = value.stringValue ?? value.jsonText
        }
        for (key, value) in replyFields["vars"]?.objectValue ?? [:] {
            variables[key] = value.stringValue ?? value.jsonText
        }
        logger.debug("Extension replied: prefix=\(prefix) verb=\(verb) ok=\(replyFields["ok"]?.boolValue ?? false)")
        return .object(replyFields)
    }

    private func requireOK(_ reply: Value, prefix: String, verb: String) throws {
        let fields = reply.objectValue ?? [:]
        guard fields["ok"]?.boolValue == true else {
            let message = fields["message"]?.stringValue ?? "no message"
            throw FlowExtensionError.failed(executable: "amoo-ext-\(prefix)", verb: verb, exitCode: 0, stderr: message)
        }
    }
}

extension Value {
    /// Compact JSON, for a non-string value that has to travel as text.
    var jsonText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    }

    /// Every string leaf passed through `transform`, so `${name}` resolves inside nested arguments.
    func mappingStrings(_ transform: (String) throws -> String) rethrows -> Self {
        switch self {
        case let .string(text): try .string(transform(text))
        case let .array(items): try .array(items.map { try $0.mappingStrings(transform) })
        case let .object(fields): try .object(fields.mapValues { try $0.mappingStrings(transform) })
        default: self
        }
    }
}
