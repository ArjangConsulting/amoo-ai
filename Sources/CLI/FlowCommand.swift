import AmooCore
import AmooTools
import AndroidDriver
import CompanionProtocol
import Foundation
import IOSDriver
import StudioProtocol

/// A reusable device flow: the JSON a checked-in `*.amoo.json` file holds.
struct TestFlow: Codable, Equatable {
    /// What a failed step does to the rest of the run.
    enum OnError: String, Codable, Equatable {
        case stop
        case `continue`
    }

    typealias Step = FlowStep

    var platform: String
    var port: Int?
    var deviceID: String?
    /// Named values steps reference as `${name}`; the environment fills in whatever is not here.
    var vars: [String: String]
    var onError: OnError
    var steps: [Step]
    /// `dismiss_system_dialogs` for every step that does not set it: answer another app's dialog in
    /// front with its harmless button and retry the step once.
    var dismissSystemDialogs = false
    /// Flow extensions to start for the run even when no step uses their prefix: one that only
    /// contributes launch environment (a mock-server session) has no step of its own to name.
    var extensions: [String] = []
    /// End every app the run launched after its last step, failed or not, and before extensions'
    /// `flow_end`: an app left running keeps calling with what the run set up (a released
    /// mock-server session), which a shared server then attributes to another run.
    var terminateAppAtEnd = false
    /// The expanded `call`s, indexed by ``FlowStep/groupInstances``. Not part of the flow file.
    var callGroups: [FlowCallGroup] = []

    init(
        platform: String,
        port: Int? = nil,
        deviceID: String? = nil,
        vars: [String: String] = [:],
        onError: OnError = .stop,
        steps: [Step]
    ) {
        self.platform = platform
        self.port = port
        self.deviceID = deviceID
        self.vars = vars
        self.onError = onError
        self.steps = steps
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case platform
        case port
        case deviceID = "device_id"
        case vars
        case onError = "on_error"
        case steps
        case dismissSystemDialogs = "dismiss_system_dialogs"
        case extensions
        case terminateAppAtEnd = "terminate_app_at_end"
    }

    init(from decoder: any Decoder) throws {
        try rejectUnknownFlowKeys(in: decoder, known: CodingKeys.self, of: "flow")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        platform = try container.decode(String.self, forKey: .platform)
        port = try container.decodeIfPresent(Int.self, forKey: .port)
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
        let scalars = try container.decodeIfPresent([String: FlowScalar].self, forKey: .vars) ?? [:]
        vars = scalars.mapValues(\.text)
        onError = try container.decodeIfPresent(OnError.self, forKey: .onError) ?? .stop
        steps = try container.decode([Step].self, forKey: .steps)
        dismissSystemDialogs = try container.decodeIfPresent(Bool.self, forKey: .dismissSystemDialogs) ?? false
        extensions = try container.decodeIfPresent([String].self, forKey: .extensions) ?? []
        terminateAppAtEnd = try container.decodeIfPresent(Bool.self, forKey: .terminateAppAtEnd) ?? false
        for prefix in extensions where FlowExtensionTool(toolName: "\(prefix).step") == nil {
            throw DecodingError.dataCorruptedError(
                forKey: .extensions,
                in: container,
                debugDescription: "'\(prefix)' is not an extension prefix: lowercase letters, digits and _."
            )
        }
    }

    /// Every extension the run starts, in order of first mention: declared ones, then step prefixes.
    var extensionPrefixes: [String] {
        var prefixes: [String] = []
        for prefix in extensions + steps.compactMap({ FlowExtensionTool(toolName: $0.tool)?.prefix })
            where !prefixes.contains(prefix) {
            prefixes.append(prefix)
        }
        return prefixes
    }
}

/// One step of a ``TestFlow``.
struct FlowStep: Codable, Equatable {
    var name: String?
    var tool: String
    var arguments: [String: String]
    /// `nil` inherits the flow's `on_error`.
    var onError: TestFlow.OnError?
    /// Runs the step this many times in a row (default once).
    var repeatCount: Int?
    /// A step whose outcome does not matter to the check: its failure is reported and the flow
    /// continues, but it does not fail the run. Never a way to make a failing check pass.
    var optional: Bool
    /// Accepts this relaunch's warm start in a generated Android test (``FlowWarmRelaunch``).
    var warmRelaunchOK: Bool
    /// The arguments as written, for a step owned by a flow extension (`prefix.step`), whose
    /// arguments may be JSON objects and arrays. `arguments` then holds each value's text form.
    var extensionArguments: [String: Value]?
    /// A `call` step's `with`: the called flow's parameters, as text.
    var callWith: [String: String]?
    /// The called flow this step came from when a `call` was expanded, `nil` at the top level:
    /// `sign-in`, or `checkout/sign-in` when nested. Not part of the flow file.
    var group: String?
    /// The expanded calls this step came from, outermost first, as indexes into
    /// ``TestFlow/callGroups``. Not part of the flow file.
    var groupInstances: [Int] = []

