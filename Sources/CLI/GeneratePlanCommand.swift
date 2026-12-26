import AmooCore
import AmooTools
import Foundation
import SessionCompiler
import StudioProtocol
import TestCodeGenerator
import TestSession

/// `amoo generate plan` — recompile a recorded session's `report.json`, or compile a hand-authored
/// `*.amoo.json` flow, into `plan.json` and `flow.json` without a device.
///
/// This is the offline replay path for a recorded scenario: the same deterministic
/// `SessionPlanCompiler` the session-backed executor runs, so control-plane calls are
/// dropped, element-scoped gestures keep their row identity, and identically-labelled elements get
/// role-distinguished names. Feed the result straight to `amoo generate test --plan`.
func renderGeneratePlanHelp() -> String {
    """
    Usage: amoo generate plan (--report <path-to-report.json>
                               | --from-flow <path.amoo.json> [--types-from <run>/report.json])
                              [--out <directory>]
                              [--context <amoo.md|test-context.json>]
                              [--test-name <name>] [--test-description <text>]

      Compiles a session report or an authored flow into plan.json and flow.json.
      Prints the plan JSON to stdout when --out is omitted.
      When a flow pauses with wait before an extension's step, runs that extension's describe to learn
      whether the step depends on the pause, and writes no plan if it cannot.

      --report            Path to the recorded session report.json.
      --from-flow         Path to a hand-written flow (the same *.amoo.json `amoo flow` runs) to
                          compile as if it had been recorded. Steps are {"tool", "arguments"} pairs
                          such as tap_element / set_text / assert_visible; a device_launch_app step
                          supplies the app id, launch arguments and environment instead of becoming
                          a test step. ${ENV} values are kept verbatim, not read from the
                          environment, and `generate test` refuses a plan that still has one —
                          put fixture values in the flow's vars, or bind a helper through
                          --context. Give exactly one of --report and --from-flow.
      --types-from        With --from-flow: the report.json of a run of that flow (amoo flow
                          --output-dir), whose recorded element types name the generated
                          variables. Refused when a step's tool or selector differs from the flow.
      --out               Directory to write plan.json and flow.json into.
      --context           App-owned JSON or Markdown profile with a fenced amoo-context JSON block
                          to fold into testContext. Prose-only Markdown is invalid.
      --test-name         Descriptive test name. Falls back to the flow's file name (sign-in.amoo.json
                          names SignInTest), then the recorded name, then a generic name.
      --test-description  One-line description for the generated test.

    Example (author a plan with no recording, then emit the test):
      amoo generate plan --from-flow Examples/sign-in.amoo.json --test-name SignIn --out out/
      amoo generate test --plan out/plan.json --out Tests/
    """
}

struct GeneratePlanOptions: Equatable {
    /// Exactly one of `reportPath` and `flowPath` is set.
    var reportPath: String?
    var flowPath: String?
    var outputDirectory: String?
    var contextPath: String?
    var testName: String?
    var testDescription: String?
    /// A flow run's `report.json` lending its recorded element types to `flowPath`'s plan.
    var typesFromPath: String?
}

enum GeneratePlanParseError: Error, CustomStringConvertible {
    case usage
    case missingValue(flag: String)
    case unexpectedArgument(String)
    case conflictingInputs
    case typesNeedFlow

    var description: String {
        switch self {
        case .usage: renderGeneratePlanHelp()
        case let .missingValue(flag): "Missing value for \(flag)."
        case let .unexpectedArgument(arg): "Unexpected argument '\(arg)'."
        case .conflictingInputs: "Pass exactly one of --report and --from-flow."
        case .typesNeedFlow: "--types-from needs --from-flow: it lends a flow run's element types to that flow."
        }
    }
}

