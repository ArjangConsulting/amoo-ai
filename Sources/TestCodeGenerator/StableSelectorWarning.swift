import StudioProtocol

/// A generated step that finds its element by text, not id, breaks when the copy or the language
/// changes. `amoo generate test` names such steps, so the app can give those elements an id.
public enum StableSelectorWarning {
    /// Steps that act on one element, as they appear in a compiled plan.
    static let elementActions: Set<String> = ["tap_element", "set_text", "fill_field", "scroll_to_element"]

    /// A warning listing the steps of `test` that find their element by text and no id, or `nil`.
    /// Text the context maps through `labelExpressions` is the project's own localized lookup, so it
    /// does not count.
    public static func warning(for test: StudioAuthoredTest) -> String? {
        let operations = test.compiledPlan?.toolOperations ?? []
        let byText = operations.enumerated().compactMap { index, operation -> String? in
            textSelector(operation, context: test.testContext).map { "step \(index + 1) \(operation.tool) \($0)" }
        }
        guard !byText.isEmpty else { return nil }
        let shown = byText.prefix(3).joined(separator: "; ") + (byText.count > 3 ? "; …" : "")
        let idName = test.platform == .android ? "a test tag or resource id" : "an accessibility identifier"
        return "warning: \(byText.count) step(s) find their element by text, not id (\(shown)); the test breaks"
            + " when the copy or language changes. Give those elements \(idName) and record the flow again."
    }

    /// `label "…"` or `contains_text "…"` for a step that finds its element by text alone.
    static func textSelector(_ operation: StudioToolOperation, context: StudioTestContext?) -> String? {
        let arguments = operation.arguments
        guard elementActions.contains(operation.tool), (arguments["id"] ?? "").isEmpty else { return nil }
        if let label = arguments["label"], !label.isEmpty {
            return context?.labelExpressions[label] == nil ? "label \"\(label)\"" : nil
        }
        if let text = arguments["contains_text"], !text.isEmpty {
            return "contains_text \"\(text)\""
        }
        return nil
    }
}
