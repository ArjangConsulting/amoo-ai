import StudioProtocol

public extension SessionPlanCompiler {
    /// `test` with its plan recording how many of its leading operations ran before the app's first
    /// launch: those compiled from the first `actions` actions. Unchanged when none did.
    ///
    /// A flow's first launch is the session's configuration, not an action, so this is the only
    /// record of where it stood among the steps.
    static func launching(_ test: StudioAuthoredTest, afterActions actions: Int) -> StudioAuthoredTest {
        guard actions > 0, var plan = test.compiledPlan, let operations = plan.toolOperations else { return test }
        let count = operations.prefix { operation in
            guard operation.id.hasPrefix("step-"), let index = Int(operation.id.dropFirst("step-".count)) else {
                return false
            }
            return index < actions
        }.count
        guard count > 0 else { return test }
        plan.preLaunchOperations = count
        return test.replacingPlan(plan)
    }
}
