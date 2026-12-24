import AmooCore
import StudioProtocol
import TestSession

extension SessionPlanCompiler {
    /// `processed` with its operation marked optional when the flow marked the steps it came from so.
    ///
    /// A relaunch compiled from a terminate and a launch is one operation. It is optional only when both
    /// steps are, so a required step never becomes a weaker one; with one of them optional it stays
    /// required, and a warning says so. An optional assertion asserts nothing, so it is not reported as
    /// preserved either.
    static func markingOptional(
        _ processed: ProcessedAction,
        optionalActions: Set<Int>,
        actions: [SessionAction],
        platform: Platform
    ) -> ProcessedAction {
        guard let operation = processed.operation, operation.id.hasPrefix("step-"),
              let index = Int(operation.id.dropFirst("step-".count)), actions.indices.contains(index)
        else { return processed }
        let sources = operation.tool == StudioTool.relaunchApplication.rawValue
            ? relaunchSources(of: index, in: actions, platform: platform) : [index]
        let optional = sources.filter(optionalActions.contains)
        guard !optional.isEmpty else { return processed }
        if optional.count == sources.count {
            return ProcessedAction(
                operation: operation.markingOptional(true),
                step: processed.step,
                warnings: processed.warnings.filter { $0.kind != .preserved }
            )
        }
        let warnings = optional.map { source in
            SessionPlanWarning(
                kind: .approximate,
                actionIndex: source,
                toolName: actions[source].toolName,
                reason: "optional in the flow, but the other step of the relaunch it is compiled into is not, so"
                    + " the generated test requires the whole relaunch"
            )
        }
        return ProcessedAction(
            operation: operation, step: processed.step, warnings: processed.warnings + warnings
        )
    }

    /// The actions the `relaunch_application` at `index` was compiled from: a terminate and the launch
    /// right after it, on Android a launch and the terminate folded into it across extension steps, else
    /// the launch alone.
    private static func relaunchSources(of index: Int, in actions: [SessionAction], platform: Platform) -> [Int] {
        if actions[index].toolName == "device_terminate_app" {
            return [index, index + 1]
        }
        if platform == .android, let terminate = terminatePrecedingLaunch(at: index, in: actions) {
            return [terminate, index]
        }
        return [index]
    }
}