// One linear flag-parsing switch; the branch count is inherent, not accidental complexity.
// swiftlint:disable:next cyclomatic_complexity
func parseGeneratePlanOptions(args: [String]) throws -> GeneratePlanOptions {
    guard !args.isEmpty else { throw GeneratePlanParseError.usage }
    var reportPath: String?
    var flowPath: String?
    var outputDirectory: String?
    var contextPath: String?
    var testName: String?
    var testDescription: String?
    var typesFromPath: String?
    var index = 0
    while index < args.count {
        let flag = args[index]
        guard flag.hasPrefix("--") else { throw GeneratePlanParseError.unexpectedArgument(flag) }
        let valueIndex = index + 1
        guard valueIndex < args.count else { throw GeneratePlanParseError.missingValue(flag: flag) }
        let value = args[valueIndex]
        switch flag {
        case "--report": reportPath = value
        case "--from-flow": flowPath = value
        case "--out": outputDirectory = value
        case "--context": contextPath = value
        case "--test-name": testName = value
        case "--test-description": testDescription = value
        case "--types-from": typesFromPath = value
        default: throw GeneratePlanParseError.unexpectedArgument(flag)
        }
        index += 2
    }
    if reportPath != nil, flowPath != nil {
        throw GeneratePlanParseError.conflictingInputs
    }
    guard reportPath != nil || flowPath != nil else { throw GeneratePlanParseError.missingValue(flag: "--report") }
    if typesFromPath != nil, flowPath == nil {
        throw GeneratePlanParseError.typesNeedFlow
    }
    return GeneratePlanOptions(
        reportPath: reportPath,
        flowPath: flowPath,
        outputDirectory: outputDirectory,
        contextPath: contextPath,
        testName: testName,
        testDescription: testDescription,
        typesFromPath: typesFromPath
    )
}

/// Turns a hand-written flow into the session report a recording of it would have produced, so the
/// one deterministic compiler serves both. The first `device_launch_app` step becomes the report's app
/// id and launch configuration (a recording keeps those on the report, not as a step); every other
/// step, a later launch included, is an action. A terminate of that app before its first launch is
/// dropped, since a generated test's fresh launch already does it. Steps are spaced apart so the
/// compiler's retry-collapse never merges two deliberate, identical taps.
///
/// `${name}` references to the flow's own `vars` are resolved, as `amoo flow` resolves them, and a
/// step with `repeat` contributes one action per run. References to anything else stay literal: the
/// environment is where credentials live, and they must never be written into a generated test.
func sessionReport(fromFlow flow: TestFlow, name: String) -> SessionReport {
    flowSession(flow, name: name).report
}

/// The report a flow stands for, and for each of its actions the index of the flow step it came from.
/// The report a flow stands for, with what the plan needs that a report does not hold.
struct FlowSession {
    var report: SessionReport
    /// For each action, the index of the flow step it came from.
    var actionSteps: [Int]
    /// For each action whose step held a `${name}` reference, its arguments as written, by action index.
    var writtenArguments: [Int: [String: String]]
    /// How many actions came from steps before the flow's first launch.
    var preLaunchActions = 0
}

func flowSession(
    _ flow: TestFlow,
    name: String,
    recordedTypes: [Int: FlowRecordedTypes.Recorded] = [:]
) -> FlowSession {
    var appID = ""
    var launchArguments: [String] = []
    var launchEnvironment: [String: String] = [:]
    var actions: [SessionAction] = []
    var actionSteps: [Int] = []
    var writtenArguments: [Int: [String: String]] = [:]
    let start = Date(timeIntervalSince1970: 0)
    var launched = false
    var preLaunchActions = 0
    for expanded in expandedSteps(of: flow) {
        let step = expanded.step
        // The first launch is the session's configuration; a later one is a step, as in a recording,
        // so the compiler can tell a state-preserving relaunch from a reconfigured one.
        if (step.tool == "device_launch_app" && launched == false) || step.tool == "start_session" {
            if !launched {
                preLaunchActions = actions.count
            }
            launched = true
            appID = step.arguments["app_id"] ?? appID
            launchArguments = step.arguments["launch_args"].map(AppLaunchArguments.parse) ?? launchArguments
            launchEnvironment = step.arguments["environment"]
                .map { DriverToolExecutor.parseEnvironment($0) } ?? launchEnvironment
            continue
        }
        // Flow-only steps lower to what a recording would hold: waiting for an element is an
        // assertion, and pauses, idle waits and screenshots reproduce nothing in a test.
        guard let (tool, arguments) = flowStepForPlan(step) else { continue }
        if expanded.written.arguments != step.arguments, let (_, writtenForm) = flowStepForPlan(expanded.written) {
            writtenArguments[actions.count] = writtenForm
        }
        let at = start.addingTimeInterval(Double(actions.count) * flowStepSpacingSeconds)
        actions.append(flowAction(
            tool,
            arguments: FlowWarmRelaunch.planArguments(arguments, of: step),
            at: at,
            flowName: name,
            recorded: recordedTypes[expanded.index]
        ))
        actionSteps.append(expanded.index)
    }
    let report = SessionReport(
        sessionID: name,
        appID: appID,
        deviceID: flow.deviceID ?? "booted",
        platform: flow.platform.lowercased(),
        startedAt: start,
        endedAt: start.addingTimeInterval(Double(actions.count) * flowStepSpacingSeconds),
        durationSeconds: Double(actions.count) * flowStepSpacingSeconds,
        actionCount: actions.count,
        errorCount: 0,
        isActive: false,
        actions: actions,
        launchArguments: launchArguments,
        launchEnvironment: launchEnvironment
    )
    return FlowSession(
        report: report,
        actionSteps: actionSteps,
        writtenArguments: writtenArguments,
        preLaunchActions: preLaunchActions
    )
}

