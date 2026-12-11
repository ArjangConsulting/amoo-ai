extension String {
    /// This source without whitespace or commas. Generated Kotlin wraps a statement that does not fit
    /// its line, adding line breaks, indentation and trailing commas, so a check of a statement's text
    /// compares both sides in this form to read the same whether or not the statement was wrapped.
    var unwrapped: String {
        String(filter { !$0.isWhitespace && $0 != "," })
    }

    /// Whether this source holds `statement`, wrapped over several lines or not.
    func containsUnwrapped(_ statement: String) -> Bool {
        unwrapped.contains(statement.unwrapped)
    }
}
