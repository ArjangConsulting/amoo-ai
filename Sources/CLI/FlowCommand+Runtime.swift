import AmooCore
import AmooLogging
import AmooTools
import AndroidDriver
import CompanionProtocol
import Foundation
import IOSDriver
import ProcessRunner
import SessionCompiler
import StudioProtocol
import TestSession

private let logger = AmooLogger.forType(FlowOverrides.self)

/// Points a flow at the runtime it was given (`--runtime-id` / `AMOO_RUNTIME_ID`).
///
/// `amoo flow --runtime-id` used to take the runtime's device lease and stop there: with no
/// `--device` the iOS driver fell back to simctl's `booted`, which with several simulators booted
/// is whichever one simctl picks. Installs, uninstalls and launches then landed on another
/// session's simulator while gestures went to the runtime's companion, which itself was looked
/// for on the default port rather than the runtime's. A presented runtime now supplies the device,
/// and the port when it is that runtime's device. An explicit `--device` / `--port` still wins, and
/// the runtime replaces a device or port baked into the flow file.
@discardableResult
func adoptPresentedRuntime(
    _ flow: inout TestFlow,
    overrides: FlowOverrides,
    store: DeviceRuntimeStore = DeviceRuntimeStore(),
    environment: [String: String] = ProcessInfo.processInfo.environment
) throws -> DeviceRuntime? {
    guard let presented = try presentedRuntime(flag: overrides.runtimeID, environment: environment, store: store) else {
        return nil
    }
    guard let held = store.runtime(id: presented) else {
        throw DeviceAccessError.unknownRuntime(presented)
    }
    if let platform = Platform(rawValue: flow.platform.lowercased()), platform != held.amooPlatform {
        throw DeviceAccessError.wrongPlatform(held, requested: platform)
    }
    if overrides.deviceID == nil {
        flow.deviceID = held.deviceID
    }
    if overrides.port == nil, flow.deviceID == held.deviceID, let port = held.port {
        flow.port = port
    }
    logger.info(
        "Flow adopted runtime",
        context: "runtime=\(held.id) device=\(flow.deviceID ?? "none") port=\(flow.port.map(String.init) ?? "default")"
    )
    return held
}

