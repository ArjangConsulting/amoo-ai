enum RunTelemetryTools {
    static let definitions: [ToolDefinition] = [
        ToolDefinition(
            name: "get_run_telemetry",
            description: "Aggregate calls, failed startup/recovery, unfinished requests, text payload,"
                + " image bytes and pixels across every call sharing a run_id. Model token usage is unavailable."
                + " Set run_id or AMOO_RUN_ID across processes.",
            properties: [:]
        )
    ]
}