    init(
        name: String? = nil,
        tool: String,
        arguments: [String: String] = [:],
        onError: TestFlow.OnError? = nil,
        repeatCount: Int? = nil,
        optional: Bool = false,
        warmRelaunchOK: Bool = false,
        extensionArguments: [String: Value]? = nil
    ) {
        self.name = name
        self.tool = tool
        self.arguments = extensionArguments?.mapValues { $0.stringValue ?? $0.jsonText } ?? arguments
        self.extensionArguments = extensionArguments
        self.onError = onError
        self.repeatCount = repeatCount
        self.optional = optional
        self.warmRelaunchOK = warmRelaunchOK
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, tool, arguments, optional
        case onError = "on_error"
        case repeatCount = "repeat"
        case warmRelaunchOK = "warm_relaunch_ok"
    }

    /// Arguments may be written as JSON numbers and booleans (`"timeout_ms": 5000`,
    /// `"first": true`); the tools take strings, so they are normalized here once. An extension
    /// step keeps its arguments as written as well, objects and arrays included.
    init(from decoder: any Decoder) throws {
        try rejectUnknownFlowKeys(in: decoder, known: CodingKeys.self, of: "step")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        tool = try container.decode(String.self, forKey: .tool)
        if FlowExtensionTool(toolName: tool) != nil {
            let values = try container.decodeIfPresent([String: Value].self, forKey: .arguments) ?? [:]
            extensionArguments = values
            arguments = values.mapValues { $0.stringValue ?? $0.jsonText }
        } else if tool == FlowPseudoTool.call {
            let values = try container.decodeIfPresent([String: Value].self, forKey: .arguments) ?? [:]
            do {
                (arguments, callWith) = try FlowCall.decodeArguments(values)
            } catch let error as FlowCallError {
                throw DecodingError.dataCorruptedError(
                    forKey: .arguments, in: container, debugDescription: error.description
                )
            }
        } else {
            let scalars = try container.decodeIfPresent([String: FlowScalar].self, forKey: .arguments) ?? [:]
            arguments = scalars.mapValues(\.text)
        }
        onError = try container.decodeIfPresent(TestFlow.OnError.self, forKey: .onError)
        repeatCount = try container.decodeIfPresent(Int.self, forKey: .repeatCount)
        optional = try container.decodeIfPresent(Bool.self, forKey: .optional) ?? false
        warmRelaunchOK = try container.decodeIfPresent(Bool.self, forKey: .warmRelaunchOK) ?? false
    }

    /// Written flows carry `optional` and `warm_relaunch_ok` only on the steps that set them.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(tool, forKey: .tool)
        if let extensionArguments {
            try container.encode(extensionArguments, forKey: .arguments)
        } else if let callWith {
            var values = arguments.mapValues(Value.string)
            values["with"] = .object(callWith.mapValues(Value.string))
            try container.encode(values, forKey: .arguments)
        } else {
            try container.encode(arguments, forKey: .arguments)
        }
        try container.encodeIfPresent(onError, forKey: .onError)
        try container.encodeIfPresent(repeatCount, forKey: .repeatCount)
        if optional {
            try container.encode(optional, forKey: .optional)
        }
        if warmRelaunchOK {
            try container.encode(warmRelaunchOK, forKey: .warmRelaunchOK)
        }
    }
}

