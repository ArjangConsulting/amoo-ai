import AmooCore
import StudioProtocol

/// An Android instrumentation test runs inside the app's process, so its relaunch recreates the
/// Activity and keeps the process, while `amoo flow` starts a new one. Whatever the app does once per
/// process is not redone in the generated test. `amoo generate test` names such relaunches, and the
/// extension checks after them, whose results amoo cannot see into.
public enum WarmRelaunchWarning {
    /// A warning naming the relaunch steps of an Android `test` and the extension steps after them,
    /// or `nil`.
    public static func warning(for test: StudioAuthoredTest) -> String? {
        guard test.platform == .android else { return nil }
        let operations = test.compiledPlan?.toolOperations ?? []
        let relaunches = operations.indices.filter { operations[$0].tool == StudioTool.relaunchApplication.rawValue }
        guard let first = relaunches.first else { return nil }
        let checks = operations.indices.dropFirst(first + 1).compactMap { index in
            extensionTool(operations[index]).map { "step \(index + 1) \($0)" }
        }
        let steps = relaunches.map { "step \($0 + 1)" }.joined(separator: ", ")
        let review = checks.isEmpty
            ? "Check the steps after it."
            : "Check the extension steps after it: " + checks.joined(separator: ", ") + "."
        return "warning: the relaunch at \(steps) recreates the Activity but keeps the app's process, since an"
            + " Android instrumentation test runs inside it; `amoo flow` starts a new process. What the app"
            + " does once per process (a request at start-up, in-memory state) is not redone, so a check that"
            + " needs it passes in the flow and fails in this test. \(review)"
    }

    /// The flow extension tool `operation` records, before or after its code is attached.
    private static func extensionTool(_ operation: StudioToolOperation) -> String? {
        if operation.tool == StudioExtensionCode.operationTool {
            return operation.arguments[StudioExtensionCode.stepArgument]
        }
        return StudioExtensionCode.isExtensionTool(operation.tool) ? operation.tool : nil
    }
}