/// One flow step as the recorded action a plan compiles, with the types a run recorded for it.
private func flowAction(
    _ tool: String,
    arguments: [String: String],
    at timestamp: Date,
    flowName: String,
    recorded: FlowRecordedTypes.Recorded?
) -> SessionAction {
    SessionAction(
        timestamp: timestamp,
        toolName: tool,
        arguments: arguments,
        result: "authored in \(flowName)",
        isError: false,
        intent: flowIntent(forTool: tool, arguments: arguments),
        targetElementType: recorded?.elementType,
        targetToolkitType: recorded?.toolkitType
    )
}

/// The report a plan compiles from a flow, and the flow's calls as plan groups.
private func planSession(
    _ flow: TestFlow,
    at url: URL,
    recordedTypes: [Int: FlowRecordedTypes.Recorded]
) -> (session: FlowSession, groups: [StudioPlanGroup]) {
    let session = flowSession(flow, name: url.deletingPathExtension().lastPathComponent, recordedTypes: recordedTypes)
    return (session, planGroups(for: flow, actionSteps: session.actionSteps))
}

/// The flow's expanded calls as plan groups, each over the actions its steps produced.
func planGroups(for flow: TestFlow, actionSteps: [Int]) -> [StudioPlanGroup] {
    flow.callGroups.indices.map { id in
        let group = flow.callGroups[id]
        let stepIndexes = flow.steps.indices.filter { flow.steps[$0].groupInstances.contains(id) }
        let actions = actionSteps.indices.filter { stepIndexes.contains(actionSteps[$0]) }
        // A group that produced no action sits before the first action after its steps.
        let next = stepIndexes.last.map { last in actionSteps.firstIndex { $0 > last } ?? actionSteps.count }
            ?? actionSteps.count
        return StudioPlanGroup(
            id: "group-\(id + 1)",
            name: group.name,
            flow: group.flow,
            arguments: group.arguments,
            defaults: group.defaults.isEmpty ? nil : group.defaults,
            firstAction: actions.first ?? next,
            lastAction: actions.last ?? next - 1,
            parent: group.parent.map { "group-\($0 + 1)" }
        )
    }
}

/// The tool and arguments a flow step contributes to a plan, or `nil` when it contributes nothing.
func flowStepForPlan(_ step: TestFlow.Step) -> (tool: String, arguments: [String: String])? {
    switch step.tool {
    case FlowPseudoTool.wait, FlowPseudoTool.screenshot:
        return nil
    case FlowPseudoTool.waitFor:
        guard boolFlowArgument(step.arguments["idle"]) != true else { return nil }
        return ("assert_visible", flowWaitAssertionArguments(step.arguments))
    default:
        return (step.tool, step.arguments)
    }
}

/// Longer than the compiler's retry-tap window, so repeated identical steps stay separate.
private let flowStepSpacingSeconds = 5.0

/// Mirrors how the recorder classifies a live call: queries are diagnostics, `assert_*` are
/// assertions, everything else is a step to reproduce.
func flowIntent(forTool tool: String, arguments: [String: String]) -> SessionAction.Intent {
    if tool.hasPrefix("assert_") || tool == "check_accessibility"
        || (tool == "audit_accessibility_native" && boolFlowArgument(arguments["fail_on_issues"]) == true) {
        return .assertion
    }
    let queries: Set = [
        "find_elements", "get_view_hierarchy", "get_screen_context", "describe_screen",
        "take_screenshot", "record_video", "start_recording", "stop_recording", "current_app", "list_devices",
        "list_apps", "device_pull_app_file", "get_posture"
    ]
    return queries.contains(tool) ? .diagnostic : .testStep
}

