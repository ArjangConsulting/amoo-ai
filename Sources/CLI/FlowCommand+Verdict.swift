import AmooTools

/// The last line of a run that ended before any step: `Verdict: FAIL (<reason>): no step ran`.
func flowNoStepVerdictLine(reason: String, verdict: ToolVerdict = .fail) -> String {
    "Verdict: \(verdict.rawValue.uppercased()) (\(reason)): no step ran"
}

/// Each device's output, then one `PASS`, `FAIL` or `UNKNOWN` line per device. The run exits 1 when any
/// device failed (a failure outranks an unknown), else 4 when any could not tell, else 0.
func flowDevicesSummary(_ ordered: [(FlowDeviceTarget, FlowOutcome)]) -> CLIResult {
    var lines: [String] = []
    for (target, outcome) in ordered {
        lines.append("== \(target.deviceID) ==")
        lines.append(outcome.output)
    }
    lines.append("")
    lines.append("Summary:")
    for (target, outcome) in ordered {
        let verdict = ToolVerdict(exitCode: outcome.exitCode).rawValue.uppercased()
        lines.append(
            "  \(verdict)  \(target.deviceID)  (\(outcome.passed) passed, \(outcome.failed) failed,"
                + " \(outcome.unknown) unknown)"
        )
    }
    let verdicts = ordered.map { ToolVerdict(exitCode: $0.1.exitCode) }
    let overall: ToolVerdict = verdicts.contains(.fail) ? .fail : verdicts.contains(.unknown) ? .unknown : .pass
    return CLIResult(output: lines.joined(separator: "\n"), exitCode: overall.exitCode)
}
