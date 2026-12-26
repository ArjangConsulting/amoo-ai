import AmooCore
import AmooTools
import Foundation
import StudioProtocol
import TestSession

/// One problem `amoo flow check` found in a flow file, without a device.
struct FlowCheckFinding: Equatable {
    enum Severity: String {
        /// The run would refuse the flow or fail at this step.
        case error
        /// The run may still fail here, depending on something only the run knows.
        case warning
    }

    var severity = Severity.error
    var code: String
    /// The 1-based step, or `nil` for the flow itself.
    var step: Int?
    var tool: String?
    var key: String?
    var message: String

    var line: String {
        let place = step.map { number in tool.map { "step \(number) (\($0))" } ?? "step \(number)" } ?? "flow"
        return (severity == .warning ? "warning: " : "") + "\(place): \(message)"
    }

    var value: Value {
        var fields: [String: Value] = [
            "severity": .string(severity.rawValue), "code": .string(code), "message": .string(message)
        ]
        fields["step"] = step.map(Value.int)
        fields["tool"] = tool.map(Value.string)
        fields["key"] = key.map(Value.string)
        return .object(fields)
    }
}

/// What a check knows about the run beyond the file.
struct FlowCheckContext {
    /// The `--var` values.
    var variables: [String: String]
    /// The `--device` the run would use, over the flow's `device_id`.
    var deviceID: String?
    var outputDirectory: String?
    var environment: [String: String]
    /// What the extension with this prefix says of itself, with the given secrets masked; `nil` skips that check.
    var describe: (@Sendable (String, ArtifactRedactor) async throws -> FlowExtensionDescription)?
    /// The flow's file, which `call` paths resolve against; `nil` when the flow has no file.
    var fileURL: URL?
    /// The app the run's runtime launched last, which an `activate_application` before any launch means.
    var launchedAppID: String?
}

extension FlowCheckContext {
    /// The names the run itself defines (`--var`), without the built-ins every flow may read.
    var callerVariableNames: Set<String> {
        Set(variables.keys).subtracting(flowBuiltInVariables)
    }
}

/// Variables every flow, called ones included, may read: the run fills them in.
let flowBuiltInVariables: Set = ["device", "output_dir", "evidence_dir"]

private let deviceToolDefinitions = Dictionary(
    ToolCatalog().toolDefinitions().map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }
)

/// A refusal naming every step of `flow` with a tool that does not exist, or an argument its tool does
/// not take. Flow-only and extension steps are checked elsewhere.
func unknownFlowToolRefusal(_ flow: TestFlow) -> CLIResult? {
    let problems = flow.steps.enumerated().flatMap { index, step -> [String] in
        guard FlowExtensionTool(toolName: step.tool) == nil, !FlowPseudoTool.all.contains(step.tool) else {
            return []
        }
        guard let definition = deviceToolDefinitions[step.tool] else {
            return ["Step \(index + 1): unknown tool '\(step.tool)'."]
        }
        let accepted = Set(definition.properties.keys)
        return step.arguments.keys.sorted().filter { !accepted.contains($0) }.map { key in
            "Step \(index + 1): " + unknownArgumentMessage(tool: step.tool, key: key, accepted: accepted)
        }
    }
    guard !problems.isEmpty else { return nil }
    let output = problems.joined(separator: "\n") + "\nRun `amoo flow check` to see every problem."
    return CLIResult(output: output, exitCode: 65)
}

/// Every problem in the flow `data` that a run would refuse it for or fail a step on, found without a
/// device: unknown flow and step keys, unknown tools, arguments a tool does not take or values it
/// rejects, and `${name}` references nothing defines. A run stops at the first of these, some only
/// when their step comes; this lists them all.
func checkFlow(_ data: Data, context: FlowCheckContext) async -> [FlowCheckFinding] {
    await checkFlowExpanding(data, context: context).findings
}

