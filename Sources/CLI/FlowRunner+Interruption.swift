import AmooLogging
import AmooTools

private let logger = AmooLogger.forType(FlowSignal.self)

/// Runs one step, or gives it up as ``FlowSignal/stepOutcome`` when a signal ends the run meanwhile.
func runInterruptibleFlowStep(
    _ step: TestFlow.Step,
    number: Int,
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> ToolResult {
    do {
        return try await context.interruption.limited(to: FlowInterruptionLimit.step) {
            await failingUnmetExpectation(runFlowStep(step, number: number, executor: executor, context: context))
        }
    } catch {
        return context.interruption.signal?.stepOutcome ?? .error("\(error)")
    }
}

/// `result` ended by a signal before `repetition` of the step at `index`, which counts as not run with
/// every one after it. An earlier failure still decides the verdict.
func flowInterrupted(
    _ result: FlowRunResult,
    before index: Int,
    repetition: Int,
    _ flow: TestFlow
) -> FlowRunResult {
    logger.info("Flow interrupted between steps", context: "next_step=\(index + 1)")
    var interrupted = result
    interrupted.interrupted = true
    interrupted.stopped = true
    interrupted.notRun = flow.stepRuns(from: index, repetition: repetition)
    if interrupted.failed == 0 {
        interrupted.verdictReason = ToolFailureKind.interrupted.rawValue
    }
    return interrupted
}

extension FlowSignal {
    /// The run's `message` and a line of its output.
    var message: String {
        "Interrupted by \(name)."
    }

    /// The step in flight when the signal came: nobody read how it ended, so it neither passed nor failed.
    var stepOutcome: ToolResult {
        .unknown(
            "\(name) ended the run during this step; it may have acted.",
            structuredContent: ["failure_kind": .failureKind(.interrupted)]
        )
    }
}

extension FlowRunResult {
    /// Says that `signal` ended the run, if one did.
    mutating func note(_ signal: FlowSignal?) {
        guard let signal else { return }
        message = message ?? signal.message
        lines.append("■ \(signal.message)")
    }
}
