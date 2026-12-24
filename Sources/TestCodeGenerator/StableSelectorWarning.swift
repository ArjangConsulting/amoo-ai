import StudioProtocol

/// A generated step that finds or checks its element by text breaks when the copy or the language
/// changes. `amoo generate test` names such steps, so the app can give those elements an id.
public enum StableSelectorWarning {
    /// A warning listing the steps of `test` that find their element by text and no id, or `nil`.
    /// Text the context maps through `labelExpressions` is the project's own localized lookup, so it
    /// does not count.
    public static func warning(for test: StudioAuthoredTest) -> String? {
        let operations = test.compiledPlan?.toolOperations ?? []
        let byText = operations.enumerated().compactMap { index, operation -> String? in
            operation.textSelector(labelExpressions: test.testContext?.labelExpressions ?? [:])
                .map { "step \(index + 1) \(operation.tool) \($0)" }
        }
        guard !byText.isEmpty else { return nil }
        let shown = byText.prefix(3).joined(separator: "; ") + (byText.count > 3 ? "; …" : "")
        let idName = test.platform == .android ? "a test tag or resource id" : "an accessibility identifier"
        return "warning: \(byText.count) step(s) find or check their element by text (\(shown)); the test breaks"
            + " when the copy or language changes. Give an element found by text \(idName) and record the flow"
            + " again, or map text the check is about through labelExpressions."
    }
}
