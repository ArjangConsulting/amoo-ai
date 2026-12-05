import StudioProtocol

/// The failing statements that stand in for recorded actions a plan could not compile, which
/// `--allow-incomplete` lets through. Each goes where its action ran: before the first operation
/// compiled from a later action. An action index is not an offset into the operations, since some
/// actions compile to nothing and a tap's expectation adds an assertion.
enum UncompiledSteps {
    /// `statements` (one per operation, in order) with a failing statement, built by `failure` from
    /// the warning's message, inserted for each excluded action of `plan`.
    static func inserting(
        into statements: [String],
        operations: [StudioToolOperation],
        plan: StudioCompiledPlan?,
        failure: (String) -> String
    ) -> [String] {
        let excluded = (plan?.excludedWarnings ?? []).sorted { $0.actionIndex < $1.actionIndex }
        guard !excluded.isEmpty else { return statements }
        let actionIndices = operations.map { actionIndex(of: $0) }
        let mapsActions = actionIndices.contains { $0 != nil }
        var result = statements
        for warning in excluded.reversed() {
            let offset = if mapsActions {
                actionIndices.firstIndex { ($0 ?? Int.min) > warning.actionIndex } ?? statements.count
            } else {
                min(warning.actionIndex, statements.count)
            }
            let message = "Uncompiled required action \(warning.actionIndex) (\(warning.toolName)): \(warning.reason)"
            result.insert(failure(message), at: min(offset, result.count))
        }
        return result
    }

    /// The recorded action an operation was compiled from, read from its `step-<index>` id.
    static func actionIndex(of operation: StudioToolOperation) -> Int? {
        guard operation.id.hasPrefix("step-") else { return nil }
        return Int(operation.id.dropFirst("step-".count))
    }
}