/// The app launched last on the runtime a flow would adopt, `nil` when `deviceID` names another device.
/// A runtime that is gone has none; the run refuses that one itself.
func runtimeLaunchedAppID(
    flag: String?,
    deviceID: String?,
    store: DeviceRuntimeStore = DeviceRuntimeStore(),
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> String? {
    presentedRuntimeToleratingStale(flag: flag, environment: environment, store: store)
        .flatMap { store.runtime(id: $0) }?.launchedAppID(onDevice: deviceID)
}

extension DeviceRuntime {
    /// The app this runtime launched last, `nil` for a flow that runs on another device.
    func launchedAppID(onDevice device: String?) -> String? {
        device == nil || device == deviceID ? launchedAppID : nil
    }
}

/// The companion port a flow connects to, settling an iOS flow's device on the companion's
/// simulator when nothing named one.
func flowCompanionPort(
    _ flow: inout TestFlow,
    platform: Platform,
    overrides: FlowOverrides,
    resolveCompanionDevice: @Sendable (Int) async -> String? = { port in
        await companionSimulatorUDID(port: port, processRunner: SystemProcessRunner())
    }
) async throws -> Int {
    let port: Int = if platform == .android {
        try await resolveAndroidCompanionPort(deviceID: flow.deviceID, explicitPort: flow.port)
    } else if let explicit = flow.port {
        explicit
    } else if platform == .macos {
        CompanionConfig.defaultMacPort
    } else if !overrides.devices.isEmpty || overrides.variables["device"] != nil, let udid = flow.deviceID {
        IOSCompanionPort.derived(forUDID: udid)
    } else {
        CompanionConfig.defaultPort
    }
    if platform == .ios {
        let requested = flow.deviceID ?? "booted"
        let owner = await resolveCompanionDevice(port)
        if case let .otherDevice(other) = CompanionOwnership(requested: requested, owner: owner) {
            throw CompanionError.launchFailed(companionMismatchMessage(port: port, requested: requested, owner: other))
        }
        if requested == "booted", let owner {
            flow.deviceID = owner
        }
    }
    return port
}

/// The layout of the flow `report.json` this build writes.
let flowReportFormatVersion = 1

/// What `amoo flow --output-dir` writes to `report.json`: every step with its status, timing and
/// structured result, so a failed run can be read without probing the device again.
struct FlowReport: Encodable {
    /// The report's layout version, raised when a key is renamed or removed, so a reader can tell which
    /// layout it holds. Adding `verdict`, `verdict_reason`, `unknown`, `not_run` and the step status
    /// `unknown` kept version 1: a reader that took `failed == 0` for a pass must read `verdict` now.
    var formatVersion = flowReportFormatVersion
    /// The adopted runtime's run, whose ledger holds the flow's calls.
    var runID: String?
    /// `nil`, so left out, when a command-line error left the flow file unclear.
    var flow: String?
    /// `nil` when the flow could not be read.
    var platform: String?
    var deviceID: String?
    /// `nil` when the run ended before it settled a port.
    var port: Int?
    var amooCommit = AmooBuildInfo.current.sourceCommit
    /// The run's verdict: `fail` when any step failed, else `unknown` when a step could not tell, else
    /// `pass`. Read this, not `failed == 0`, which also holds for an unknown run.
    var verdict: ToolVerdict
    /// What decided a run that did not pass: the deciding step's `failure_kind` or `code`, or for a run
    /// no step of which ran, `flow_refused`, `flow_error` or `extension_not_started`. `interrupted` when a
    /// signal ended a run without a failed step before every step ran.
    var verdictReason: String?
    /// Why a run no step of which ran was refused or failed, as it was printed, or which signal ended the
    /// run (`Interrupted by SIGTERM.`); `nil`, so left out, for any other run.
    var message: String?
    var passed: Int
    var failed: Int
    var optionalFailed: Int
    var unknown: Int
    var notRun: Int
    var stopped: Bool
    var elapsedMilliseconds: Int
    var steps: [FlowStepRecord]
    var recordings: [String]
    /// `nil` when every extension started and none said anything at `flow_end`, so the key is left out.
    var teardown: [FlowTeardownNote]?

    init(
        flow: String?,
        platform: String?,
        deviceID: String?,
        port: Int?,
        result: FlowRunResult,
        elapsedMilliseconds: Int
    ) {
        self.flow = flow
        self.platform = platform
        self.deviceID = deviceID
        self.port = port
        verdict = result.verdict
        verdictReason = result.verdict == .pass ? nil : result.verdictReason
        message = result.message
        passed = result.passed
        failed = result.failed
        optionalFailed = result.optionalFailed
        unknown = result.unknown
        notRun = result.notRun
        stopped = result.stopped
        self.elapsedMilliseconds = elapsedMilliseconds
        steps = result.steps
        recordings = result.recordings
        teardown = result.teardown.isEmpty ? nil : result.teardown
    }

    init(flow path: String, platform: Platform, flow: TestFlow, port: Int, result: FlowRunResult) {
        self.init(
            flow: path,
            platform: platform.rawValue,
            deviceID: flow.deviceID,
            port: port,
            result: result,
            elapsedMilliseconds: 0
        )
    }

    enum CodingKeys: String, CodingKey {
        case flow, platform, port, verdict, passed, failed, unknown, stopped, steps, recordings, teardown, message
        case verdictReason = "verdict_reason"
        case notRun = "not_run"
        case formatVersion = "format_version"
        case runID = "run_id"
        case deviceID = "device_id"
        case amooCommit = "amoo_commit"
        case optionalFailed = "optional_failed"
        case elapsedMilliseconds = "elapsed_ms"
    }
}

/// Writes `report`, timed from `started`, to `<directory>/report.json`.
func writeFlowReport(_ report: FlowReport, started: ContinuousClock.Instant, to directory: URL) -> String {
    var report = report
    report.elapsedMilliseconds = milliseconds(since: started)
    return writeFlowReport(report, to: directory)
}

/// Writes `report` to `<directory>/report.json` and returns the line saying where, or why not.
func writeFlowReport(_ report: FlowReport, to directory: URL) -> String {
    let url = directory.appending(path: "report.json")
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: url, options: .atomic)
        return "Report: \(url.path)"
    } catch {
        logger.error("Could not write flow report", error: error, context: "path=\(url.path)")
        return "Report not written: \(error)"
    }
}

