import StudioProtocol

/// The expectation of an `assert_selected_count` operation, shared so every emitter reads it the same way.
enum SelectedCountAssertion {
    /// `expected` must be a non-negative integer. A missing or unreadable count is rejected instead of
    /// defaulting, and a pick (`index` / `first`) or a free-text `description` is rejected because a
    /// count has no single element to guess or pick.
    static func expectation(_ operation: StudioToolOperation) throws -> Int {
        guard let raw = operation.arguments["expected"] else {
            throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "expected")
        }
        guard let expected = Int(raw), expected >= 0 else {
            throw TestCodeGeneratorError.invalidArgument(tool: operation.tool, argument: "expected", value: raw)
        }
        for key in ["index", "first", "description"] where operation.arguments[key] != nil {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool, argument: key, value: "a count has no single element to guess or pick"
            )
        }
        let scoped = ["id", "label", "contains_text", "parent_id"]
            .contains { operation.arguments[$0]?.isEmpty == false }
        guard scoped else {
            throw TestCodeGeneratorError.missingArgument(
                tool: operation.tool, argument: "id, label, contains_text, or parent_id"
            )
        }
        return expected
    }
}
