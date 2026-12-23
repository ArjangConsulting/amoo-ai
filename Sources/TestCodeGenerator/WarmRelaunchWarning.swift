import AmooCore
import StudioProtocol

/// An Android instrumentation test runs inside the app's process, so its relaunch recreates the
/// Activity and keeps the process, while `amoo flow` starts a new one. Whatever the app does once per
/// process is not redone in the generated test. `amoo generate test` names such relaunches, and the
/// extension checks after them, whose results amoo cannot see into. A relaunch the author accepted with
/// `warm_relaunch_ok` is not named.
public enum WarmRelaunchWarning {
    /// One warning per relaunch of an Android `test`, naming its step and the extension steps between
    /// it and the next relaunch, one per line, or `nil` when there is no relaunch to name.
    public static func warning(for test: StudioAuthoredTest) -> String? {
        guard test.platform == .android else { return nil }
        let operations = test.compiledPlan?.toolOperations ?? []
        let relaunches = operations.indices.filter { operations[$0].tool == StudioTool.relaunchApplication.rawValue }
        guard !relaunches.isEmpty else { return nil }
        let warnings = relaunches.enumerated().compactMap { position, relaunch -> String? in
            guard operations[relaunch].arguments[RelaunchConfiguration.warmRelaunchOKKey] != "true" else { return nil }
            // An accepted relaunch still ends the range of the one before it.
            let end = position + 1 < relaunches.count ? relaunches[position + 1] : operations.count
            let checks = (relaunch + 1 ..< end).compactMap { index in
                extensionTool(operations[index]).map { "step \(index + 1) \($0)" }
            }
            let review = checks.isEmpty
                ? "Check the steps after it."
                : "Check the extension steps after it: " + checks.joined(separator: ", ") + "."
            return "warning: the relaunch at step \(relaunch + 1) recreates the Activity but keeps the app's process,"
                + " since an Android instrumentation test runs inside it; `amoo flow` starts a new process. What"
                + " the app does once per process (a request at start-up, in-memory state) is not redone, so a"
                + " check that needs it passes in the flow and fails in this test. \(review)"
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
    }

    /// The flow extension tool `operation` records, before or after its code is attached.
    private static func extensionTool(_ operation: StudioToolOperation) -> String? {
        if operation.tool == StudioExtensionCode.operationTool {
            return operation.arguments[StudioExtensionCode.stepArgument]
        }
        return StudioExtensionCode.isExtensionTool(operation.tool) ? operation.tool : nil
    }
}
