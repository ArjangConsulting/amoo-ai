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
        (body.contains(XCUITestWait.visibility.callPrefix) ? visibilityHelper(for: target) : "")
            + (body.contains(XCUITestWait.selection.callPrefix) ? selectionHelper : "")
            + (body.contains(XCUITestWait.enabled.callPrefix) ? enabledHelper : "")
            + (body.contains(XCUITestWait.selectedCount.callPrefix) && !usesTestCommons ? selectedCountHelper : "")
            + (body.contains("requireSingleMatch(") ? singleMatchHelper : "")
            + (callsPastedTextInput(body) ? textInputHelper : "")
            + KeyboardDismissal.xcuiTestHelper(body: body, context: context)
            + (body.contains("swipe(from: ") ? SwipeGeometry.xcuiTestHelper : "")
    }

    /// Emitted only into a test that checks a label or text selector. It waits for a match first, so
    /// it counts the screen the step acts on, then drops what the live resolver drops: static text
    /// with no id inside a control with the same label, and scroll bars.
    static let singleMatchHelper = """
        private func requireSingleMatch(
            _ query: XCUIElementQuery,
            named name: String = "Element",
            timeout: TimeInterval? = nil,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            guard query.firstMatch.waitForExistence(timeout: timeout ?? defaultTimeout) else { return }
            let matches: [any XCUIElementSnapshot] = query.allElementsBoundByIndex
                .compactMap { try? $0.snapshot() }
            let controls: [any XCUIElementSnapshot] = matches
                .filter { $0.elementType != .staticText && !$0.label.isEmpty }
            let distinct: [any XCUIElementSnapshot] = matches.filter { match in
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
            }
            XCTAssertLessThanOrEqual(
                distinct.count,
                1,
                "\\(name) matched \\(distinct.count) elements. Name it by id, scope it with parent_id, or"
                    + " record first or index to pick one.\\n\\(query.debugDescription)",
                file: file,
                line: line
            )
        }


    """
}