// One help text, printed whole.
// swiftlint:disable:next function_body_length
func renderFlowHelp() -> String {
    """
    Usage: amoo flow check <path.amoo.json> [--var name=value]... [--json]
           amoo flow <path.amoo.json> [--device <id>] [--port <n>] [--runtime-id <id>]
                     [--devices <id[:port],...>] [--output-dir <dir>] [--var name=value]...
                     [--continue-on-error] [--record-video] [--screenshots off|failures|actions]

    `amoo flow check` lists every problem in a flow without a device (`amoo flow check --help`); a
    run makes the same check before step 1 and runs nothing while it finds one.

    Runs a checked-in sequence against one persistent driver connection. Argument values may
    reference ${name}: the flow's "vars", then --var overrides, then the environment, so credentials
    stay out of the file. Argument values can be JSON strings, numbers or booleans.
    Execution stops on the first failed action or assertion unless the step (or the flow) sets
    "on_error": "continue", or --continue-on-error is passed; the exit code is still 1 if any step failed.
    A step with "optional": true is reported when it fails but never stops the flow or fails the
    run; use it only for a step whose outcome does not matter to the check.
    Two outcomes stop the flow whatever on_error or --continue-on-error say, counting the steps after
    them as not run: a failed assertion called with precondition=true (shown as "(precondition)"; the
    run fails, exit 1), and a step whose tool could not tell (shown as "?"; the run is UNKNOWN, exit 4,
    unless an earlier step failed, which outranks it).
    Every run ends with one line: Verdict: PASS|FAIL|UNKNOWN [(reason)]: N passed, N failed,
    N unknown, N not run. Exit codes: 0 pass, 1 fail, 4 unknown, 64 usage, 130/143 ended by a signal.
    SIGINT and SIGTERM stop the run at the step in flight, end its apps (terminate_app_at_end) and
    extensions and write report.json, in about 7 seconds at most; a second one exits at once.
    --output-dir gets report.json on every exit, a flow refused before step 1 included, and an earlier
    run's is removed first: with none there, amoo was killed or could not write it.

    Flow-only steps:
      {"tool": "wait", "arguments": {"duration_ms": 500}}
      {"tool": "wait_for", "arguments": {"id": "home.title", "timeout_ms": 10000}}
      {"tool": "wait_for", "arguments": {"idle": true, "stable_ms": 500}}   first frame / end of animation
      {"tool": "screenshot", "name": "home"}      saved as <output-dir>/NN-home.png
      {"tool": "call", "arguments": {"flow": "lib/sign-in.amoo.json", "with": {"email": "${email}"}}}
                                                 runs that flow's steps here; it reads only with and its
                                                 own vars (docs/device-tools.md)
      {"tool": "start_recording", "arguments": {"output": "${output_dir}/tap.mp4"}} ... stop_recording
    ${output_dir} is --output-dir; ${evidence_dir} defaults to it, and "vars" or --var may set another.
    A step may also set "repeat": N to run N times. "warm_relaunch_ok": true on a later device_launch_app
    silences `generate test`'s warning that an Android test keeps the process; the run ignores it.

    Extension steps: a tool named prefix.step (e.g. "moq.select_variant") runs through the program
    amoo-ext-<prefix>, found in AMOO_EXTENSION_PATH, then PATH. It is started before the first step
    and ended after the last, and may add launch environment and variables. A top-level
    "extensions": ["moq"] starts one the steps do not name. See docs/flow-extensions.md.
    A top-level "terminate_app_at_end": true ends every app the run launched after the last step,
    even on a failed run, before extensions end.

    --record-video records the whole run, natively, to <output-dir>/recording.mp4 (per device with
    --devices). Android's screenrecord stops at 180 seconds; iOS at 300.

    --device / --port override the file's device_id / port, so one checked-in flow runs against
    whatever `amoo env up` controlled; --runtime-id (or AMOO_RUNTIME_ID) proves the runtime is yours.

    --screenshots saves a failed step's screen as NN-<step>-failure.png (failures, the default), and
    with actions also every action's starting screen as NN-<step>-before.png, in --output-dir or the
    runtime's run_dir. Without the flag, the runtime's `env up --screenshots` mode applies, then the
    project's screenshots.capture.

    --devices runs the flow on every listed device in parallel and prints a PASS, FAIL or UNKNOWN
    line per device; it exits 1 if any device failed, else 4 if any was unknown. Each entry is a
    device id with an optional :port; an iOS entry without one uses the port derived from its UDID
    (the one `amoo companion start --port` should be given). Each device's variables include
    ${device}; screenshots go to <output-dir>/<device>/.
    """
}

