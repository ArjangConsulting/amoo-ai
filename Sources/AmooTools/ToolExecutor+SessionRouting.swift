import AmooCore
import TestSession

extension DriverToolExecutor {
    /// The arguments a call is checked against its tool's schema with.
    ///
    /// An executor that holds sessions (`amoo studio serve`, `amoo chat`) is told which one a call
    /// runs in by `session_id`. No device tool declares it: it says where a call runs, not what it
    /// does. Without sessions it stays in, so the schema refuses it as an unknown argument.
    func schemaArguments(tool: String, _ arguments: [String: String]) -> [String: String] {
        guard sessionManager != nil, arguments["session_id"] != nil,
              !ToolRequest.declares("session_id", tool: tool) else { return arguments }
        var checked = arguments
        checked["session_id"] = nil
        return checked
    }

    /// Refuses a call whose arguments are wrong on their own, before anything reads or changes the device.
    func checkRequest(tool: String, _ arguments: [String: String]) throws {
        _ = try ToolRequest(
            name: tool, arguments: schemaArguments(tool: tool, arguments), platform: defaultPlatform
        )
    }

    /// A supplied session ID must resolve to an active session; omission alone uses the default.
    func resolveDriver(arguments: [String: String]) async throws -> any PlatformDriver {
        guard let sessionID = arguments["session_id"] else { return defaultDriver }
        guard let manager = sessionManager, let session = await manager.session(sessionID) else {
            throw ToolExecutionError(
                code: "session_not_found",
                message: "Session not found in this amoo process. Session IDs only exist inside the process that"
                    + " started them (`amoo studio serve`); `amoo device` and `amoo flow` run one call per process"
                    + " and take no session. Lease a device with `amoo env up --json` and pass"
                    + " `--runtime-id <id>` instead."
            )
        }
        guard await session.isActive else {
            let idle = await manager.wasEndedForInactivity(sessionID)
            throw ToolExecutionError(
                code: "session_closed",
                message: idle
                    ? "Session was ended after its idle limit to release the device (AMOO_SESSION_IDLE_MINUTES)."
                    + " Its recording is saved. Call start_session again; the companion stays warm."
                    : "Session is closed. Start a new session."
            )
        }
        return session.driver
    }
}
