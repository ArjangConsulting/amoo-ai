import Foundation
import StudioProtocol
import TestSession

extension SessionPlanCompiler {
    /// An `activate_application` of an app other than the session's, left out of the plan with the reason,
    /// or `nil` when it activates the session's app. The plan's operation always means the app under test.
    ///
    /// Without `app_id` the live tool activates the app launched last, so the launches before it decide.
    /// When the recording does not say which app is under test, a step that names one cannot be told to
    /// mean it, so it is left out too rather than activating whatever app the generated test launches.
    static func activationOfAnotherApp(
        at offset: Int,
        in actions: [SessionAction],
        appID: String
    ) -> ProcessedAction? {
        let action = actions[offset]
        let given = action.arguments["app_id"].flatMap { $0.isEmpty ? nil : $0 }
        let launchedLast = actions[..<offset].last { $0.toolName == "device_launch_app" && !$0.isError }?
            .arguments["app_id"]
        guard action.toolName == StudioTool.activateApplication.rawValue, !action.isError,
              let activated = appID.isEmpty ? given : given ?? launchedLast, activated != appID else {
            return nil
        }
        let underTest = appID.isEmpty ? "the app under test, which the recording does not name"
            : "the app under test, \(appID)"
        return ProcessedAction(
            operation: nil,
            step: nil,
            warnings: [SessionPlanWarning(
                kind: .excluded,
                actionIndex: offset,
                toolName: action.toolName,
                reason: "activate_application brought \(activated) to the front, but a generated test activates only"
                    + " \(underTest)",
                category: .actionExcluded
            )]
        )
    }

    /// `action` as the plan holds it, unchanged unless it is an activation. That operation takes no
    /// arguments: which app it means is the test's, and the generated code has its own wait.
    static func withoutActivationArguments(_ action: SessionAction) -> SessionAction {
        guard action.toolName == StudioTool.activateApplication.rawValue else { return action }
        return SessionAction(
            timestamp: action.timestamp,
            toolName: action.toolName,
            arguments: [:],
            result: action.result,
            isError: action.isError,
            intent: action.intent
        )
    }
}
