import StudioProtocol

/// Steps a flow ran that no generated test can reproduce, such as setting or checking a foldable's
/// hinge posture. The compiler leaves them out without blocking generation; `amoo generate test`
/// names them, so a reader knows the test does not do everything the flow did.
public enum UntranslatableStepsWarning {
    /// One warning naming every such step of `test`, or `nil` when there is none.
    public static func warning(for test: StudioAuthoredTest) -> String? {
        let steps = (test.compiledPlan?.warnings ?? [])
            .filter { $0.category == .deviceStateUntranslatable }
            .sorted { $0.actionIndex < $1.actionIndex }
        guard !steps.isEmpty else { return nil }
        let list = steps.map { warning in
            "action \(warning.actionIndex) \(warning.toolName)" + (warning.state.map { " (\($0))" } ?? "")
        }.joined(separator: ", ")
        return "warning: this test cannot be accurately translated to code: \(list) set or check device state a"
            + " generated test cannot reproduce, so the test leaves them out. Run it with the device already in"
            + " that state, and keep the check in the flow."
    }
}
