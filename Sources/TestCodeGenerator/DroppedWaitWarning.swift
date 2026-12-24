import StudioProtocol

/// A flow's `wait` before an `assert_absent`, or before an extension's step that declares the pause
/// matters, which the plan left out and recorded a warning for. `amoo generate test` repeats it, since
/// the generated check proves less than the flow's.
public enum DroppedWaitWarning {
    /// One warning per such check of `test`, one per line, or `nil` when there is none.
    public static func warning(for test: StudioAuthoredTest) -> String? {
        let dropped = (test.compiledPlan?.warnings ?? []).filter {
            $0.category == .waitBeforeAbsenceDropped || $0.category == .exactCountWaitDropped
        }
        guard !dropped.isEmpty else { return nil }
        return dropped.map { "warning: \($0.reason)" }.joined(separator: "\n")
    }
}
