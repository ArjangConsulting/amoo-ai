/// Companion lifecycle tools, exposed only when the server runs with session management
/// (`amoo studio serve`). They let an agent move the minutes-long first-start build off the
/// critical path instead of paying it inside the first `start_session`.
public enum CompanionTools {
    public static let names = definitions.map(\.name)

    public static let definitions: [ToolDefinition] = [
        ToolDefinition(
            name: "companion_warm",
            title: "Warm Companion",
            description: "Start building + installing the companion test bundle in the background and"
                + " return immediately. The build is the slow (minutes-long) part of the first"
                + " start_session; running this as step 0 moves that wait off the critical path."
                + " Poll companion_status until built, then call start_session to launch it."
                + " Requires a long-lived host (`amoo studio serve`).",
            properties: [
                "platform": .init(type: "string", description: "'ios', 'android' or 'macos'. Defaults to 'ios'."),
                "device_hint": .init(
                    type: "string",
                    description: "Optional UDID/serial or name; auto-selects when omitted."
                ),
                "app_id": .init(type: "string", description: "Optional bundle id to bind as the gesture target.")
            ],
            outputSchema: ToolOutputSchema(
                properties: ["status": .init(type: "string", description: "Human-readable acknowledgement")],
                required: ["status"]
            )
        ),
        ToolDefinition(
            name: "companion_status",
            title: "Companion Status",
            description: "Non-blocking one-line report of companion readiness: ready (API responding),"
                + " built (bundle ready, not launched), stale (built, but older than its sources; a start"
                + " uses it as it is), building / launching (a warm is in"
                + " progress), failed, or not_started. Built means call start_session;"
                + " polling alone will not launch it. If"
                + " the app-under-test was touched outside amoo (raw simctl/adb) this can still"
                + " read ready right before the channel actually fails.",
            properties: [
                "platform": .init(type: "string", description: "'ios', 'android' or 'macos'. Defaults to 'ios'."),
                "device_hint": .init(type: "string", description: "Optional UDID/serial or name."),
                "session_id": .init(
                    type: "string",
                    description: "Probe this session's own connection instead: reports whether the device"
                        + " answers, how fast (rpc_ms), and the foreground app."
                )
            ],
            outputSchema: ToolOutputSchema(
                properties: [
                    "status": .init(type: "string", description: "One-line readiness report"),
                    "session_id": .init(type: "string", description: "Probed session; only with session_id"),
                    "device_id": .init(type: "string", description: "Device the session runs on; only with session_id"),
                    "rpc_ok": .init(type: "boolean", description: "Whether the device answered; only with session_id"),
                    "rpc_ms": .init(type: "integer", description: "Round-trip time of the probe in milliseconds"),
                    "foreground_app": .init(type: "string", description: "Bundle id or package in front"),
                    "target_app": .init(type: "string", description: "Bundle id or package the session targets"),
                    "recording_health": .init(type: "string", description: "saved, pending or failed")
                ],
                required: ["status"]
            )
        ),
        ToolDefinition(
            name: "reset_companion",
            title: "Reset Companion",
            description: "Stop and forget a device's companion — including one a dead amoo process left"
                + " running, or one wedged so every call times out — and free its port, so the next"
                + " start_session launches a fresh one. End the session on that device first. A listener"
                + " that is not that simulator's companion is left alone and reported.",
            properties: [
                "platform": .init(type: "string", description: "'ios', 'android' or 'macos'. Defaults to 'ios'."),
                "device_hint": .init(type: "string", description: "UDID/serial of the device to reset.")
            ],
            outputSchema: ToolOutputSchema(
                properties: ["status": .init(type: "string", description: "What was stopped")],
                required: ["status"]
            )
        )
    ]
}
