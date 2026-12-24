import AmooCore
import AmooLogging

/// The call that put an app in front, for the wording of its foreground check.
struct ForegroundOperation {
    let tool: String
    let done: String

    static let launch = Self(tool: "device_launch_app", done: "App launched")
    static let activation = Self(tool: "activate_application", done: "App activated")
}

extension DriverToolExecutor {
    /// Brings `app_id`, or the app launched last, back to the foreground in its running process, and
    /// waits until it is frontmost. An app that is not running is refused: starting it would be a cold
    /// launch, which is what a caller of this tool is testing against. For the same reason nothing is sent
    /// while its state is unknown; a state that could not be read is that read's error.
    func executeActivateApplication(driver: any PlatformDriver, arguments: [String: String]) async throws
        -> ToolResult {
        let given = arguments["app_id"].flatMap { $0.isEmpty ? nil : $0 }
        let launched = await credentialLaunch(sessionID: arguments["session_id"])?.appID
        guard let appID = given ?? launched else {
            throw ToolExecutionError(
                code: "invalid_argument",
                message: "activate_application needs app_id: no app was launched here to default to.",
                extra: ["argument": .string("app_id"), "dispatch_status": .string("not_dispatched")]
            )
        }
        let logger = AmooLogger.forType(Self.self)
        let state: AppState
        do {
            state = try await driver.appState(appID: appID)
        } catch {
            logger.error("App state not read", error: error, context: "action=activate_application app=\(appID)")
            throw error
        }
        if state == .notRunning || state == .notInstalled {
            throw ToolExecutionError(
                code: "app_not_running",
                message: "activate_application resumes a running app, and \(appID) is"
                    + (state == .notInstalled ? " not installed." : " not running. Start it with device_launch_app."),
                extra: ["app_id": .string(appID), "dispatch_status": .string("not_dispatched")]
            )
        }
        if state == .unknown {
            throw ToolExecutionError(
                code: "app_state_unknown",
                message: "activate_application resumes a running app, and the device did not say whether \(appID)"
                    + " runs, so nothing was sent. Start it with device_launch_app.",
                extra: ["app_id": .string(appID), "dispatch_status": .string("not_dispatched")]
            )
        }
        logger.info("Activating app", context: "action=activate_application app=\(appID)")
        do {
            try await driver.activateApp(appID: appID)
        } catch {
            logger.error("App not activated", error: error, context: "action=activate_application app=\(appID)")
            throw error
        }
        // As after a launch: without a bound target the iOS companion reports SpringBoard as frontmost.
        try? await driver.setTargetApp(bundleID: appID)
        let result = await verifyLaunch(
            appID: appID,
            driver: driver,
            timeoutMS: arguments["timeout_ms"].flatMap(Int.init) ?? 5000,
            reporting: .activation
        )
        logger.info("Activated app", context: "action=activate_application app=\(appID) failed=\(result.isError)")
        return result
    }
}