/// Command-line overrides for a flow file's target.
struct FlowOverrides: Equatable {
    var deviceID: String?
    var port: Int?
    var runtimeID: String?
    var outputDirectory: String?
    var variables: [String: String] = [:]
    var continueOnError = false
    /// `--record-video`: record the whole run to `<output-dir>/recording.mp4`.
    var recordVideo = false
    /// `--devices`: run on each of these instead of the single `--device`.
    var devices: [FlowDeviceTarget] = []
    /// `--screenshots`: which steps save the screen, over the runtime's and the project's mode.
    var screenshots: ScreenshotCapture?
}

/// One entry of `--devices`: a device and the companion port serving it.
struct FlowDeviceTarget: Equatable {
    var deviceID: String
    var port: Int?

    /// Parses `id` or `id:port`. A device id never contains a colon, so the last one splits.
    init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let colon = trimmed.lastIndex(of: ":") {
            guard let port = Int(trimmed[trimmed.index(after: colon)...]), (1 ... 65535).contains(port) else {
                return nil
            }
            deviceID = String(trimmed[..<colon])
            self.port = port
        } else {
            deviceID = trimmed
            port = nil
        }
    }
}

/// Runs the flow at `path`. SIGINT or SIGTERM ends it in order (``FlowInterruption``), and the exit code is
/// then the signal's, 130 or 143, whatever the verdict.
func runFlowCommand(path: String, overrides: FlowOverrides = FlowOverrides()) async -> CLIResult {
    let interruption = FlowInterruption()
    interruption.arm()
    defer { interruption.disarm() }
    var result: CLIResult
    if overrides.devices.isEmpty {
        let outcome = await runFlowOnce(path: path, overrides: overrides, interruption: interruption)
        result = CLIResult(output: outcome.output, exitCode: outcome.exitCode)
    } else {
        result = await runFlowOnDevices(path: path, overrides: overrides, interruption: interruption)
    }
    if let signal = interruption.signal {
        result.exitCode = signal.exitCode
    }
    return result
}

/// The result of one flow run, with the step counts a multi-device summary needs.
struct FlowOutcome: Equatable {
    var output: String
    /// 0 pass, 1 fail, 4 unknown, 64 usage. The process exits with the signal's code instead when one
    /// ended the run.
    var exitCode: Int32
    var passed = 0
    var failed = 0
    var unknown = 0
    var notRun = 0
}

/// Runs the flow once per `--devices` entry, all at the same time, and summarizes each device.
private func runFlowOnDevices(
    path: String,
    overrides: FlowOverrides,
    interruption: FlowInterruption
) async -> CLIResult {
    let outcomes = await withTaskGroup(of: (FlowDeviceTarget, FlowOutcome).self) { group in
        for target in overrides.devices {
            group.addTask {
                await (
                    target,
                    runFlowOnce(path: path, overrides: overrides.targeting(target), interruption: interruption)
                )
            }
        }
        var collected: [(FlowDeviceTarget, FlowOutcome)] = []
        for await entry in group {
            collected.append(entry)
        }
        return collected
    }
    let ordered = overrides.devices.compactMap { target in outcomes.first { $0.0 == target } }
    return flowDevicesSummary(ordered)
}

