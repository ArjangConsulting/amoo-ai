import StudioProtocol

/// The Views emitter's side of answering another app's "isn't responding" dialog (see
/// `KotlinSystemDialog`): every Espresso call in a step is wrapped, since each one fails behind the
/// dialog. Extension code and context helper calls belong to the app and are left as they are.
extension EspressoEmitter {
    /// Whether the test uses the KotlinTestCommons helpers, by the emitter's setting, the context's
    /// `useTestCommons` or its imports.
    func usesSharedHelpers(_ test: StudioAuthoredTest) -> Bool {
        useTestCommons || test.testContext?.useTestCommons == true
            || TestHelperRendering.imports(for: test.testContext).contains(Self.sharedHelpersImport)
    }

    /// The body statement for each operation, exactly as `generate` splices it in.
    func bodyStatements(_ test: StudioAuthoredTest) throws -> [String] {
        let shared = usesSharedHelpers(test)
        let answers = test.compiledPlan?.dismissSystemDialogs == true
        func required(_ operation: StudioToolOperation) throws -> String {
            let statement = try Self.statement(for: operation, context: test.testContext, useTestCommons: shared)
            guard answers, StudioExtensionCode.lines(of: operation) == nil,
                  try TestHelperRendering.call(for: operation, context: test.testContext, literal: Self.literal) == nil
            else { return statement }
            return KotlinSystemDialog.wrapping(statement, calls: KotlinSystemDialog.espressoCalls)
        }
        return try (test.compiledPlan?.toolOperations ?? []).map { operation in
            guard operation.isOptional else { return try required(operation) }
            let body = try OptionalSteps.operations(of: operation).map(required).joined(separator: "\n")
            return KotlinOptionalStep.wrapping(body, for: operation)
        }
    }
}