extension FlowRunContext {
    /// The context for one run of `flow`: its `vars`, the device as `${device}`, `--output-dir` as
    /// `${output_dir}` (and as `${evidence_dir}` unless the flow's `vars` set that), then `--var`.
    init(flow: TestFlow, overrides: FlowOverrides) {
        let variables = flow.resolvedVariables(
            overrides.variables, device: flow.deviceID, outputDirectory: overrides.outputDirectory
        )
        self.init(
            variables: variables,
            outputDirectory: overrides.outputDirectory.map { URL(fileURLWithPath: $0) },
            continueOnError: overrides.continueOnError
        )
        for value in flowSecretValues(flow, overrides: overrides.variables, environment: environment) {
            secrets.register(value)
        }
    }
}

/// Sets what the executor needs from the flow before step 1: its system-dialog default, and the values
/// it must mask in what it returns and records.
func prepareFlowExecutor(
    _ executor: DriverToolExecutor,
    flow: TestFlow,
    overrides: FlowOverrides,
    context: FlowRunContext
) async {
    await executor.setDismissSystemDialogsByDefault(flow.dismissSystemDialogs)
    for secret in flowSecretValues(flow, overrides: overrides.variables, environment: context.environment) {
        await executor.registerSecret(secret)
    }
}

/// The values a run fills in that its output must never show: every `--var` value, every environment
/// value a step reads through `${name}`, and every flow var whose name reads as a secret.
func flowSecretValues(_ flow: TestFlow, overrides: [String: String], environment: [String: String]) -> [String] {
    var values = Array(overrides.values)
    values += flow.vars.filter { ArtifactRedactor.isSensitiveKey($0.key) }.map(\.value)
    let written = flow.steps.flatMap { Array($0.arguments.values) + Array(($0.callWith ?? [:]).values) }
        + Array(flow.vars.values)
    for name in Set(written.flatMap(FlowVariableText.references))
        where flow.vars[name] == nil && overrides[name] == nil {
        values += environment[name].map { [$0] } ?? []
    }
    return values.filter { !$0.isEmpty }
}

/// A session for the extensions `flow` uses, or `nil` when it uses none.
func flowExtensionSession(
    for flow: TestFlow,
    at fileURL: URL,
    platform: Platform,
    overrides: FlowOverrides,
    secrets: ArtifactRedactor
) -> FlowExtensionSession? {
    guard !flow.extensionPrefixes.isEmpty else { return nil }
    return FlowExtensionSession(
        invoker: ProcessFlowExtensionInvoker(secrets: secrets),
        run: FlowExtensionRun(
            id: UUID().uuidString,
            flowPath: fileURL.path,
            outputDirectory: overrides.outputDirectory,
            platform: platform.rawValue,
            deviceID: flow.deviceID
        )
    )
}

// MARK: - --record-video

/// Starts `--record-video`'s recording; `nil` when not asked for, else the start's result.
func startFlowRecording(
    overrides: FlowOverrides,
    context: FlowRunContext,
    executor: DriverToolExecutor
) async -> ToolResult? {
    guard overrides.recordVideo, let directory = context.outputDirectory else { return nil }
    let output = directory.appending(path: "recording.mp4")
    // amoo's own artifact name in the run's output directory, replaced on a rerun like its screenshots.
    try? FileManager.default.removeItem(at: output)
    return await executor.execute(toolName: "start_recording", arguments: ["output": output.path])
}