// One run from file to report, in order; splitting it would only scatter that sequence.
// swiftlint:disable:next function_body_length
private func runFlowOnce(
    path: String,
    overrides: FlowOverrides,
    interruption: FlowInterruption
) async -> FlowOutcome {
    var openCompanion: GRPCCompanionClient?
    var attempt = FlowRunAttempt(path: path, overrides: overrides)
    do {
        let fileURL = URL(fileURLWithPath: path).standardizedFileURL
        let data = try Data(contentsOf: fileURL)
        attempt.note(data, at: fileURL)
        let refusal = try await interruption.limited(to: FlowInterruptionLimit.step) {
            await flowRunRefusal(data, at: fileURL, overrides: overrides)
        }
        if let refusal {
            return attempt.ended(refusal, reason: "flow_refused")
        }
        var flow = try FlowCall.expand(
            JSONDecoder().decode(TestFlow.self, from: data),
            at: fileURL,
            callerVariables: Set(overrides.variables.keys).subtracting(flowBuiltInVariables)
        )
        flow.deviceID = overrides.deviceID ?? flow.deviceID
        flow.port = overrides.port ?? flow.port
        let runtime = try adoptPresentedRuntime(&flow, overrides: overrides)
        attempt.flow = flow
        attempt.runID = runtime?.runID
        guard let platform = Platform(rawValue: flow.platform.lowercased()) else {
            let refusal = FlowOutcome(output: "Unknown flow platform '\(flow.platform)'.", exitCode: 64)
            return attempt.ended(refusal, reason: "flow_refused")
        }
        guard !flow.steps.isEmpty else {
            let refusal = FlowOutcome(output: "Flow has no steps: \(fileURL.path)", exitCode: 64)
            return attempt.ended(refusal, reason: "flow_refused")
        }

        let port: Int
        (flow, port) = try await interruption.limited(to: FlowInterruptionLimit.step) { [flow] in
            var settled = flow
            let port = try await flowCompanionPort(&settled, platform: platform, overrides: overrides)
            return (settled, port)
        }
        attempt.flow = flow
        attempt.flow?.port = port
        let access = try acquireRuntimeDeviceAccess(deviceID: flow.deviceID, runtimeID: overrides.runtimeID)
        defer { access?.release() }
        let companion = try GRPCCompanionClient.makeLive(
            connection: CompanionConnection(host: "127.0.0.1", port: port)
        )
        openCompanion = companion
        let driver = try await interruption.limited(to: FlowInterruptionLimit.step) { [flow] in
            await makeFlowDriver(platform: platform, deviceID: flow.deviceID, port: port, companion: companion)
        }

        var context = FlowRunContext(flow: flow, overrides: overrides)
        context.interruption = interruption
        context.extensions = flowExtensionSession(for: flow, at: fileURL, platform: platform, overrides: overrides)
        let screenshotPolicy = ScreenshotPolicy.resolve(from: fileURL.deletingLastPathComponent())
        context.screenshotPolicy = screenshotPolicy
        context.screenshotCapture = overrides.screenshots ?? runtime?.screenshotCapture ?? screenshotPolicy.capture
            ?? .failures
        context.staleCompanionNote = staleCompanionNote(platform: platform, port: port)
        context.runDirectory = runtime?.runID.map(runScreenshotDirectory)
        let executor = DriverToolExecutor(
            driver: driver,
            credentialResolver: CredentialResolver(store: KeychainCredentialStore()),
            screenshotPolicy: { screenshotPolicy },
            accessibilityPolicy: { AccessibilityCheckResolution.resolve(from: fileURL.deletingLastPathComponent()) },
            runTelemetry: .persistent(),
            // The flow saves its own step screens; the executor only joins the runtime's run.
            run: RunCapture(runID: runtime?.runID)
        )
        await prepareFlowExecutor(executor, flow: flow, overrides: overrides, context: context)
        let started = ContinuousClock.now
        let recordingStart = try? await interruption.limited(to: FlowInterruptionLimit.step) { [context] in
            await startFlowRecording(overrides: overrides, context: context, executor: executor)
        }
        var result = await runFlowSteps(flow, executor: executor, context: context)
        await finishFlowRecordings(
            start: recordingStart, executor: executor, interruption: interruption, into: &result
        )
        result.note(interruption.signal)

        try? await interruption.limited(to: FlowInterruptionLimit.finish) { await companion.shutdown() }
        openCompanion = nil
        let report = context.outputDirectory.map { directory in
            var report = FlowReport(flow: fileURL.path, platform: platform, flow: flow, port: port, result: result)
            report.runID = runtime?.runID
            return writeFlowReport(report, started: started, to: directory)
        }
        return FlowOutcome(
            output: (result.lines + [report].compactMap(\.self) + [result.verdictLine]).joined(separator: "\n"),
            exitCode: result.verdict.exitCode,
            passed: result.passed,
            failed: result.failed,
            unknown: result.unknown,
            notRun: result.notRun
        )
    } catch {
        if let openCompanion {
            try? await interruption.limited(to: FlowInterruptionLimit.finish) { await openCompanion.shutdown() }
        }
        return attempt.failed(error, interruptedBy: error is FlowInterrupted ? interruption.signal : nil)
    }
}

/// A session for the extensions `flow` uses, or `nil` when it uses none.
private func flowExtensionSession(
    for flow: TestFlow,
    at fileURL: URL,
    platform: Platform,
    overrides: FlowOverrides
) -> FlowExtensionSession? {
    guard !flow.extensionPrefixes.isEmpty else { return nil }
    return FlowExtensionSession(
        invoker: ProcessFlowExtensionInvoker(),
        run: FlowExtensionRun(
            id: UUID().uuidString,
            flowPath: fileURL.path,
            outputDirectory: overrides.outputDirectory,
            platform: platform.rawValue,
            deviceID: flow.deviceID
        )
    )
}
