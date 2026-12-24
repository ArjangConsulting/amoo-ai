import AmooCore

extension DriverToolExecutor {
    /// `original` with its outcome fields: `outcome_status` and `postcondition_verified` for assertions
    /// and actions, and `failure_class: "precondition"` for a failed assertion called with
    /// `precondition=true`. An unknown result is never labelled a precondition failure: nothing was
    /// asserted.
    func outcomeFields(_ original: ToolResult, tool: String, arguments: [String: String] = [:]) -> ToolResult {
        var fields = original.structuredContent?.objectValue ?? [:]
        if tool.hasPrefix("assert_") {
            if original.isError, original.verdict != .unknown, boolArgument(arguments["precondition"]) == true {
                fields["failure_class"] = .string(ToolFailureClass.precondition)
            }
            fields["postcondition_verified"] = .bool(!original.isError && fields["passed"] == .bool(true))
            let mismatched = fields["failure_kind"] == .failureKind(.assertionMismatch)
            fields["outcome_status"] = .string(
                !original.isError && fields["passed"] == .bool(true) ? "target_state_confirmed"
                    : mismatched ? "target_state_mismatch" : "inconclusive"
            )
        } else if !ToolCatalogMetadata.isReadOnly(tool), !Self.controlPlaneTools.contains(tool) {
            if fields["dispatch_status"] == nil {
                let rejected = ["invalid_argument", "element_not_found", "ambiguous_selector", "stale_screen"]
                    .contains(fields["code"]?.stringValue ?? "")
                fields["dispatch_status"] = .string(
                    original
                        .isError ? rejected ? "not_dispatched" : "unknown" : "completed"
                )
            }
            let fieldConfirmed = ["set_text", "fill_field"].contains(tool)
                && fields["verification_mode"] == .string("exact")
            let confirmed = !original.isError && (fieldConfirmed || fields["postcondition_verified"] == .bool(true))
            fields["outcome_status"] = .string(
                confirmed ? "target_state_confirmed"
                    : !original
                    .isError && fields["dispatch_status"] == .string("completed") ? "dispatched" : "inconclusive"
            )
            fields["postcondition_verified"] = .bool(confirmed)
        } else {
            return original
        }
        var result = original
        result.structuredContent = .object(fields)
        return result
    }

    func executionFailureDiagnostics(
        _ result: ToolResult,
        tool: String,
        started: ContinuousClock.Instant,
        dispatchStarted: Bool
    ) -> ToolResult {
        let duration = started.duration(to: .now).components
        let milliseconds = Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
        var fields = result.structuredContent?.objectValue ?? [:]
        let readOnly = ToolCatalogMetadata.isReadOnly(tool)
        // A failure raised before the gesture was sent says so itself.
        let dispatchStarted = dispatchStarted && fields["dispatch_status"] != .string("not_dispatched")
        fields["elapsed_ms"] = .int(milliseconds)
        fields["dispatch_status"] =
            .string(readOnly ? "not_applicable" : dispatchStarted ? "unknown" : "not_dispatched")
        fields["last_observed_state"] = .string("unavailable")
        fields["companion_health"] = .string("unconfirmed")
        fields["device_health"] = .string("unconfirmed")
        fields["last_successful_stage"] = .string(dispatchStarted ? "host_dispatch_started" : "request_received")
        let note = readOnly || !dispatchStarted ? "" : "\nAction dispatch/application is unknown. Inspect the current"
            + " state before retrying; a timeout does not prove the gesture was cancelled."
        return ToolResult(content: result.content + note, isError: true, structuredContent: .object(fields))
    }
}
