import AmooCore
import AmooLogging
import AmooTools

private let logger = AmooLogger.forType(FlowStepDisposition.self)

extension FlowRunResult {
    /// A failure outranks an unknown step: a definite failure is definite, and the unknown step is
    /// still in the report.
    var verdict: ToolVerdict {
        failed > 0 ? .fail : unknown > 0 ? .unknown : .pass
    }

    var succeeded: Bool {
        verdict == .pass
    }

    /// The last line of every run, such as
    /// `Verdict: UNKNOWN (posture_unknown): 2 passed, 0 failed, 1 unknown, 5 not run`.
    var verdictLine: String {
        var line = "Verdict: \(verdict.rawValue.uppercased())"
        if verdict != .pass, let verdictReason {
            line += " (\(verdictReason))"
        }
        line += ": \(passed) passed, \(failed) failed, \(unknown) unknown, \(notRun) not run"
        if optionalFailed > 0 {
            line += ", \(optionalFailed) optional failed"
        }
        return line
    }

    /// Counts one step's outcome and prints its line. Returns whether it failed the run or could not
    /// tell, so the caller decides whether to stop. The step that decides the verdict names its reason:
    /// the first failure, or with none the unknown step.
    mutating func tally(
        _ disposition: FlowStepDisposition,
        outcome: ToolResult,
        line: String,
        screenshot: FailureScreenshot?,
        reported: Bool
    ) -> Bool {
        switch disposition {
        case .passed:
            passed += 1
            lines.append("✓ \(line): \(outcome.content)")
            return false
        case .optionalFailed:
            optionalFailed += 1
            lines.append("– \(line) (optional): \(optionalFailureLine(outcome.content, reported: reported))")
            return false
        case .unknown:
            unknown += 1
            lines.append("? \(line): \(outcome.content)" + recoveryLines(outcome))
            if failed == 0 {
                verdictReason = outcome.verdictReason
            }
        case let .failed(precondition):
            failed += 1
            lines.append(
                "✗ \(line)\(precondition ? " (precondition)" : ""): \(outcome.content)"
                    + (screenshot.map { "\n  " + $0.line } ?? "")
            )
            if failed == 1 {
                verdictReason = outcome.verdictReason
            }
        }
        return true
    }
}

/// How one step's outcome counts in the run.
enum FlowStepDisposition: Equatable {
    case passed
    case optionalFailed
    /// The tool could not tell. Stops the run whatever `on_error`, `--continue-on-error` or
    /// `optional` say: no later step may report a pass or a failure on top of it.
    case unknown
    /// `precondition` when the failed check was marked `precondition=true`.
    case failed(precondition: Bool)

    init(outcome: ToolResult, optional: Bool) {
        switch outcome.verdict {
        case .pass: self = .passed
        case .unknown: self = .unknown
        case .fail where optional: self = .optionalFailed
        case .fail: self = .failed(precondition: outcome.failureClass == ToolFailureClass.precondition)
        }
    }

    /// The step's `status` in `report.json`.
    var status: String {
        switch self {
        case .passed: "passed"
        case .optionalFailed: "optional_failed"
        case .unknown: "unknown"
        case .failed: "failed"
        }
    }

    /// A failed precondition or an unknown step stops the run whatever `on_error` or
    /// `--continue-on-error` say: every later step would report on the wrong screen or an unknown state.
    var stopsWhateverOnError: Bool {
        self == .unknown || self == .failed(precondition: true)
    }

    /// Whether the step failed the run, so its screen is saved.
    var isFailure: Bool {
        if case .failed = self {
            return true
        }
        return false
    }
}

/// `result` stopped by a step with `disposition` after `index`'s `repetition`, with every later
/// repetition and step counted as not run.
func flowStopped(
    _ result: FlowRunResult,
    by disposition: FlowStepDisposition,
    after index: Int,
    repetition: Int,
    _ flow: TestFlow
) -> FlowRunResult {
    logger.info(
        "Flow stopped",
        context: "step=\(index + 1) tool=\(flow.steps[index].tool) status=\(disposition.status)"
            + " regardless_of_on_error=\(disposition.stopsWhateverOnError)"
    )
    var stopped = result
    stopped.stopped = true
    let remainingRepetitions = max(1, flow.steps[index].repeatCount ?? 1) - repetition - 1
    stopped.notRun = remainingRepetitions + flow.steps.dropFirst(index + 1).reduce(0) {
        $0 + max(1, $1.repeatCount ?? 1)
    }
    return stopped
}

/// The result's `recovery` suggestions, one indented line each, or nothing when it has none.
private func recoveryLines(_ outcome: ToolResult) -> String {
    let recovery = outcome.structuredContent?.objectValue?["recovery"]?.arrayValue ?? []
    return recovery.compactMap(\.stringValue).map { "\n  " + $0 }.joined()
}
