import StudioProtocol

/// A label or text selector with no recorded `first` / `index` must name one element.
///
/// The live resolver reports `ambiguous_selector` when such a selector matches several elements,
/// after it collapses a control and the static text that only repeats its label into the control.
/// XCUITest has no query that expresses that collapse, so the generated query keeps `.firstMatch`
/// (the control comes before its own text in tree order) and a generated check fails the test when
/// more than one element remains. An id selector needs no check: its query ends in `.element`, which
/// fails on duplicates by itself.
extension XCUITestEmitter {
    /// The check for `operation`'s selector against `variable`'s query, or `""` when it needs none.
    static func singleMatchCheck(
        _ operation: StudioToolOperation,
        variable: String,
        context: StudioTestContext?,
        idKey: String = "id",
        labelKey: String = "label"
    ) throws -> String {
        guard let query = try unpickedTextQuery(operation, context: context, idKey: idKey, labelKey: labelKey) else {
            return ""
        }
        let timeout = try timeoutExpression(operation, context: context)
        if rendersOptionalStep {
            return "\(indent)\(optionalGuard("hasSingleMatch(\(query), timeout: \(timeout))"))"
        }
        return "\(indent)requireSingleMatch(\(query), named: \(literal(variable)), timeout: \(timeout))"
    }

    /// The matching query behind a label or text selector with no pick, without its `.firstMatch`;
    /// `nil` for an id selector, a picked one, or a label the context looks up through its own helper.
    private static func unpickedTextQuery(
        _ operation: StudioToolOperation,
        context: StudioTestContext?,
        idKey: String,
        labelKey: String
    ) throws -> String? {
        guard operation.arguments[idKey] == nil, try elementPick(operation) == nil else { return nil }
        if let label = operation.arguments[labelKey], operation.arguments["contains_text"] == nil,
           (operation.arguments["parent_id"] ?? "").isEmpty, context?.labelExpressions[label] != nil {
            return nil
        }
        let element = try query(operation, context: context, idKey: idKey, labelKey: labelKey)
        let suffix = ElementPick.first.suffix
        guard element.hasSuffix(suffix) else { return nil }
        return String(element.dropLast(suffix.count))
    }

    /// The helpers only a body that calls them carries.
    static func bodyDrivenHelpers(_ body: String, context: StudioTestContext?, target: Target) -> String {
        (body.contains(XCUITestWait.visibility.callPrefix) || body.contains("isOnScreen(")
            ? visibilityHelper(for: target) : "")
            + (body.contains(XCUITestWait.selection.callPrefix) ? selectionHelper : "")
            + (body.contains(XCUITestWait.enabled.callPrefix) ? enabledHelper : "")
            + (body.contains(XCUITestWait.selectedCount.callPrefix) && !usesTestCommons ? selectedCountHelper : "")
            + (body.contains("waitForValue(") ? valueHelper : "")
            + (body.contains("requireSingleMatch(") ? singleMatchHelper : "")
            + (body.contains("hasSingleMatch(") ? hasSingleMatchHelper : "")
            + (body.contains("requireSingleMatch(") || body.contains("hasSingleMatch(") ? distinctMatchesHelper : "")
            + (callsPastedTextInput(body) ? textInputHelper : "")
            + KeyboardDismissal.xcuiTestHelper(body: body, context: context)
            + (body.contains("swipe(from: ") ? SwipeGeometry.xcuiTestHelper : "")
    }

    /// The check of an element's value, which is polled for the step's timeout as the live `assert_value`
    /// does: an exact value, or else a substring.
    static func valueCheck(
        _ variable: String,
        exact: String?,
        substring: String,
        _ operation: StudioToolOperation,
        context: StudioTestContext?
    ) throws -> String {
        let timeout = try timeoutExpression(operation, context: context)
        let text = literal(exact ?? substring)
        if usesTestCommons {
            let match = exact == nil ? ".contains(\(text))" : ".equals(\(text))"
            return "\(variable).wait(for: .value(\(match)), timeout: .seconds(\(timeout)), "
                + "named: \(literal(variable)))"
        }
        let format = exact == nil ? "value CONTAINS %@" : "value == %@"
        let assertion = exact == nil
            ? "XCTAssertTrue(((\(variable).value as? String) ?? \"\").contains(\(text)))"
            : "XCTAssertEqual(\(variable).value as? String, \(text))"
        return "waitForValue(\(variable), \(literal(format)), \(text), timeout: \(timeout))\n\(indent)\(assertion)"
    }

    /// Emitted only into a test that checks a value. The assertion after it reports one that never matches.
    static let valueHelper = """
        private func waitForValue(_ element: XCUIElement, _ format: String, _ text: String, timeout: TimeInterval) {
            let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, text), object: element)
            _ = XCTWaiter().wait(for: [matches], timeout: timeout)
        }


    """

    /// Emitted only into a test that checks a label or text selector. It waits for a match first, so
    /// it counts the screen the step acts on.
    static let singleMatchHelper = """
        private func requireSingleMatch(
            _ query: XCUIElementQuery,
            named name: String = "Element",
            timeout: TimeInterval? = nil,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            guard query.firstMatch.waitForExistence(timeout: timeout ?? defaultTimeout) else { return }
            let found: Int = distinctMatches(of: query)
            XCTAssertLessThanOrEqual(
                found,
                1,
                "\\(name) matched \\(found) elements. Name it by id, scope it with parent_id, or"
                    + " record first or index to pick one.\\n\\(query.debugDescription)",
                file: file,
                line: line
            )
        }


    """

    /// The same check for an optional step, which skips where a required one fails the test.
    static let hasSingleMatchHelper = """
        /// Whether `query` has a match within `timeout`, and only one.
        private func hasSingleMatch(_ query: XCUIElementQuery, timeout: TimeInterval) -> Bool {
            query.firstMatch.waitForExistence(timeout: timeout) && distinctMatches(of: query) <= 1
        }


    """

    /// Both checks drop what the live resolver drops: static text with no id inside a control with the same
    /// label, and scroll bars.
    static let distinctMatchesHelper = """
        /// How many elements `query` matches, a control and the text that repeats its label being one.
        private func distinctMatches(of query: XCUIElementQuery) -> Int {
            let matches: [any XCUIElementSnapshot] = query.allElementsBoundByIndex
                .compactMap { try? $0.snapshot() }
            let controls: [any XCUIElementSnapshot] = matches
                .filter { $0.elementType != .staticText && !$0.label.isEmpty }
            return matches.filter { match in
                let scrollBar: Bool = match.label.hasPrefix("Vertical scroll bar")
                    || match.label.hasPrefix("Horizontal scroll bar")
                if match.identifier.isEmpty, scrollBar {
                    return false
                }
                let text: Bool = match.elementType == .staticText && !match.label.isEmpty
                guard text, match.identifier.isEmpty else {
                    return true
                }
                return !controls.contains { $0.label == match.label && $0.frame.contains(match.frame) }
            }.count
        }


    """
}
