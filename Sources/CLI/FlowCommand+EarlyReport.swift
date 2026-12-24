import AmooLogging
import AmooTools
import Foundation

private let logger = AmooLogger.forType(FlowRunAttempt.self)

/// What is known of a run so far, so one that ends before step 1 still writes `report.json`.
///
/// Without a report, a consumer could not tell a flow amoo refused from a run that was killed. After
/// this, a missing report means only that the process never got to write one.
struct FlowRunAttempt {
    /// The flow file; `nil` when the command line did not name exactly one.
    var path: String?
    var overrides: FlowOverrides
    /// The flow as far as it could be read, on the device and port settled so far.
    var flow: TestFlow?
    /// The adopted runtime's run.
    var runID: String?
    private let started = ContinuousClock.now

    /// Starts a run by removing the report an earlier one left in the same directory: if this process
    /// is killed, that report would pass for its own.
    init(path: String?, overrides: FlowOverrides) {
        self.path = path.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        self.overrides = overrides
        guard let earlier = outputDirectory?.appending(path: "report.json"),
              FileManager.default.fileExists(atPath: earlier.path)
        else { return }
        do {
            try FileManager.default.removeItem(at: earlier)
        } catch {
            logger.error("Could not remove an earlier flow report", error: error, context: "action=start")
        }
    }

    private var outputDirectory: URL? {
        overrides.outputDirectory.map { URL(fileURLWithPath: $0) }
    }

    /// Notes what `data` says of the run, for a report. Whatever is wrong with it is the run's to say.
    mutating func note(_ data: Data, at fileURL: URL) {
        guard var read = try? JSONDecoder().decode(TestFlow.self, from: data) else { return }
        let caller = Set(overrides.variables.keys).subtracting(flowBuiltInVariables)
        read = (try? FlowCall.expand(read, at: fileURL, callerVariables: caller)) ?? read
        read.deviceID = overrides.deviceID ?? read.deviceID
        read.port = overrides.port ?? read.port
        flow = read
    }

    /// `outcome`, which ended the run before step 1 for `reason`, with its report written and the
    /// verdict as its last line. `message` is the report's, the whole output when `nil`.
    func ended(_ outcome: FlowOutcome, reason: String, message: String? = nil) -> FlowOutcome {
        let report = writeReport(
            reason: reason, message: message ?? outcome.output, verdict: ToolVerdict(exitCode: outcome.exitCode)
        )
        let verdict = flowNoStepVerdictLine(reason: reason, verdict: ToolVerdict(exitCode: outcome.exitCode))
        var ended = outcome
        ended.output = [outcome.output, report, verdict].compactMap(\.self).joined(separator: "\n")
        return ended
    }

    /// The outcome of a run `error` ended before step 1, or `signal` when that is why.
    func failed(_ error: any Error, interruptedBy signal: FlowSignal? = nil) -> FlowOutcome {
        if let signal {
            logger.info("Flow interrupted before step 1", context: "action=run signal=\(signal.name)")
            return ended(
                FlowOutcome(output: signal.message, exitCode: ToolVerdict.unknown.exitCode),
                reason: ToolFailureKind.interrupted.rawValue
            )
        }
        logger.error("Flow failed before step 1", error: error, context: "action=run")
        return ended(
            FlowOutcome(output: "Flow failed: \(error)", exitCode: 1, failed: 1),
            reason: "flow_error",
            message: "\(error)"
        )
    }

    /// Writes the report of a run no step of which ran, and returns the line saying where; `nil`
    /// without `--output-dir`. `message` is what the terminal shows of the cause, and nothing more.
    func writeReport(reason: String, message: String, verdict: ToolVerdict = .fail) -> String? {
        logger.info("Flow ended before step 1", context: "reason=\(reason) reported=\(outputDirectory != nil)")
        guard let outputDirectory else { return nil }
        var result = FlowRunResult()
        result.failed = verdict == .fail ? 1 : 0
        result.interrupted = verdict == .unknown
        result.stopped = true
        result.verdictReason = reason
        result.message = message
        result.notRun = flow?.stepRuns ?? 0
        var report = FlowReport(
            flow: path,
            platform: flow?.platform,
            deviceID: flow?.deviceID ?? overrides.deviceID,
            port: flow?.port ?? overrides.port,
            result: result,
            elapsedMilliseconds: 0
        )
        report.runID = runID
        return writeFlowReport(report, started: started, to: outputDirectory)
    }
}

extension TestFlow {
    /// How many times the flow runs a step, each repetition counted.
    var stepRuns: Int {
        stepRuns(from: 0, repetition: 0)
    }

    /// The step runs left at `repetition` of the step at `index`, that one included.
    func stepRuns(from index: Int, repetition: Int) -> Int {
        steps.dropFirst(index).reduce(-repetition) { $0 + max(1, $1.repeatCount ?? 1) }
    }
}

/// The usage error `message` for `amoo flow`, reported like every other run that ends before step 1:
/// in `--output-dir`, or in each device's folder under it with `--devices`.
func flowUsageError(_ message: String, path: String?, overrides: FlowOverrides) -> CLIResult {
    let runs = overrides.devices.isEmpty ? [overrides] : overrides.devices.map(overrides.targeting)
    let reports = runs.compactMap {
        FlowRunAttempt(path: path, overrides: $0).writeReport(reason: "flow_refused", message: message)
    }
    return CLIResult(output: ([message] + reports + ["", renderFlowHelp()]).joined(separator: "\n"), exitCode: 64)
}
