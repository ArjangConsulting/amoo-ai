import StudioProtocol

/// The field `set_text` / `fill_field` writes to, resolved the way the live tool resolves it
/// (`DriverToolExecutor.resolveTextInput`): when a selector with no recorded pick matches several
/// elements of which exactly one is a text input, the input is the target. A SwiftUI search bar's
/// magnifier image carries the field's identifier, so the field's own id matches two elements. Any
/// other multiple match stays strict and fails, as it does live.
extension XCUITestEmitter {
    /// `textInput(<query>, timeout:)` for `operation`, or `nil` when the normal lookup already matches
    /// the live tool: a recorded pick, a label the context looks up through its own helper, or a
    /// selector an earlier step already resolved to one element (a tap on the field before typing),
    /// which that step would have failed on had the selector matched more.
    static func textInputElement(
        _ operation: StudioToolOperation,
        context: StudioTestContext?,
        lookups: [String: String]
    ) throws -> String? {
        guard let matches = try textInputMatches(operation, context: context, lookups: lookups) else { return nil }
        let timeout = try timeoutExpression(operation, context: context)
        if usesTestCommons {
            return "\(matches).textInput(timeout: .seconds(\(timeout)))"
        }
        return "textInput(\(matches), timeout: \(timeout))"
    }

    /// For an optional step, the guard before `textInput(…)`, which waits for the field but answers with an
    /// element either way: without it, an absent field would be waited for twice. Empty for a required step.
    static func optionalFieldGuard(
        _ operation: StudioToolOperation,
        context: StudioTestContext?,
        lookups: [String: String]
    ) throws -> String {
        guard rendersOptionalStep,
              let matches = try textInputMatches(operation, context: context, lookups: lookups) else { return "" }
        let timeout = try timeoutExpression(operation, context: context)
        return "\(indent)\(optionalWait(.existence, "\(matches).firstMatch", timeout: timeout))\n"
    }

    /// The query `textInput` resolves to one field, or `nil` when the normal lookup is used.
    private static func textInputMatches(
        _ operation: StudioToolOperation,
        context: StudioTestContext?,
        lookups: [String: String]
    ) throws -> String? {
        guard try elementPick(operation) == nil, try lookups[query(operation, context: context)] == nil else {
            return nil
        }
        let arguments = operation.arguments
        let id = arguments["id"]
        let unscoped = (arguments["parent_id"] ?? "").isEmpty
        if let label = arguments["label"], id == nil, arguments["contains_text"] == nil, unscoped,
           context?.labelExpressions[label] != nil {
            return nil
        }
        let matches: String
        if let id, arguments["label"] == nil, arguments["contains_text"] == nil, unscoped {
            // A lone id: the one form of the query that can count its matches. A lookup template names
            // a single element, so it cannot be used to find the input among several.
            let identifier = context?.selectorExpressions[id] ?? literal(id)
            let scope = typedQuery(operation, context: context, idKey: "id").map { "app.\($0.property)" }
                ?? "app.descendants(matching: .any)"
            matches = "\(scope).matching(identifier: \(identifier))"
        } else {
            let element = try query(operation, context: context)
            guard let narrowing = [".element", ElementPick.first.suffix].first(where: element.hasSuffix) else {
                return nil
            }
            matches = String(element.dropLast(narrowing.count))
        }
        return matches
    }

    /// Emitted only into a test that calls it.
    static let textInputHelper = """
        /// The element `set_text` writes to: the query's single match, or among several matches the one
        /// text input. A SwiftUI search bar's magnifier image carries the field's identifier.
        private func textInput(
            _ query: XCUIElementQuery,
            timeout: TimeInterval? = nil
        ) -> XCUIElement {
            let found: Bool = query.firstMatch.waitForExistence(timeout: timeout ?? defaultTimeout)
            guard found, query.count > 1 else { return query.element }
            let types: [UInt] = [
                XCUIElement.ElementType.textField, .secureTextField, .searchField, .textView
            ].map(\\.rawValue)
            let inputs: XCUIElementQuery = query
                .matching(NSPredicate(format: "elementType IN %@", types))
            return inputs.count == 1 ? inputs.element : query.element
        }


    """
}

extension XCUITestEmitter {
    static func elementVariableName(
        for operation: StudioToolOperation,
        idKey: String = "id",
        labelKey: String = "label",
        containsTextKey: String = "contains_text",
        element: String? = nil,
        naming: StudioTestContext.ElementNaming? = nil
    ) -> String {
        // `name_hint` is a naming-only key the session compiler attaches — from a `find_elements`
        // observation, or from a role it inferred from the flow (a picker's `…PresetOption`). It
        // never affects the selector, so the id/label the query actually uses stays the contract;
        // it wins over the raw label precisely because it is the compiler's more specific answer.
        TestIdentifierNaming.elementVariableBase(
            id: operation.arguments[idKey],
            label: operation.arguments["name_hint"] ?? operation.arguments[labelKey],
            containsText: operation.arguments[containsTextKey],
            elementType: TestIdentifierNaming.elementType(of: operation),
            queriedElementType: element.flatMap(TestIdentifierNaming.queriedElementType(in:)),
            naming: naming
        )
    }
}
