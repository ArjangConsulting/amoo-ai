import AmooCore
import AmooLogging
import AmooTools
import Foundation
import StudioProtocol
import TestCodeGenerator
import TestSession

private let logger = AmooLogger.forType(ExtensionCodeError.self)

/// Asks one flow extension for test code: `amoo-ext-<prefix> emit`, with the request on stdin.
/// `secrets` are masked in what an error quotes of the program's stderr.
protocol FlowExtensionEmitting {
    func emit(prefix: String, request: Value, secrets: ArtifactRedactor) throws -> Value
}

/// Runs the extension program and waits for it; `amoo generate test` is a one-shot command, so a
/// blocking call costs nothing and keeps the command synchronous.
struct ProcessFlowExtensionEmitter: FlowExtensionEmitting {
    var environment: [String: String] = ProcessInfo.processInfo.environment

    func emit(prefix: String, request: Value, secrets: ArtifactRedactor) throws -> Value {
        try ProcessFlowExtensionInvoker(environment: environment, secrets: secrets)
            .reply(prefix: prefix, verb: "emit", request: request, protocols: flowExtensionEmitProtocols)
    }
}

extension ProcessFlowExtensionInvoker {
    /// Runs one request and waits for the reply, which must be in one of `protocols`. For the one-shot
    /// `amoo generate` commands. With a `timeout`, a program still running after it is killed, with the
    /// programs it started.
    func reply(
        prefix: String,
        verb: String,
        request: Value,
        protocols: [Int],
        timeout: Swift.Duration? = nil
    ) throws -> Value {
        let path = try executablePath(for: prefix)
        let name = "amoo-ext-\(prefix)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = [verb]
        let input = Pipe()
        let captured = try CapturedOutput()
        defer { captured.remove() }
        process.standardInput = input
        process.standardOutput = captured.stdout
        process.standardError = captured.stderr
        logger.debug("Calling extension: prefix=\(prefix) verb=\(verb)")
        let body = try JSONEncoder().encode(request)
        // A program that answers without reading its request must not end amoo when the write below fails.
        _ = signal(SIGPIPE, SIG_IGN)
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        // Foundation starts each program as the leader of a process group of its own, which the programs it
        // starts join. Checked, since a signal to any other group could end amoo itself.
        let leadsGroup = getpgid(process.processIdentifier) == process.processIdentifier
        // Written from another thread: a request larger than the pipe's buffer would otherwise block here
        // for as long as the extension does not read it.
        let writer = input.fileHandleForWriting
        DispatchQueue.global().async {
            try? writer.write(contentsOf: body)
            try? writer.close()
        }
        let limit = timeout.map { DispatchTime.now() + $0 / Swift.Duration.seconds(1) } ?? .distantFuture
        // The end is not awaited after the kill: on Linux, Foundation reports it only once every program that
        // the killed one started has ended too.
        guard ended.wait(timeout: limit) == .success else {
            kill(leadsGroup ? -process.processIdentifier : process.processIdentifier, SIGKILL)
            throw FlowExtensionError.failed(
                executable: name, verb: verb, exitCode: SIGKILL, stderr: "no reply in time, so amoo ended it"
            )
        }
        let stdout = try captured.read(CapturedOutput.stdoutName)
        let stderr = (try? captured.read(CapturedOutput.stderrName)) ?? Data()
        guard process.terminationStatus == 0 else {
            throw FlowExtensionError.failed(
                executable: name,
                verb: verb,
                exitCode: process.terminationStatus,
                stderr: quotedStderr(String(bytes: stderr, encoding: .utf8) ?? "")
            )
        }
        let reply: Value
        do {
            reply = try JSONDecoder().decode(Value.self, from: stdout)
        } catch {
            throw FlowExtensionError.malformedReply(executable: name, verb: verb, detail: "\(error)")
        }
        guard let version = reply.objectValue?["protocol"]?.intValue, protocols.contains(version)
        else {
            throw FlowExtensionError.unsupportedProtocol(
                executable: name,
                version: reply.objectValue?["protocol"]?.intValue
            )
        }
        return reply
    }
}

