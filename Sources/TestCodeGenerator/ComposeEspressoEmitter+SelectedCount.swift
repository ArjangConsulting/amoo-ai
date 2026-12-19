import StudioProtocol

/// `assert_selected_count` in a Compose test: a wait for the first candidate, then a wait for exactly
/// `expected` selected candidates.
///
/// The count reads `SemanticsProperties.Selected`, as the generated `assert_selected` does, in the tree
/// a tagged step uses: the merged one when it holds the candidates, otherwise the unmerged one
/// (`inUnmergedTreeOnly`). The candidate wait comes first so that choice is made on a screen that
/// shows them. With KotlinTestCommons (0.5.0 or later) the count is the library's
/// `assertSelectedCount`; otherwise a helper with the same semantics is pasted into the test. Either
/// way no candidates never passes, even when `expected` is 0.
extension ComposeEspressoEmitter {
    static func selectedCountStatement(for operation: StudioToolOperation, shared: Bool) throws -> String {
        let expected = try SelectedCountAssertion.expectation(operation)
        let matcher = try candidatesMatcher(operation)
        let timeout = try timeoutMilliseconds(for: operation)
        let tagged = isTagged(operation)
        let wait = waitForNodePresent(matcher, timeout: timeout, tagged: tagged)
        let tree = tagged ? ", useUnmergedTree = inUnmergedTreeOnly(\(matcher))" : ""
        let count = shared
            ? "composeTestRule.assertSelectedCount(\(matcher), expected = \(expected),"
            + " timeout = \(timeout).milliseconds\(tree))"
            : "assertSelectedCount(\(matcher), expected = \(expected), timeoutMillis = \(timeout)L\(tree))"
        return "\(wait)\n\(indent)\(count)"
    }

    /// Every node the count reads: each given field of `id`, `label` and `contains_text` must match,
    /// below the `parent_id` node when one is given, and `parent_id` alone means every node below it.
    static func candidatesMatcher(_ operation: StudioToolOperation) throws -> String {
        if operation.hasSelector() {
            return try semanticsMatcher(operation)
        }
        guard let parent = operation.arguments["parent_id"], !parent.isEmpty else {
            throw TestCodeGeneratorError.missingArgument(
                tool: operation.tool, argument: "id, label, contains_text, or parent_id"
            )
        }
        return "hasAnyAncestor(hasTestTag(\(testTag(parent))))"
    }

    /// The pasted count helper, at member indentation, when a test without KotlinTestCommons calls it.
    static func selectedCountHelper(body: String) -> String {
        body.contains("assertSelectedCount(") ? selectedCountSource + "\n" : ""
    }

    private static let selectedCountSource = """
        // Waits until a node matches candidates and exactly expected of them are selected; no match never passes.
        private fun assertSelectedCount(
            candidates: SemanticsMatcher,
            expected: Int,
            timeoutMillis: Long,
            useUnmergedTree: Boolean = false,
        ) {
            val selected = candidates and SemanticsMatcher.expectValue(SemanticsProperties.Selected, true)

            fun count(of: SemanticsMatcher) = composeTestRule.onAllNodes(of, useUnmergedTree).fetchSemanticsNodes().size

            runCatching {
                composeTestRule.waitUntil(timeoutMillis) { count(candidates) > 0 && count(selected) == expected }
            }
            val found = count(candidates)
            org.junit.Assert.assertTrue(
                "No node matches ${candidates.description} after ${timeoutMillis}ms, so there is nothing to count",
                found > 0,
            )
            org.junit.Assert.assertEquals(
                "Selected nodes among $found matching ${candidates.description} after ${timeoutMillis}ms",
                expected,
                count(selected),
            )
        }

    """
}