/// ``checkFlow(_:context:)``'s findings, with the flow it checked: `call` steps expanded, so the
/// steps are numbered as the findings number them. `nil` when the file is not a flow or a call
/// cannot be expanded.
func checkFlowExpanding(
    _ data: Data, context: FlowCheckContext
) async -> (findings: [FlowCheckFinding], flow: TestFlow?) {
    let top: [String: Any]
    do {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([FlowCheckFinding(code: "invalid_flow", message: "A flow is a JSON object.")], nil)
        }
        top = object
    } catch {
        return ([FlowCheckFinding(code: "invalid_flow", message: "Not valid JSON: \(error.localizedDescription)")], nil)
    }
    var findings: [FlowCheckFinding] = []
    let cleaned = withoutUnknownFlowKeys(top, findings: &findings)
    var flow: TestFlow
    do {
        flow = try JSONDecoder().decode(TestFlow.self, from: JSONSerialization.data(withJSONObject: cleaned))
    } catch {
        findings.append(FlowCheckFinding(code: "invalid_flow", message: flowDecodingMessage(error)))
        return (findings, nil)
    }
    if flow.steps.contains(where: { $0.tool == FlowPseudoTool.call }) {
        do {
            guard let fileURL = context.fileURL else {
                throw FlowCallError(description: "call steps need the flow's file, to resolve the called paths.")
            }
            flow = try FlowCall.expand(flow, at: fileURL, callerVariables: context.callerVariableNames)
        } catch {
            findings.append(FlowCheckFinding(code: "invalid_call", message: "\(error)"))
            return (findings, nil)
        }
    }
    if Platform(rawValue: flow.platform.lowercased()) == nil {
        findings.append(FlowCheckFinding(
            code: "invalid_flow", key: "platform", message: "Unknown flow platform '\(flow.platform)'."
        ))
    }
    if flow.steps.isEmpty {
        findings.append(FlowCheckFinding(code: "invalid_flow", key: "steps", message: "The flow has no steps."))
    }
    let offered = await offeredExtensionSteps(flow, context: context, findings: &findings)
    let variables = flow.resolvedVariables(
        context.variables, device: context.deviceID ?? flow.deviceID, outputDirectory: context.outputDirectory
    )
    let checker = FlowStepChecker(
        variables: variables,
        environment: context.environment,
        extensionsMaySet: !flow.extensionPrefixes.isEmpty,
        offered: offered,
        platform: Platform(rawValue: flow.platform.lowercased())
    )
    for (index, step) in flow.steps.enumerated() {
        findings += checker.findings(for: step, number: index + 1)
    }
    if context.launchedAppID == nil {
        findings += activationsWithoutAnApp(in: flow)
    }
    findings += FlowWarmRelaunch.misplaced(in: flow)
    // The flow's own problems first, then each step's in order; within a step, as found.
    let ordered = findings.enumerated()
        .sorted { ($0.element.step ?? 0, $0.offset) < ($1.element.step ?? 0, $1.offset) }
        .map(\.element)
    return (ordered, flow)
}

/// Each `activate_application` step that names no app and has no launch before it to take one from, for a
/// run whose runtime launched none either.
private func activationsWithoutAnApp(in flow: TestFlow) -> [FlowCheckFinding] {
    let tool = StudioTool.activateApplication.rawValue
    let firstLaunch = flow.steps.firstIndex {
        flowLaunchTools.contains($0.tool) && $0.arguments["app_id"]?.isEmpty == false
    } ?? flow.steps.count
    return flow.steps.enumerated().compactMap { index, step in
        guard step.tool == tool, index < firstLaunch, step.arguments["app_id"]?.isEmpty ?? true else { return nil }
        return FlowCheckFinding(
            code: "invalid_argument",
            step: index + 1,
            tool: tool,
            key: "app_id",
            message: "\(tool) needs app_id: no step before it, and no call on this runtime, launched an app"
                + " to default to."
        )
    }
}

