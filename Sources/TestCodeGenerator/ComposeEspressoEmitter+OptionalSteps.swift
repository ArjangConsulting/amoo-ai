import StudioProtocol

extension ComposeEspressoEmitter {
    /// The statements `operation` becomes: an optional one's in a block that fails nothing.
    static func statement(
        for operation: StudioToolOperation,
        next: StudioToolOperation?,
        context: StudioTestContext?,
        useTestCommons: Bool = false
    ) throws -> String {
        // A scroll that looks for the next step's element fails without it, and an optional step's may be absent.
        let target = next?.isOptional == true ? nil : next
        guard operation.isOptional else {
            return try requiredStatement(
                for: operation, next: target, context: context, useTestCommons: useTestCommons
            )
        }
        let body = try OptionalSteps.operations(of: operation).map {
            try requiredStatement(for: $0, next: target, context: context, useTestCommons: useTestCommons)
        }
        return KotlinOptionalStep.wrapping(body.joined(separator: "\n"), for: operation)
    }
}
