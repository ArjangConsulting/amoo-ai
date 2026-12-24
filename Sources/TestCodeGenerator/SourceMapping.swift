import StudioProtocol

// Each emitter maps its own operations: it renders the same deterministic statements `generate`
// splices into the test body, then locates them in the finished source. `generate` itself is
// untouched, so mapped and unmapped output are always identical.

public extension XCUITestEmitter {
    func generateMapped(_ test: StudioAuthoredTest) throws -> StudioGeneratedSource {
        try VarExpressions
            .withScope(of: test) { try Self.withPromptScope(of: test) { try generateMappedInScope(test) } }
    }

    private func generateMappedInScope(_ authored: StudioAuthoredTest) throws -> StudioGeneratedSource {
        let result = try generate(authored)
        let test = OptionalSteps.wrappingExtensionSteps(authored, language: .swift)
        let merged = ExpectationMerging.merge(test)
        let operations = merged.operations
        var localNames = try LocalNameAllocator(for: test.testContext)
        var lookups = [String: String]()
        let statements = try operations.map {
            try Self.statement(
                for: $0, context: test.testContext, localNames: &localNames, lookups: &lookups, target: target
            )
        }
        return mapped(result, statements: statements, merged: merged)
    }
}

public extension EspressoEmitter {
    func generateMapped(_ test: StudioAuthoredTest) throws -> StudioGeneratedSource {
        try VarExpressions.withScope(of: test) { try generateMappedInScope(test) }
    }

    private func generateMappedInScope(_ authored: StudioAuthoredTest) throws -> StudioGeneratedSource {
        let result = try generate(authored)
        let test = OptionalSteps.wrappingExtensionSteps(authored, language: .kotlin)
        let merged = ExpectationMerging.merge(test, mergesStateChecks: false)
        let statements = try bodyStatements(ExpectationMerging.merging(test, mergesStateChecks: false))
        return mapped(result, statements: statements, merged: merged)
    }
}

public extension ComposeEspressoEmitter {
    func generateMapped(_ test: StudioAuthoredTest) throws -> StudioGeneratedSource {
        try VarExpressions.withScope(of: test) { try generateMappedInScope(test) }
    }

    private func generateMappedInScope(_ authored: StudioAuthoredTest) throws -> StudioGeneratedSource {
        let result = try generate(authored)
        let test = OptionalSteps.wrappingExtensionSteps(authored, language: .kotlin)
        let merged = ExpectationMerging.merge(test)
        let operations = merged.operations
        let statements = try Self.$answersSystemDialogs.withValue(test.compiledPlan?.dismissSystemDialogs == true) {
            try operations.indices.map { index in
                let next = index + 1 < operations.count ? operations[index + 1] : nil
                return try Self.statement(for: operations[index], next: next, context: test.testContext)
            }
        }
        return mapped(result, statements: statements, merged: merged)
    }
}

/// Entries carry the plan's own operation indices; an expectation merged into the next step has none.
private func mapped(
    _ result: StudioTestExportResult,
    statements: [String],
    merged: ExpectationMerging.Result
) -> StudioGeneratedSource {
    let entries = StudioSourceMapper.map(
        statements: statements,
        operationIds: merged.operations.map(\.id),
        in: result.source
    )
    return .init(
        fileName: result.fileName,
        source: result.source,
        language: StudioGeneratedSource.language(forFileName: result.fileName),
        sourceMap: entries.map { entry in
            .init(
                operationIndex: merged.sources[entry.operationIndex],
                operationId: entry.operationId,
                startLine: entry.startLine,
                endLine: entry.endLine
            )
        }
    )
}