/// `top` without the flow and step keys a flow does not have, each reported in `findings`.
private func withoutUnknownFlowKeys(_ top: [String: Any], findings: inout [FlowCheckFinding]) -> [String: Any] {
    var cleaned = top
    let flowKeys = Set(TestFlow.CodingKeys.allCases.map(\.stringValue))
    for key in top.keys.sorted() where !flowKeys.contains(key) {
        findings.append(FlowCheckFinding(
            code: "unknown_flow_key", key: key, message: unknownFlowKeyMessage(key, known: flowKeys, of: "flow")
        ))
        cleaned[key] = nil
    }
    let stepKeys = Set(FlowStep.CodingKeys.allCases.map(\.stringValue))
    if let steps = top["steps"] as? [Any] {
        cleaned["steps"] = steps.enumerated().map { index, raw -> Any in
            guard var step = raw as? [String: Any] else { return raw }
            for key in step.keys.sorted() where !stepKeys.contains(key) {
                findings.append(FlowCheckFinding(
                    code: "unknown_step_key",
                    step: index + 1,
                    tool: step["tool"] as? String,
                    key: key,
                    message: unknownFlowKeyMessage(key, known: stepKeys, of: "step")
                ))
                step[key] = nil
            }
            return step
        }
    }
    return cleaned
}

/// The steps each extension the flow uses offers, as far as `describe` answered.
private func offeredExtensionSteps(
    _ flow: TestFlow,
    context: FlowCheckContext,
    findings: inout [FlowCheckFinding]
) async -> [String: FlowExtensionDescription] {
    guard let describe = context.describe else { return [:] }
    var secrets = ArtifactRedactor()
    for value in flowSecretValues(flow, overrides: context.variables, environment: context.environment) {
        secrets.register(value)
    }
    var offered: [String: FlowExtensionDescription] = [:]
    for prefix in flow.extensionPrefixes {
        do {
            offered[prefix] = try await describe(prefix, secrets)
        } catch {
            findings.append(FlowCheckFinding(code: "extension_unavailable", key: prefix, message: "\(error)"))
        }
    }
    return offered
}

/// Checks one step at a time against what the whole flow defines.
private struct FlowStepChecker {
    var variables: [String: String]
    var environment: [String: String]
    /// An extension can set variables at flow_start, which only a run learns.
    var extensionsMaySet: Bool
    var offered: [String: FlowExtensionDescription]
    /// The platform the flow runs on; `nil` when it names none amoo knows.
    var platform: Platform?

    func findings(for step: FlowStep, number: Int) -> [FlowCheckFinding] {
        var findings: [FlowCheckFinding] = []
        let add = { (code: String, key: String?, message: String, severity: FlowCheckFinding.Severity) in
            findings.append(FlowCheckFinding(
                severity: severity, code: code, step: number, tool: step.tool, key: key, message: message
            ))
        }
        let resolved = resolvedArguments(step, add: add)
        toolProblems(step, resolved: resolved, add: add)
        if step.optional, step.tool == "assert_posture" {
            add(
                "optional_gate",
                "optional",
                "assert_posture is a precondition gate; an optional one gates nothing. Drop \"optional\".",
                .error
            )
        }
        return findings
    }

    /// The step's arguments with their variables filled in; a value a variable leaves unknown is left out.
    private func resolvedArguments(
        _ step: FlowStep,
        add: (String, String?, String, FlowCheckFinding.Severity) -> Void
    ) -> [String: String] {
        let resolver = FlowVariableResolver(variables: variables, environment: environment)
        var resolved: [String: String] = [:]
        for (key, value) in step.arguments.sorted(by: { $0.key < $1.key }) {
            let undefined = resolver.undefined(in: value)
            for name in undefined {
                let message = switch name {
                case "output_dir":
                    "\(key): ${output_dir} is set only by --output-dir."
                case "evidence_dir":
                    "\(key): ${evidence_dir} is not defined: pass --output-dir, which it defaults to, or --var."
                default:
                    "\(key): ${\(name)} is not defined by vars, --var or the environment."
                }
                let unlessSet = " It fails here unless an extension sets it at flow_start."
                if extensionsMaySet {
                    add("undefined_variable", key, message + unlessSet, .warning)
                } else {
                    add("undefined_variable", key, message, .error)
                }
            }
            guard undefined.isEmpty else { continue }
            do {
                resolved[key] = try resolver.resolve(value)
            } catch let AmooError.commandFailed(_, output) {
                add("undefined_variable", key, "\(key): \(output)", .error)
            } catch {
                add("undefined_variable", key, "\(key): \(error)", .error)
            }
        }
        return resolved
    }

