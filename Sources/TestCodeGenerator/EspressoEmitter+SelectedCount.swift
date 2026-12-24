import StudioProtocol

/// `assert_selected_count` in an Espresso Views test, for a count of zero only.
///
/// Zero is two waits the test already has: a candidate is displayed, then no displayed candidate is
/// selected. A count above zero cannot be generated faithfully: a `ViewGroup` passes `setSelected` on
/// to its children, and the accessibility tree the flow counted leaves out views that are not
/// important for accessibility, so the two counts differ for any number above zero. Zero is zero in
/// both. Generation stops for those instead of emitting a weaker check.
extension EspressoEmitter {
    static let selectedCountAboveZeroReason = "View selection propagates to child views, so a count above zero"
        + " is not the count the flow observed. Assert each element with assert_selected."

    static func selectedCountStatement(for operation: StudioToolOperation, shared: Bool) throws -> String {
        let expected = try SelectedCountAssertion.expectation(operation)
        guard expected == 0 else {
            throw TestCodeGeneratorError.unsupportedAssertion(
                tool: operation.tool, emitter: "Espresso", reason: selectedCountAboveZeroReason
            )
        }
        let candidates = try candidatesMatcher(operation)
        let timeout = try timeoutMilliseconds(for: operation)
        let selected = candidates.hasPrefix("allOf(")
            ? "\(candidates.dropLast()), isSelected())" : "allOf(\(candidates), isSelected())"
        // One line each: the finishing pass wraps what does not fit.
        return """
        \(indent)\(displayedWait(candidates, timeout: timeout, shared: shared))
        \(indent)\(notDisplayedWait(selected, timeout: timeout, shared: shared))
        """
    }

    /// Every view the count reads: each given field of `id`, `label` and `contains_text` must match,
    /// inside the `parent_id` subtree when one is given, and `parent_id` alone means every view inside
    /// it. Never narrowed with `withIndex`: a count has no single view.
    static func candidatesMatcher(_ operation: StudioToolOperation) throws -> String {
        let parent = operation.arguments["parent_id"].flatMap { $0.isEmpty ? nil : $0 }
        guard operation.hasSelector() else {
            guard let parent else {
                throw TestCodeGeneratorError.missingArgument(
                    tool: operation.tool, argument: "id, label, contains_text, or parent_id"
                )
            }
            return "isDescendantOfA(\(identityMatcher(parent)))"
        }
        // `SelectedCountAssertion.expectation` has already refused `index` and `first`.
        return try matcher(operation)
    }
}