/// The files a program writes its output to. With files instead of pipes, a chatty extension cannot fill
/// a pipe nothing reads yet, and a program that an extension leaves behind cannot keep amoo
/// waiting for the end of one.
private struct CapturedOutput {
    static let stdoutName = "stdout"
    static let stderrName = "stderr"

    let stdout: FileHandle
    let stderr: FileHandle
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "amoo-ext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try Data().write(to: directory.appending(path: Self.stdoutName))
        try Data().write(to: directory.appending(path: Self.stderrName))
        stdout = try FileHandle(forWritingTo: directory.appending(path: Self.stdoutName))
        stderr = try FileHandle(forWritingTo: directory.appending(path: Self.stderrName))
    }

    func read(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appending(path: name))
    }

    func remove() {
        try? stdout.close()
        try? stderr.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// A part of the test a flow extension could not write code for, so a failing statement stands there.
struct RefusedExtensionStep: Encodable, Equatable {
    /// The plan operation's id, or `nil` for an extension's setup or teardown.
    let id: String?
    /// The step's tool, `<prefix>.<tool>`, or `<prefix> setup` and `<prefix> teardown`.
    let step: String
    /// Why, in the extension's words.
    let message: String

    var line: String {
        "\(step): \(message)"
    }
}

/// Steps an extension said it cannot express in the target framework, or extension code amoo has
/// nowhere to put.
enum ExtensionCodeError: Error, CustomStringConvertible, Equatable {
    case cannotExpress([String])
    /// A `${name}` that `varExpressions` maps, inside an object key of an extension step's arguments.
    case referenceInKey(tool: String, key: String)
    /// Two extensions asked for the same launch environment key.
    case duplicateLaunchKey(key: String, prefixes: [String])
    /// Extensions asked for launch environment keys, and the harness launches the app where their
    /// code cannot run after the extensions' setup.
    case noLaunchSite(keys: [String: [String]], platform: Platform)

    var description: String {
        switch self {
        case let .cannotExpress(refusals):
            "A flow extension cannot write code for \(refusals.count) part(s) of this test, so it would be"
                + " incomplete:\n" + refusals.map { "  - \($0)" }.joined(separator: "\n")
                + "\nPass --allow-incomplete to generate it with a failing statement in their place."
        case let .referenceInKey(tool, key):
            "\(tool) has a varExpressions variable in the argument key '\(key)'; an expression can only stand"
                + " for a value."
        case let .duplicateLaunchKey(key, prefixes):
            "Flow extensions \(prefixes.joined(separator: " and ")) both set the launch environment key \(key)."
        case let .noLaunchSite(keys, platform):
            "The test context leaves no place for flow extensions' launch environment ("
                + keys.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.joined(separator: ", "))" }
                .joined(separator: "; ")
                + "): "
                + (platform == .android
                    ? "give launchWrapper an {{extras}} placeholder, e.g. \"launchApp(extras = mapOf({{extras}}))\"."
                    : "the harness launches the app before the generated setUp runs, so let the generated test"
                    + " launch it (drop harnessLaunchesApp).")
        }
    }
}

/// The test framework `emit` writes for, from the platform and UI toolkit the emitter targets.
func extensionFramework(platform: Platform, toolkit: UIToolkit) -> String {
    switch (platform, toolkit) {
    case (.android, .compose): "compose"
    case (.android, _): "espresso"
    default: "xcuitest"
    }
}

