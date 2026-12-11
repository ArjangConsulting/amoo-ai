import StudioProtocol

/// Names the step functions a long generated test is split into, on every platform.
enum StepFunctionNaming {
    /// The called flow every operation of a run came from (the innermost one), else `steps<n>`.
    static func name(for operations: [StudioToolOperation], index: Int, test: StudioAuthoredTest) -> String {
        let actions = operations.compactMap(UncompiledSteps.actionIndex(of:))
        guard actions.count == operations.count, let first = actions.min(), let last = actions.max() else {
            return "steps\(index + 1)"
        }
        let enclosing = (test.compiledPlan?.groups ?? [])
            .filter { $0.firstAction <= first && last <= $0.lastAction }
            .min { $0.lastAction - $0.firstAction < $1.lastAction - $1.firstAction }
        return enclosing.map { TestIdentifierNaming.camelCase($0.name, fallback: "steps\(index + 1)") }
            ?? "steps\(index + 1)"
    }
}
