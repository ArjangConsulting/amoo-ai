import StudioProtocol

/// `assert_selected_count` as XCUITest: the candidates as a query, a wait for the first of them, then
/// a wait for exactly `expected` of them to be selected.
///
/// Every other step narrows its query to one element; a count keeps the whole query. Its scope and
/// constraints are built as `query(_:context:)` builds them (`parent_id` first, then every given field)
/// and stop before any narrowing. The existence wait comes first, so a screen that never shows a
/// candidate fails even when `expected` is 0, and it goes through the same `waitForExistence` (or its
/// `waitBindings` replacement) as every other step. With SwiftTestCommonsXCUI the count is the
/// query's `waitForSelectedCount(_:timeout:named:)`; otherwise a helper is pasted into the test.
extension XCUITestEmitter {
    static func selectedCountStatement(
        for operation: StudioToolOperation,
        context: StudioTestContext?,
        localNames: inout LocalNameAllocator
    ) throws -> String {
        let expected = try SelectedCountAssertion.expectation(operation)
        let candidates = try candidatesQuery(operation, context: context)
        let variable = localNames.next(candidatesVariableBase(operation, query: candidates, context: context))
        let type = context?.codeStyle?.explicitTypes == true ? ": XCUIElementQuery" : ""
        let timeout = try timeoutExpression(operation, context: context)
        let existence = try waitCall(
            .existence, "\(variable).firstMatch", operation, context: context, named: variable
        )
        let count = usesTestCommons && context?.waitBindings[XCUITestWait.selectedCount.name] == nil
            ? "\(variable).waitForSelectedCount(\(expected), timeout: .seconds(\(timeout)),"
            + " named: \(literal(variable)))"
            : try stateWait(
                .selectedCount, variable, expected: "\(expected)", timeout: timeout, context: context
            )
        return """
        \(indent)let \(variable)\(type) = \(candidates)
        \(indent)\(existence)
        \(indent)\(count)
        """
    }

    /// Every element the count reads: the descendants of `parent_id` when given, of the whole app
    /// otherwise, constrained by each of `id`, `label` and `contains_text` that is given. Mapped ids go
    /// through `selectorExpressions` and the context's lookup template, as in every other lookup.
    static func candidatesQuery(_ operation: StudioToolOperation, context: StudioTestContext?) throws -> String {
        var query = scopeQuery(operation, context: context).expression
        if let id = operation.arguments["id"] {
            query += ".matching(identifier: \(context?.selectorExpressions[id] ?? literal(id)))"
        }
        if let label = operation.arguments["label"] {
            query += ".matching(NSPredicate(format: \"label == %@\", \(literal(label))))"
        }
        if let contains = operation.arguments["contains_text"] {
            query += ".matching(NSPredicate(format: \"label CONTAINS %@\", \(literal(contains))))"
        }
        return query
    }

    /// The query's name: from the candidates' own selector when there is one, from `parent_id`
    /// otherwise, ending in `Elements` because the local holds a query, not one element.
    private static func candidatesVariableBase(
        _ operation: StudioToolOperation,
        query: String,
        context: StudioTestContext?
    ) -> String {
        var arguments = operation.arguments
        if !operation.hasSelector(), let parent = arguments["parent_id"] {
            arguments["id"] = parent
        }
        let named = StudioToolOperation(id: operation.id, tool: operation.tool, arguments: arguments)
        let naming = context?.elementNaming
        // A query has no element type, so where an element would take the `View` fallback it takes
        // `Elements` instead.
        let queryNaming = StudioTestContext.ElementNaming(
            suffixes: naming?.suffixes ?? [:], alwaysSuffix: naming?.alwaysSuffix ?? false, fallbackSuffix: "elements"
        )
        let base = arguments["id"].flatMap { context?.selectorExpressions[$0] }.flatMap {
            mappedVariableName($0, for: named, element: query, naming: queryNaming)
        } ?? elementVariableName(for: named, naming: naming)
        return base.hasSuffix("Elements") ? base : base + "Elements"
    }

    /// Emitted only into a test that counts selected elements without SwiftTestCommonsXCUI. It matches the
    /// library's `waitForSelectedCount`: no candidates never passes, even for `expected` 0, and both
    /// waits share one timeout.
    static let selectedCountHelper = """
        private func waitForSelectedCount(
            _ candidates: XCUIElementQuery,
            expected: Int,
            named name: String = "Elements",
            timeout: TimeInterval? = nil,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            let budget: TimeInterval = timeout ?? defaultTimeout
            let deadline: Date = .now.addingTimeInterval(budget)
            let selected: XCUIElementQuery = candidates
                .matching(NSPredicate(format: "isSelected == true"))
            let present = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "count > 0"),
                object: candidates
            )
            _ = XCTWaiter.wait(for: [present], timeout: budget)
            let reached = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "count == %d", expected),
                object: selected
            )
            _ = XCTWaiter.wait(for: [reached], timeout: max(0, deadline.timeIntervalSinceNow))
            let found: Int = candidates.count
            guard found > 0 else {
                XCTFail(
                    "\\(name) matched no elements before the timeout,"
                        + " so no selected count can be taken.",
                    file: file,
                    line: line
                )
                return
            }
            XCTAssertEqual(
                selected.count,
                expected,
                "\\(name): expected \\(expected) selected, found \\(selected.count) of \\(found)"
                    + " candidates after the timeout.\\n\\(selected.debugDescription)",
                file: file,
                line: line
            )
        }


    """
}