/// `test` with what the flow (or recording) asked for beyond its steps: the extensions it declared
/// and their `vars`, and whether system prompts are answered (the flow's top-level
/// `dismiss_system_dialogs`, or the argument on any step).
private func declaringFlowOptions(
    _ test: StudioAuthoredTest,
    flow: TestFlow?,
    report: SessionReport
) -> StudioAuthoredTest {
    let answers = flow?.dismissSystemDialogs == true || report.actions.contains { action in
        ["true", "1", "yes"].contains(action.arguments["dismiss_system_dialogs"]?.lowercased() ?? "")
    }
    return test.declaringExtensions(flow?.extensions ?? [], vars: flow?.vars ?? [:]).answeringSystemDialogs(answers)
}

/// The flow `vars` the plan's `references` use, following one variable's reference to another, so
/// `generate test` can fill the ones a test context does not map.
private func referencedVars(of test: StudioAuthoredTest, in vars: [String: String]) -> [String: String] {
    var pending = (test.compiledPlan?.toolOperations ?? []).flatMap { ($0.references ?? [:]).values }
    var kept: [String: String] = [:]
    while let value = pending.popLast() {
        for name in FlowVariableText.identifierReferences(in: value) where kept[name] == nil {
            guard let variable = vars[name] else { continue }
            kept[name] = variable
            pending.append(variable)
        }
    }
    return kept
}

/// The test a flow names by its file: `sign-out.amoo.json` is `sign-out`, which generates
/// `SignOutTest`. `--test-name` overrides it.
func testName(forFlowAt url: URL) -> String? {
    var name = url.lastPathComponent
    for suffix in [".json", ".amoo"] where name.hasSuffix(suffix) {
        name.removeLast(suffix.count)
    }
    return name.isEmpty ? nil : name
}

/// Why `generate plan` will not compile a flow, as the command's result.
private struct PlanFlowRefusal: Error {
    var result: CLIResult
}

/// The flow at `url` with its calls expanded, refused when it has no steps, an unknown platform, a
/// misplaced `warm_relaunch_ok`, or a launch inside a called flow: the plan reads the app's launch
/// configuration from a top-level step.
private func planFlow(at url: URL) throws -> TestFlow {
    let flow: TestFlow
    do {
        flow = try FlowCall.expand(JSONDecoder().decode(TestFlow.self, from: Data(contentsOf: url)), at: url)
    } catch let error as FlowCallError {
        throw PlanFlowRefusal(result: CLIResult(output: error.description, exitCode: 65))
    }
    guard !flow.steps.isEmpty else {
        throw PlanFlowRefusal(result: CLIResult(output: "Flow has no steps: \(url.path)", exitCode: 64))
    }
    guard Platform(rawValue: flow.platform.lowercased()) != nil else {
        throw PlanFlowRefusal(result: CLIResult(output: "Unknown flow platform '\(flow.platform)'.", exitCode: 64))
    }
    if let launch = flow.steps.first(where: { $0.group != nil && flowLaunchTools.contains($0.tool) }) {
        let output = "The called flow \(launch.group ?? "") launches the app (\(launch.tool)); generate plan"
            + " needs the launch at the top level of the flow, so move it out of the called flow."
        throw PlanFlowRefusal(result: CLIResult(output: output, exitCode: 65))
    }
    if let misplaced = FlowWarmRelaunch.misplaced(in: flow).first {
        throw PlanFlowRefusal(result: CLIResult(output: misplaced.line, exitCode: 65))
    }
    if let refusal = unknownFlowToolRefusal(flow) {
        throw PlanFlowRefusal(result: refusal)
    }
    return flow
}

/// What a plan compiles from: a flow's report and what the plan keeps of the flow, or a recording.
private struct PlanInput {
    var report: SessionReport
    var flow: TestFlow?
    var groups: [StudioPlanGroup] = []
    var writtenArguments: [Int: [String: String]] = [:]
    var preLaunchActions = 0
    var optionalActions: Set<Int> = []
    /// What the plan changes of the flow that compiling the report cannot see: the pauses it leaves out
    /// before steps whose result can still change, and an optional launch it requires.
    var flowWarnings: [StudioPlanWarning] = []
}

