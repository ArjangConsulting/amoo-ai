#if os(macOS)
import AmooCore
import ApplicationServices

extension SystemMacBackgroundInput {
    /// AX errors that mean a press never reached the app, so clicking in the foreground instead
    /// presses once. Any other error, a timeout above all, may come after the app acted on it.
    static let undeliveredPressErrors: Set<AXError> = [
        .illegalArgument, .invalidUIElement, .attributeUnsupported, .actionUnsupported, .notImplemented,
        .apiDisabled
    ]

    /// What follows a press `AXUIElementPerformAction` failed with `status`: a foreground click when
    /// the press surely did not reach the app, else an error, since the app may have acted on it
    /// without answering, and clicking again could toggle or submit a second time.
    static func pressFailed(_ status: AXError, role: String, appID: String) throws -> MacBackgroundResult {
        if undeliveredPressErrors.contains(status) {
            return .needsForeground(reason: "pressing \(role) failed (AXError \(status.rawValue))")
        }
        let error = AmooError.commandFailed(
            command: "press \(role) in \(appID)",
            output: "The press got no clear answer (AXError \(status.rawValue)), so it may have gone through;"
                + " it was not repeated in the foreground. Check the screen before trying it again."
        )
        logger.error(
            "Background press may have landed",
            error: error,
            context: "feature=macos-background action=press app=\(appID) role=\(role) status=\(status.rawValue)"
        )
        throw error
    }
}
#endif