/// `test` with each flow extension's setup, step and teardown code attached, and each extension
/// operation replaced by one carrying its lines. A no-op for a plan that uses no extension.
///
/// An extension that answers `ok: false` cannot express that part in this framework. Without
/// `allowIncomplete` that refuses the whole test, as an uncompiled step does; with it, a failing
/// statement takes the step's place so the gap fails loudly at run time.
///
/// Each request carries `vars`: the flow's, as the plan recorded them, then `variables` (the
/// command's `--var`), the same set `amoo flow` sends at `flow_start`. Their secret values are masked in
/// what an extension says; the code it writes is kept as written.
///
/// `onRefused` gets what `allowIncomplete` let through, empty when nothing was refused.
func attachingExtensionCode(
    to test: StudioAuthoredTest,
    framework: String,
    allowIncomplete: Bool,
    variables: [String: String] = [:],
    emitter: any FlowExtensionEmitting,
    onRefused: ([RefusedExtensionStep]) -> Void = { _ in }
) throws -> StudioAuthoredTest {
    guard let plan = test.compiledPlan, !plan.extensionPrefixes.isEmpty else { return test }
    let context = try test.testContext.map { try Value($0) } ?? .null
    let expressions = test.testContext?.varExpressions ?? [:]
    let allVars = (plan.vars ?? [:]).merging(variables) { _, override in override }
    let secrets = emitSecrets(planVars: plan.vars ?? [:], variables: variables)
    // A mapped variable has no literal value in the generated test, so it is only in `var_expressions`.
    let vars = Value.object(allVars.filter { expressions[$0.key] == nil }.mapValues(Value.string))
    var code = StudioExtensionCode()
    var teardowns: [[String]] = []
    var refusals: [RefusedExtensionStep] = []
    var launchKeys: [String: [String]] = [:]

    func ask(_ prefix: String, phase: String, step: Value? = nil, id: String? = nil) throws -> [String]? {
        var request: [String: Value] = [
            "protocol": .int(flowExtensionProtocolVersion),
            "protocols": .array(flowExtensionEmitProtocols.map(Value.int)),
            "verb": .string("emit"), "framework": .string(framework),
            "platform": .string(test.platform.rawValue), "phase": .string(phase), "test_context": context,
            "vars": vars, "var_expressions": .object(expressions.mapValues(Value.string))
        ]
        request["step"] = step
        let reply = try emitter.emit(prefix: prefix, request: .object(request), secrets: secrets).objectValue ?? [:]
        let tool = step?.objectValue?["tool"]?.stringValue.map { "\(prefix).\($0)" } ?? "\(prefix) \(phase)"
        if reply["ok"]?.boolValue == false {
            let message = reply["message"]?.stringValue ?? "no reason given"
            refusals.append(RefusedExtensionStep(id: id, step: tool, message: secrets.redact(message)))
            return nil
        }
        if let refusal = versionOneRefusal(reply, step: step) {
            refusals.append(RefusedExtensionStep(id: id, step: tool, message: refusal))
            return nil
        }
        if phase == "setup" {
            collectLaunchEnvironment(reply, prefix: prefix, into: &code, keys: &launchKeys)
        }
        for item in strings(reply["imports"]) where !code.imports.contains(item) {
            code.imports.append(item)
        }
        // A member several replies declare alike (a step's mark property) is declared once.
        for item in strings(reply["members"]) where !code.members.contains(item) {
            code.members.append(item)
        }
        let requires = strings(reply["requires"])
        code.requiresThrows = code.requiresThrows || requires.contains("throws")
        code.requiresAsync = code.requiresAsync || requires.contains("async")
        return strings(reply["lines"])
    }

    // A refused setup or teardown fails there, as a refused step does, rather than vanishing.
    for prefix in plan.extensionPrefixes {
        func refused(_ phase: String) -> [String] {
            [failingStatement(framework: framework, message: "\(prefix) \(phase) has no \(framework) equivalent")]
        }
        code.setUp += try ask(prefix, phase: "setup") ?? refused("setup")
        try teardowns.append(ask(prefix, phase: "teardown") ?? refused("teardown"))
    }
    code.tearDown = teardowns.reversed().flatMap(\.self)
    try checkLaunchKeys(launchKeys, test: test)

    let operations = try codeOperations(
        plan.toolOperations ?? [], vars: allVars, expressions: expressions, framework: framework
    ) { try ask($0, phase: "step", step: $1, id: $2) }
    guard refusals.isEmpty || allowIncomplete else { throw ExtensionCodeError.cannotExpress(refusals.map(\.line)) }
    onRefused(refusals)
    logger.info("Attached extension code: prefixes=\(plan.extensionPrefixes.count) refusals=\(refusals.count)")
    return test.attachingExtensionCode(code, operations: operations)
}