private func planInput(_ options: GeneratePlanOptions, describer: any FlowExtensionDescribing) throws -> PlanInput {
    if let flowPath = options.flowPath {
        let flowURL = URL(fileURLWithPath: (flowPath as NSString).expandingTildeInPath)
        let flow = try planFlow(at: flowURL)
        var recordedTypes: [Int: FlowRecordedTypes.Recorded] = [:]
        if let typesPath = options.typesFromPath {
            do {
                let url = URL(fileURLWithPath: (typesPath as NSString).expandingTildeInPath)
                recordedTypes = try FlowRecordedTypes.load(url, for: flow)
            } catch let refusal as FlowRecordedTypes.Refusal {
                throw PlanFlowRefusal(result: CLIResult(output: refusal.message, exitCode: 65))
            }
        }
        let planned = planSession(flow, at: flowURL, recordedTypes: recordedTypes)
        let actionSteps = planned.session.actionSteps
        return try PlanInput(
            report: planned.session.report,
            flow: flow,
            groups: planned.groups,
            writtenArguments: planned.session.writtenArguments,
            preLaunchActions: planned.session.preLaunchActions,
            optionalActions: OptionalFlowSteps.actions(of: flow, actionSteps: actionSteps),
            flowWarnings: OptionalFlowSteps.launchWarnings(for: flow, actionSteps: actionSteps)
                + DroppedWaits.warnings(for: flow, at: flowURL, actionSteps: actionSteps, describer: describer)
        )
    }
    guard let reportPath = options.reportPath else {
        throw GeneratePlanParseError.missingValue(flag: "--report")
    }
    let reportURL = URL(fileURLWithPath: (reportPath as NSString).expandingTildeInPath)
    return try PlanInput(report: SessionReport.makeJSONDecoder().decode(
        SessionReport.self,
        from: Data(contentsOf: reportURL)
    ))
}

func runGeneratePlanCommand(
    options: GeneratePlanOptions,
    describer: any FlowExtensionDescribing = ProcessFlowExtensionDescriber()
) throws -> CLIResult {
    let input: PlanInput
    do {
        input = try planInput(options, describer: describer)
    } catch let refusal as PlanFlowRefusal {
        return refusal.result
    } catch let undecided as DroppedWaits.Undecided {
        return CLIResult(output: undecided.description, exitCode: 65)
    } catch let unknown as DroppedWaits.UnknownCount {
        return CLIResult(output: unknown.description, exitCode: 65)
    }
    let report = input.report

    guard let platform = Platform(lenient: report.platform) else {
        throw SessionPlanCompilerError.unsupportedPlatform(report.platform)
    }
    let context = try options.contextPath.map {
        try RepositoryTestProfile.load(URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath), platform: platform)
    } ?? RepositoryTestProfile.discover(platform: platform)
    var result = try SessionPlanCompiler.compile(
        report: report,
        testName: options.testName ?? options.flowPath.flatMap { testName(forFlowAt: URL(fileURLWithPath: $0)) },
        testDescription: options.testDescription,
        context: context,
        optionalActions: input.optionalActions
    )
    var studioTest = result.studioTest
    studioTest = declaringFlowOptions(studioTest, flow: input.flow, report: report).declaringGroups(input.groups)
    studioTest = SessionPlanCompiler.attachingReferences(
        to: studioTest, actions: report.actions, writtenArguments: input.writtenArguments
    )
    studioTest = studioTest.declaringVars(referencedVars(of: studioTest, in: input.flow?.vars ?? [:]))
    studioTest = SessionPlanCompiler.launching(studioTest, afterActions: input.preLaunchActions)
    if let plan = studioTest.compiledPlan, !input.flowWarnings.isEmpty {
        studioTest = studioTest.replacingPlan(plan.replacingWarnings((plan.warnings ?? []) + input.flowWarnings))
    }
    result = CompileSessionToPlanResult(
        testFlow: result.testFlow,
        studioTest: studioTest,
        warnings: result.warnings + input.flowWarnings,
        retryRunObservations: result.retryRunObservations,
        retryTapIntervalSeconds: result.retryTapIntervalSeconds
    )

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    let planData = try encoder.encode(result.studioTest)

    guard let outputDirectory = options.outputDirectory else {
        return CLIResult(output: String(bytes: planData, encoding: .utf8) ?? "", exitCode: 0)
    }
    let directoryURL = URL(fileURLWithPath: (outputDirectory as NSString).expandingTildeInPath)
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    let planURL = directoryURL.appendingPathComponent("plan.json")
    let flowURL = directoryURL.appendingPathComponent("flow.json")
    try planData.write(to: planURL)
    try encoder.encode(result.testFlow).write(to: flowURL)

    let warningNote = result.warnings.isEmpty ? "" : " (\(result.warnings.count) warning(s))"
    return CLIResult(
        output: "Wrote \(planURL.path) and \(flowURL.path)\(warningNote)",
        exitCode: 0
    )
}