/// Runs the flow's steps, ends its apps and extensions, and saves its recordings.
///
/// Once a signal ended the run, the recordings are saved while the apps and extensions still end: a video
/// takes seconds to finalize, which a `flow_end` that hangs would otherwise use up.
func runRecordedFlowSteps(
    _ flow: TestFlow,
    executor: DriverToolExecutor,
    overrides: FlowOverrides,
    context: FlowRunContext
) async -> FlowRunResult {
    let interruption = context.interruption
    let early = Task { () -> [Result<SavedVideo, any Error>] in
        guard await interruption.signalled() else { return [] }
        return try await stopFlowRecordings(executor: executor, interruption: interruption)
    }
    let start = try? await interruption.limited(to: FlowInterruptionLimit.step) {
        await startFlowRecording(overrides: overrides, context: context, executor: executor)
    }
    var result = await runFlowSteps(flow, executor: executor, context: context)
    if !interruption.isInterrupted {
        early.cancel()
    }
    await finishFlowRecordings(
        start: start, early: early.result, executor: executor, interruption: interruption, into: &result
    )
    return result
}

private func stopFlowRecordings(
    executor: DriverToolExecutor,
    interruption: FlowInterruption
) async throws -> [Result<SavedVideo, any Error>] {
    try await interruption.limited(to: FlowInterruptionLimit.finish) {
        await executor.stopActiveRecordings()
    }
}

/// Saves every recording still running and reports it with the ones saved `early`; a recording that failed
/// fails the run.
private func finishFlowRecordings(
    start: ToolResult?,
    early: Result<[Result<SavedVideo, any Error>], any Error>,
    executor: DriverToolExecutor,
    interruption: FlowInterruption,
    into result: inout FlowRunResult
) async {
    if let start, start.isError {
        result.failed += 1
        result.lines.append("✗ --record-video: \(start.content)")
    }
    var outcomes: [Result<SavedVideo, any Error>] = []
    do {
        outcomes = try early.get()
        // Again after an early stop: a step in flight at the signal may have started one since.
        outcomes += try await stopFlowRecordings(executor: executor, interruption: interruption)
    } catch {
        logger.error("Did not stop the recordings", error: error, context: "action=finish")
        result.lines.append("– \(outcomes.isEmpty ? "Recordings" : "Later recordings") were not saved: \(error)")
    }
    for outcome in outcomes {
        switch outcome {
        case let .success(saved):
            result.recordings.append(saved.path)
            let length = saved.recordedSeconds.map { String(format: " (%.1fs)", $0) } ?? ""
            result.lines.append("● Video saved to \(saved.path)\(length)")
        case let .failure(error):
            // An interrupted run was judged, and told its extensions so, before its recordings were cut short.
            if !interruption.isInterrupted {
                result.failed += 1
            }
            result.lines.append("✗ Recording was not saved: \(error)")
        }
    }
}

/// The driver a flow runs on, over `companion` (listening on `port`).
func makeFlowDriver(
    platform: Platform,
    deviceID: String?,
    port: Int,
    companion: GRPCCompanionClient
) async -> any PlatformDriver {
    switch platform {
    case .ios:
        await makeIOSDriver(companion: companion, deviceID: deviceID ?? "booted")
    case .android:
        AndroidDriver(
            companion: companion,
            inspectionMode: .productionDefault(),
            serial: normalizedAndroidDeviceID(deviceID)
        )
    case .macos:
        IOSDriver.mac(companion: companion, input: registeredMacInput(port: port))
    }
}

private func normalizedAndroidDeviceID(_ deviceID: String?) -> String? {
    guard let deviceID, !deviceID.isEmpty, deviceID != "booted" else { return nil }
    return deviceID
}