/// The values an extension's words must not show, as `amoo flow` masks them: every `--var`, and every flow
/// var whose name reads as a secret, as written and with its references filled in.
private func emitSecrets(planVars: [String: String], variables: [String: String]) -> ArtifactRedactor {
    var secrets = ArtifactRedactor()
    let vars = planVars.merging(variables) { _, override in override }
    for (name, value) in vars where variables[name] != nil || ArtifactRedactor.isSensitiveKey(name) {
        secrets.register(value)
        secrets.register(FlowVariableText.filling(value, from: vars))
    }
    return secrets
}

/// `operations` with each extension step replaced by one carrying the lines its extension wrote for
/// it, or a failing statement where it could not.
private func codeOperations(
    _ operations: [StudioToolOperation],
    vars: [String: String],
    expressions: [String: String],
    framework: String,
    ask: (String, Value, String) throws -> [String]?
) throws -> [StudioToolOperation] {
    try operations.map { operation -> StudioToolOperation in
        guard StudioExtensionCode.isExtensionTool(operation.tool) else { return operation }
        let parts = operation.tool.split(separator: ".").map(String.init)
        let step = try ExtensionStepArguments(
            operation: operation, vars: vars, expressions: expressions, framework: framework
        ).request(tool: parts[1])
        let written = try ask(parts[0], step, operation.id)
        let lines = written
            ?? [failingStatement(framework: framework, message: "\(operation.tool) has no \(framework) equivalent")]
        return StudioToolOperation(
            id: operation.id,
            tool: StudioExtensionCode.operationTool,
            arguments: [
                StudioExtensionCode.codeArgument: lines.joined(separator: "\n"),
                StudioExtensionCode.stepArgument: operation.tool
            ],
            // The failing statement for a refused step marks a gap in the test, so it must fail.
            optional: operation.isOptional && written != nil
        )
    }
}

/// A version-1 extension does not know `expressions`, so it would have written `${name}` as text: its
/// reply to a step that carried them counts as a refusal.
private func versionOneRefusal(_ reply: [String: Value], step: Value?) -> String? {
    guard reply["protocol"]?.intValue == 1, step?.objectValue?["expressions"]?.objectValue?.isEmpty == false else {
        return nil
    }
    return "answered protocol 1 to a step whose arguments hold expressions; it needs 2"
}

/// A setup reply's `launch_environment`, added to `code`, with each key's extensions in `keys`.
private func collectLaunchEnvironment(
    _ reply: [String: Value],
    prefix: String,
    into code: inout StudioExtensionCode,
    keys: inout [String: [String]]
) {
    for (key, value) in reply["launch_environment"]?.objectValue ?? [:] {
        guard let expression = value.stringValue else { continue }
        code.launchEnvironment = (code.launchEnvironment ?? [:]).merging([key: expression]) { $1 }
        keys[key, default: []].append(prefix)
    }
}

/// Refuses launch keys two extensions both set, or that the context leaves no place for. A key the
/// flow's own launch sets wins, as at run time, so it is not a clash.
private func checkLaunchKeys(_ keys: [String: [String]], test: StudioAuthoredTest) throws {
    let recorded = test.requirements?.launchEnvironment ?? [:]
    let placed = keys.filter { recorded[$0.key] == nil }
    if let clash = placed.first(where: { $0.value.count > 1 }) {
        throw ExtensionCodeError.duplicateLaunchKey(key: clash.key, prefixes: clash.value)
    }
    if !placed.isEmpty, LaunchPlacement.hasNoSiteForExtensionKeys(in: test) {
        let byPrefix = placed.reduce(into: [String: [String]]()) { $0[$1.value[0], default: []].append($1.key) }
        throw ExtensionCodeError.noLaunchSite(keys: byPrefix.mapValues { $0.sorted() }, platform: test.platform)
    }
}

private func strings(_ value: Value?) -> [String] {
    value?.arrayValue?.compactMap(\.stringValue) ?? []
}

/// A statement that fails the generated test where an extension could not write code.
private func failingStatement(framework: String, message: String) -> String {
    let escaped = message.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return framework == "xcuitest"
        ? "XCTFail(\"\(escaped)\")"
        : "org.junit.Assert.fail(\"\(escaped.replacingOccurrences(of: "$", with: "\\$"))\")"
}
