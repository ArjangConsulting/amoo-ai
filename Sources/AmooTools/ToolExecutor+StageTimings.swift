import AmooCore

/// When each part of one tool call began and ended, for `stage_ms`.
struct StageMarks {
    let start: ContinuousClock.Instant
    /// When the tool's own work began; `nil` when the call failed before it.
    var dispatch: ContinuousClock.Instant?
    /// When the tool's own work returned, or threw a failure after which a system dialog was looked
    /// for; `nil` when it threw otherwise.
    var dispatched: ContinuousClock.Instant?
    /// When the call's result was settled, before the failure diagnostics.
    var finished: ContinuousClock.Instant?

    init(start: ContinuousClock.Instant) {
        self.start = start
    }
}

extension DriverToolExecutor {
    /// Tools whose result reports `stage_ms`, where a step's time went. `timeout_ms` bounds only the
    /// selector look, so a call can run past it in its checks, a system dialog retry or the reads that
    /// explain a failure; the stages show which.
    static let stageTimedTools: Set = [
        "tap_element", "set_text", "fill_field", "swipe_in_direction", "swipe", "dismiss_keyboard", "assert_selected"
    ]

    static func milliseconds(_ duration: Swift.Duration) -> Int {
        let components = duration.components
        return Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }

    /// Merges `stages` into the result's `stage_ms` object, keeping stages already there.
    static func addingStages(_ result: ToolResult, _ stages: [String: Swift.Duration]) -> ToolResult {
        var fields = result.structuredContent?.objectValue ?? [:]
        var timings = fields["stage_ms"]?.objectValue ?? [:]
        for (name, duration) in stages {
            timings[name] = .int(milliseconds(duration))
        }
        fields["stage_ms"] = .object(timings)
        var timed = result
        timed.structuredContent = .object(fields)
        return timed
    }

    /// The reads that explain a failed call (connectivity, a selector miss, a dialog in front), then
    /// `stage_ms` for a stage-timed tool.
    func diagnosingFailure(
        _ original: ToolResult,
        tool: String,
        arguments: [String: String],
        marks: StageMarks
    ) async -> ToolResult {
        var marks = marks
        marks.finished = .now
        var result = original
        if FailureFollowUp.skipped {
            if result.isError {
                var fields = result.structuredContent?.objectValue ?? [:]
                fields["failure_follow_up"] = .string("skipped")
                result.structuredContent = .object(fields)
            }
        } else {
            result = await diagnoseConnectivityFailure(result, arguments: arguments)
            result = await diagnoseSelectorMiss(result, tool: tool, arguments: arguments)
            result = await diagnoseBlockingDialog(result, tool: tool, arguments: arguments)
        }
        // A compact success leaves out what a caller only needs when a step was slow or failed.
        guard result.isError || arguments["response_mode"] != "compact" else {
            guard var fields = result.structuredContent?.objectValue, fields["stage_ms"] != nil else { return result }
            fields["stage_ms"] = nil
            var compact = result
            compact.structuredContent = .object(fields)
            return compact
        }
        return Self.addingStageTimings(result, tool: tool, marks: marks, diagnosed: .now)
    }

    /// `stage_ms` for a stage-timed tool: `prepare` (argument checks before the tool's work), `run`
    /// (the tool's own work, which `tap_element` splits into `resolve`, `gesture` and `checks`),
    /// `system_dialog` (after a failure, returned or thrown, looking for a system dialog to answer and,
    /// when one was answered, running again; `dismissed_dialog` says whether it was), `diagnostics` (reads that
    /// explain a failure) and `total`.
    static func addingStageTimings(
        _ result: ToolResult,
        tool: String,
        marks: StageMarks,
        diagnosed: ContinuousClock.Instant
    ) -> ToolResult {
        guard stageTimedTools.contains(tool) else { return result }
        let finished = marks.finished ?? diagnosed
        var stages: [String: Swift.Duration] = [
            "prepare": marks.start.duration(to: marks.dispatch ?? finished),
            "diagnostics": finished.duration(to: diagnosed),
            "total": marks.start.duration(to: diagnosed)
        ]
        if let dispatch = marks.dispatch {
            stages["run"] = dispatch.duration(to: marks.dispatched ?? finished)
        }
        if let dispatched = marks.dispatched, dispatched.duration(to: finished) >= .milliseconds(1) {
            stages["system_dialog"] = dispatched.duration(to: finished)
        }
        return addingStages(result, stages)
    }
}