    /// What the step's tool would refuse. Values a variable left unknown are not checked; their keys are.
    private func toolProblems(
        _ step: FlowStep,
        resolved: [String: String],
        add: (String, String?, String, FlowCheckFinding.Severity) -> Void
    ) {
        let complete = resolved.count == step.arguments.count
        if let tool = FlowExtensionTool(toolName: step.tool) {
            if let description = offered[tool.prefix], description.step(named: tool.step) == nil {
                let message = "\(tool.executableName) does not offer \(tool.step). It offers: \(description.offered)."
                add("unknown_extension_step", nil, message, .error)
            }
        } else if FlowPseudoTool.all.contains(step.tool) {
            let arguments = complete ? resolved : step.arguments
            for problem in FlowPseudoTool.problems(tool: step.tool, arguments: arguments)
                where complete || problem.code == "unknown_argument" {
                add(problem.code, problem.key, problem.message, .error)
            }
        } else if let definition = deviceToolDefinitions[step.tool] {
            let accepted = Set(definition.properties.keys)
            for key in step.arguments.keys.sorted() where !accepted.contains(key) {
                let message = unknownArgumentMessage(tool: step.tool, key: key, accepted: accepted)
                add("unknown_argument", key, message, .error)
            }
            let known = resolved.filter { accepted.contains($0.key) }
            if complete, let refusal = ToolCatalog.validateArguments(
                tool: step.tool, arguments: known, platform: platform
            ) {
                let argument = refusal.structuredContent?.objectValue?["argument"]?.stringValue
                add("invalid_argument", argument, refusal.content, .error)
            }
        } else {
            add(
                "unknown_tool",
                nil,
                "Unknown tool '\(step.tool)'. `amoo capabilities` lists device tools; the flow-only steps are"
                    + " wait, wait_for and screenshot; an extension step is prefix.step.",
                .error
            )
        }
    }
}

/// A decoding failure as a line a flow author can act on: where in the file, and what was expected.
func flowDecodingMessage(_ error: any Error) -> String {
    guard let error = error as? DecodingError else { return "\(error)" }
    let context: DecodingError.Context
    switch error {
    case let .typeMismatch(_, found), let .valueNotFound(_, found), let .dataCorrupted(found):
        context = found
    case let .keyNotFound(key, found):
        let path = flowCodingPath(found.codingPath)
        return "\(path.isEmpty ? "" : path + ": ")missing key '\(key.stringValue)'."
    @unknown default:
        return "\(error)"
    }
    let path = flowCodingPath(context.codingPath)
    return (path.isEmpty ? "" : path + ": ") + context.debugDescription
}

private func flowCodingPath(_ path: [any CodingKey]) -> String {
    path.map { key in key.intValue.map { "[\($0 + 1)]" } ?? (key.stringValue.isEmpty ? "" : ".\(key.stringValue)") }
        .joined()
        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
}

/// `findings` as `amoo flow check` prints them.
func renderFlowCheck(_ findings: [FlowCheckFinding], path: String) -> String {
    let errors = findings.filter { $0.severity == .error }.count
    let warnings = findings.count - errors
    guard !findings.isEmpty else { return "No problems in \(path)." }
    var summary = errors == 1 ? "1 problem" : "\(errors) problems"
    if warnings > 0 {
        summary += warnings == 1 ? ", 1 warning" : ", \(warnings) warnings"
    }
    return (findings.map(\.line) + ["\(summary) in \(path)."]).joined(separator: "\n")
}
