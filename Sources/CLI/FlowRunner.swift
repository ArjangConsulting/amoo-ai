import AmooCore
import AmooTools
import Foundation
import StudioProtocol
import TestSession

// MARK: - Step execution

/// Where a flow run reads variables from and writes screenshots to.
struct FlowRunContext: Sendable {
    /// Built-ins first, then the flow's `vars`, then `--var` overrides, then the environment.
    var variables: [String: String]
    var environment: [String: String]
    var outputDirectory: URL?
    var continueOnError: Bool
    /// The project's `screenshots` defaults, from the `amoo.config.json` above the flow file.
    var screenshotPolicy = ScreenshotPolicy.standard
    /// Which steps save the screen: a failed one after it, and with `actions` every action before it.
    var screenshotCapture = ScreenshotCapture.failures
    /// The adopted runtime's run folder, where screens go without `--output-dir`.
    var runDirectory: URL?
    /// Time source for waits, injectable so tests do not sleep.
    var sleep: @Sendable (Swift.Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// The flow extensions this run uses (`prefix.step` tools); `nil` when the flow uses none.
    var extensions: FlowExtensionSession?
    /// The apps this run launched, for `terminate_app_at_end`.
    var launchedApps = FlowLaunchedApps()
    /// Values no step result may show: each `--var` value, each environment value the flow reads,
    /// and each flow var whose name reads as a secret.
    var secrets = ArtifactRedactor()

    init(
        variables: [String: String] = [:],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        outputDirectory: URL? = nil,
        continueOnError: Bool = false
    ) {
        self.variables = variables
        self.environment = environment
        self.outputDirectory = outputDirectory
        self.continueOnError = continueOnError
    }
}

/// One step's result, as `report.json` records it.
struct FlowStepRecord: Encodable, Equatable {
    var number: Int
    var name: String
    var tool: String
    /// 1-based, for a step with `repeat`.
    var repetition: Int?
    /// `passed`, `failed` or `optional_failed`.
    var status: String
    var elapsedMilliseconds: Int
    /// Wall-clock start and end, Unix seconds with fractions, so a step lines up with records kept
    /// elsewhere: a mock server's request history, backend logs.
    var startedAt: Double?
    var endedAt: Double?
    var message: String
    /// The tool's structured result: for a failed assertion, its `failure_kind` and last observed state.
    var result: Value?
    /// For a failed step: the screen as it was when the step failed.
    var failureScreenshot: String?
    /// With `--screenshots actions`: the screen the step started from.
    var beforeScreenshot: String?
    /// The called flow the step came from (`sign-in`, or `checkout/sign-in` when nested).
    var group: String?

    enum CodingKeys: String, CodingKey {
        case number, name, tool, repetition, status, message, result, group
        case failureScreenshot = "failure_screenshot"
        case beforeScreenshot = "before_screenshot"
        case elapsedMilliseconds = "elapsed_ms"
        case startedAt = "started_at"
        case endedAt = "ended_at"
    }
}

/// The outcome of every step a flow ran.
struct FlowRunResult: Equatable {
    var lines: [String] = []
    var steps: [FlowStepRecord] = []
    var passed = 0
    var failed = 0
    /// Optional steps that failed: reported, but not failures of the run.
    var optionalFailed = 0
    /// Whether the run ended early on a failed step with `on_error: stop`.
    var stopped = false
    /// Videos saved by `--record-video` or a `start_recording` step left running at the end.
    var recordings: [String] = []
    /// What each extension said at `flow_end`. Reported only: it never changes `succeeded`.
    var teardown: [FlowTeardownNote] = []

    var succeeded: Bool {
        failed == 0
    }
}

/// Replaces each `${name}` in `value`, looking in `variables` and then the environment. A name found
/// in neither is an error, so a typo does not silently type the literal text `${name}`.
///
/// A variable's own value may refer to other variables (`"env": "SESSION=${session}"` with
/// `--var session=…`), and those are resolved too: a literal `${…}` reaching the app is never
/// intended. Environment values are taken as written, since a secret may contain `${`.
func interpolateFlowVariables(
    in value: String,
    variables: [String: String],
    environment: [String: String]
) throws -> String {
    try interpolateFlowVariables(in: value, variables: variables, environment: environment, resolving: [])
}

private func interpolateFlowVariables(
    in value: String,
    variables: [String: String],
    environment: [String: String],
    resolving: [String]
) throws -> String {
    var output = ""
    var rest = Substring(value)
    while let open = rest.range(of: "${") {
        output += rest[..<open.lowerBound]
        guard let close = rest[open.upperBound...].firstIndex(of: "}") else {
            output += rest[open.lowerBound...]
            return output
        }
        let name = String(rest[open.upperBound ..< close])
        if let variable = variables[name] {
            guard !resolving.contains(name) else {
                let chain = (resolving + [name]).map { "${\($0)}" }.joined(separator: " -> ")
                throw AmooError.commandFailed(command: "flow", output: "Variable refers to itself: \(chain)")
            }
            output += try interpolateFlowVariables(
                in: variable, variables: variables, environment: environment, resolving: resolving + [name]
            )
        } else if let resolved = environment[name] {
            output += resolved
        } else {
            throw AmooError.commandFailed(command: "flow", output: "Missing variable or environment value: \(name)")
        }
        rest = rest[rest.index(after: close)...]
    }
    output += rest
    return output
}

/// Runs `flow.steps` against `executor`, honouring `on_error`, `repeat`, variables and the
/// flow-only steps in ``FlowPseudoTool``.
func runFlowSteps(
    _ flow: TestFlow,
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> FlowRunResult {
    guard let extensions = context.extensions else {
        var result = await runFlowStepSequence(flow, executor: executor, context: context)
        if flow.terminateAppAtEnd {
            _ = await terminateLaunchedApps(executor: executor, context: context, into: &result)
        }
        return result
    }
    do {
        try await extensions.start(prefixes: flow.extensionPrefixes, steps: flow.steps, variables: context.variables)
    } catch {
        var result = FlowRunResult()
        result.failed = 1
        result.stopped = true
        result.lines.append("✗ Flow extensions did not start: \(error)")
        return result
    }
    var result = await runFlowStepSequence(flow, executor: executor, context: context)
    let terminated = flow.terminateAppAtEnd
        ? await terminateLaunchedApps(executor: executor, context: context, into: &result)
        : false
    let launched = await context.launchedApps.appIDs.count
    result.teardown = await extensions.end(passed: result.succeeded, appsLaunched: launched, appTerminated: terminated)
    result.lines += result.teardown.map(\.line)
    return result
}

/// The apps a flow run launched, in launch order.
actor FlowLaunchedApps {
    private(set) var appIDs: [String] = []

    func record(_ appID: String) {
        if !appIDs.contains(appID) {
            appIDs.append(appID)
        }
    }
}

/// Ends every app the run launched, newest first, and reports each. Whether all of them ended: an
/// extension learns it from `flow_end`'s `app_terminated`. A run that launched nothing ended nothing.
private func terminateLaunchedApps(
    executor: any ToolExecutor,
    context: FlowRunContext,
    into result: inout FlowRunResult
) async -> Bool {
    let appIDs = await context.launchedApps.appIDs
    var allEnded = !appIDs.isEmpty
    for appID in appIDs.reversed() {
        let outcome = await executor.execute(toolName: "device_terminate_app", arguments: ["app_id": appID])
        if outcome.isError {
            allEnded = false
            result.lines.append("– terminate_app_at_end: \(appID) did not end: \(outcome.content)")
        } else {
            result.lines.append("• terminate_app_at_end: ended \(appID)")
        }
    }
    return allEnded
}

/// A launch step's resolved `arguments` with an extension's launch environment joined beneath any
/// key the flow sets itself, so the app under test reaches what the extension set up for this run.
/// It runs after `${name}` resolution: an `environment` written as `${launch_env}` is only a list
/// of keys once resolved.
func applyingFlowExtensionLaunchEnvironment(
    _ launchEnvironment: [String: String],
    toTool tool: String,
    arguments: [String: String]
) -> [String: String] {
    guard !launchEnvironment.isEmpty, flowLaunchTools.contains(tool) else { return arguments }
    var lowered = arguments
    let explicit = AppLaunchEnvironment.parse(arguments["environment"])
    let environment = launchEnvironment.merging(explicit) { _, flow in flow }
    lowered["environment"] = environment.sorted { $0.key < $1.key }
        .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
    return lowered
}

/// The steps that launch the app, so an extension's launch environment reaches every launch.
let flowLaunchTools: Set = ["start_session", "device_launch_app"]

private func runFlowStepSequence(
    _ flow: TestFlow,
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> FlowRunResult {
    var result = FlowRunResult()
    for (index, original) in flow.steps.enumerated() {
        let step = withoutRedundantEffectCheck(original, next: flow.steps.dropFirst(index + 1).first)
        let label = step.name ?? step.tool
        // Output names the called flow a step came from; file names keep the plain label.
        let shown = (step.group.map { "\($0) › " } ?? "") + label
        let policy = context.continueOnError ? .continue : step.onError ?? flow.onError
        for repetition in 0 ..< max(1, step.repeatCount ?? 1) {
            let suffix = (step.repeatCount ?? 1) > 1 ? " [\(repetition + 1)/\(step.repeatCount ?? 1)]" : ""
            let stem = "\(label)\(suffix)"
            let before = await captureBeforeScreen(step, stem: stem, number: index + 1, executor, context)
            let started = ContinuousClock.now
            let startedAt = Date().timeIntervalSince1970
            // Nothing acts on an optional step's failure, so it returns when its own work ends.
            let outcome = await FailureFollowUp.$skipped.withValue(step.optional) {
                await failingUnmetExpectation(
                    runFlowStep(step, number: index + 1, executor: executor, context: context)
                )
            }.redacted(using: context.secrets)
            let endedAt = Date().timeIntervalSince1970
            // The step's own time: the failure screenshot after it is not part of it.
            let elapsed = milliseconds(since: started)
            // The screen as the step left it, before anything else can change it.
            let screenshot = outcome.isError && !step.optional && context.screenshotCapture != .off
                ? await captureFailureScreen(
                    stem: "\(label)\(suffix)", number: index + 1, executor: executor, context: context
                )
                : nil
            result.steps.append(FlowStepRecord(
                number: index + 1,
                name: label,
                tool: step.tool,
                repetition: (step.repeatCount ?? 1) > 1 ? repetition + 1 : nil,
                status: !outcome.isError ? "passed" : step.optional ? "optional_failed" : "failed",
                elapsedMilliseconds: elapsed,
                startedAt: startedAt,
                endedAt: endedAt,
                message: outcome.content,
                result: outcome.structuredContent,
                failureScreenshot: screenshot?.path,
                beforeScreenshot: before,
                group: step.group
            ))
            if outcome.isError, step.optional {
                result.optionalFailed += 1
                let reason = optionalFailureLine(outcome.content, reported: context.outputDirectory != nil)
                result.lines.append("– \(index + 1). \(shown)\(suffix) (optional): \(reason)")
            } else if outcome.isError {
                result.failed += 1
                result.lines.append(
                    "✗ \(index + 1). \(shown)\(suffix): \(outcome.content)"
                        + (screenshot.map { "\n  " + $0.line } ?? "")
                )
                if policy == .stop {
                    result.stopped = true
                    return result
                }
            } else {
                result.passed += 1
                result.lines.append("✓ \(index + 1). \(shown)\(suffix): \(outcome.content)")
            }
        }
    }
    return result
}

/// `outcome` as a failure when the flow could not verify the tap's postcondition.
///
/// `tap_element` reports an unmet expectation without failing, because the tap was dispatched and a
/// caller that retried an error could tap a toggle back. A flow has no such caller: the expectation
/// is its postcondition, and passing the step let a flow go on to fail one step later with a
/// misleading "no element matched".
func failingUnmetExpectation(_ outcome: ToolResult) -> ToolResult {
    guard !outcome.isError, var fields = outcome.structuredContent?.objectValue else { return outcome }
    let failureKind: String
    if fields["expected_effect_met"] == .bool(false) {
        failureKind = "expectation_not_met"
    } else if fields["expectation_status"] == .string("unverified") {
        failureKind = "expectation_unverified"
    } else {
        return outcome
    }
    fields["failure_kind"] = .string(failureKind)
    return ToolResult(content: outcome.content, isError: true, structuredContent: .object(fields))
}

/// `step` with `check_effect: false` when it is a `tap_element` that leaves the choice open and the
/// next step verifies the outcome itself (an assertion, `wait_for`, or a `scroll_to_element` that fails
/// when the tap did not open its screen). The tap's own effect check
/// re-reads the hierarchy until the screen changes, about half a second per tap, only to report what
/// that next step proves anyway. The check that the tap would not land on something covering the
/// target still runs.
func withoutRedundantEffectCheck(_ step: TestFlow.Step, next: TestFlow.Step?) -> TestFlow.Step {
    guard step.tool == "tap_element", step.arguments["check_effect"] == nil,
          step.arguments["effect_timeout_ms"] == nil, let next,
          next.tool.hasPrefix("assert_") || next.tool == "scroll_to_element"
          || (next.tool == FlowPseudoTool.waitFor && next.arguments["idle"] == nil)
    else { return step }
    var lighter = step
    lighter.arguments["check_effect"] = "false"
    return lighter
}

// One branch per flow-only step, then the device tool path; splitting it would only scatter the dispatch.
// swiftlint:disable:next cyclomatic_complexity
private func runFlowStep(
    _ step: TestFlow.Step,
    number: Int,
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> ToolResult {
    var variables = context.variables
    var extensionEnvironment: [String: String] = [:]
    if let extensions = context.extensions {
        let extensionVariables = await extensions.variables
        extensionEnvironment = await extensions.launchEnvironment
        variables.merge(extensionVariables) { _, fromExtension in fromExtension }
    }
    let resolve = { (value: String) throws -> String in
        try interpolateFlowVariables(in: value, variables: variables, environment: context.environment)
    }
    if let tool = FlowExtensionTool(toolName: step.tool) {
        guard let extensions = context.extensions else {
            return .error("\(step.tool) needs the \(tool.executableName) flow extension, which this run did not start.")
        }
        let written = step.extensionArguments ?? step.arguments.mapValues(Value.string)
        do {
            let arguments = try Value.object(written).mappingStrings(resolve)
            return await extensions.runStep(tool, name: step.name, number: number, arguments: arguments)
        } catch {
            return .error("\(error)")
        }
    }
    let arguments: [String: String]
    do {
        arguments = try applyingFlowExtensionLaunchEnvironment(
            extensionEnvironment, toTool: step.tool, arguments: step.arguments.mapValues(resolve)
        )
    } catch {
        return .error("\(error)")
    }
    switch step.tool {
    case FlowPseudoTool.wait:
        return await runFlowWait(arguments, context: context)
    case FlowPseudoTool.waitFor:
        return await runFlowWaitFor(arguments, executor: executor, context: context)
    case FlowPseudoTool.call:
        return .error("A call step runs only through a flow file, which expands it when the flow loads.")
    case FlowPseudoTool.screenshot:
        return await runFlowScreenshot(arguments, name: step.name, number: number, executor: executor, context: context)
    default:
        let outcome = await executor.execute(
            toolName: step.tool,
            arguments: flowOutputArguments(arguments, tool: step.tool, outputDirectory: context.outputDirectory)
        )
        if flowLaunchTools.contains(step.tool), !outcome.isError, let appID = arguments["app_id"], !appID.isEmpty {
            await context.launchedApps.record(appID)
        }
        return outcome
    }
}

private func runFlowWait(_ arguments: [String: String], context: FlowRunContext) async -> ToolResult {
    let milliseconds = arguments["duration_ms"].flatMap(Int.init)
        ?? arguments["seconds"].flatMap(Double.init).flatMap { Int(exactly: ($0 * 1000).rounded(.towardZero)) }
    guard let milliseconds, (0 ... 600_000).contains(milliseconds) else {
        return .error("wait needs duration_ms (0-600000) or seconds.")
    }
    await context.sleep(.milliseconds(milliseconds))
    return .success("Waited \(milliseconds)ms")
}

private func runFlowWaitFor(
    _ arguments: [String: String],
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> ToolResult {
    let timeoutMS = arguments["timeout_ms"].flatMap(Int.init) ?? 10000
    if boolFlowArgument(arguments["idle"]) == true {
        let stableMS = arguments["stable_ms"].flatMap(Int.init) ?? 500
        return await waitForIdleScreen(timeoutMS: timeoutMS, stableMS: stableMS, executor: executor, context: context)
    }
    guard arguments["id"] != nil || arguments["label"] != nil || arguments["contains_text"] != nil else {
        return .error("wait_for needs id, label or contains_text, or idle=true.")
    }
    return await executor.execute(toolName: "assert_visible", arguments: flowWaitAssertionArguments(arguments))
}

func flowWaitAssertionArguments(_ arguments: [String: String]) -> [String: String] {
    var forwarded = arguments
    forwarded["idle"] = nil
    forwarded["stable_ms"] = nil
    forwarded["timeout_ms"] = String(arguments["timeout_ms"].flatMap(Int.init) ?? 10000)
    return forwarded
}

/// Polls the screen summary until it stops changing for `stableMS`, so a screenshot is not taken
/// mid-transition or before the first frame renders.
private func waitForIdleScreen(
    timeoutMS: Int,
    stableMS: Int,
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> ToolResult {
    let interval = 250
    var elapsed = 0
    var stableFor = 0
    var previous: String?
    while elapsed <= timeoutMS {
        let current = await executor.execute(toolName: "get_screen_context", arguments: [:])
        if current.isError {
            return current
        }
        stableFor = current.content == previous ? stableFor + interval : 0
        if stableFor >= stableMS {
            return .success("Screen idle for \(stableMS)ms")
        }
        previous = current.content
        await context.sleep(.milliseconds(interval))
        elapsed += interval
    }
    return .error("Screen was still changing after \(timeoutMS)ms.")
}

private func runFlowScreenshot(
    _ arguments: [String: String],
    name: String?,
    number: Int,
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> ToolResult {
    guard let directory = context.outputDirectory else {
        return .error("screenshot needs an output directory: pass --output-dir.")
    }
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
        return .error("Cannot create \(directory.path): \(error)")
    }
    let stem = flowFileStem(arguments["name"] ?? name ?? "screen")
    let file = directory.appending(path: String(format: "%02d-%@.png", number, stem))
    var forwarded = arguments.filter { $0.key != "name" }
    forwarded["output"] = file.path
    forwarded["return_image"] = "false"
    // Flow captures are checked-in evidence and `shots diff` baselines, so they keep native pixels
    // unless the step sets its own scale or the project set `screenshots.scale`, which then sizes
    // them like every other capture. A full-resolution capture an agent then views costs it full
    // image tokens.
    if forwarded["scale"] == nil, context.screenshotPolicy.scale == 1 {
        forwarded["scale"] = "1"
    }
    let result = await executor.execute(toolName: "take_screenshot", arguments: forwarded)
    return result.isError ? result : .success("Saved \(file.path)")
}

func boolFlowArgument(_ raw: String?) -> Bool? {
    switch raw?.lowercased() {
    case "true", "1", "yes": true
    case "false", "0", "no": false
    default: nil
    }
}
