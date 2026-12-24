import StudioProtocol

/// Finding the node a Compose step acts on: the wait before it, and the handle after.
extension ComposeEspressoEmitter {
    /// A `waitUntil` that blocks until at least one node matches, plus the `onNode` handle to act on
    /// afterwards. Mirrors `EspressoEmitter`'s `waitUntilDisplayed` guard so a generated assertion or
    /// interaction tolerates the same load/transition delay the recording session waited out.
    static func guardedNode(
        _ operation: StudioToolOperation,
        idKey: String = "id",
        labelKey: String = "label",
        containsTextKey: String = "contains_text",
        shared: Bool = false
    ) throws -> (wait: String, node: String) {
        let matcher = try semanticsMatcher(
            operation,
            idKey: idKey,
            labelKey: labelKey,
            containsTextKey: containsTextKey
        )
        let timeout = try timeoutMilliseconds(for: operation)
        let tagged = isTagged(operation, idKey: idKey)
        // KotlinTestCommons' wait searches one tree, so a tagged node waits inline across both.
        let wait = shared && !tagged
            ? "\(indent)composeTestRule.waitUntilDisplayed(\(matcher), timeout = \(timeout).milliseconds)"
            : waitForNodePresent(matcher, timeout: timeout, tagged: tagged)
        let pick = try XCUITestEmitter.elementPick(operation)?.position
        let node = ComposeNodeHelpers.node(matcher, tagged: tagged, pick: pick)
        return (wait, ExpectationMerging.needsVisible(operation) ? "\(node).assertIsDisplayed()" : node)
    }

    /// A check of a node's state: the presence `wait`, a wait until `assertion` holds, then `assertion`
    /// itself, whose failure says what the node was instead. The wait's own timeout names only the time
    /// that passed, so it is caught and the assertion fails the test.
    static func stateCheck(
        _ assertion: String,
        after wait: String,
        for operation: StudioToolOperation
    ) throws -> String {
        try """
        \(wait)
        \(indent)try {
        \(indent)    composeTestRule.waitUntil(timeoutMillis = \(timeoutMilliseconds(for: operation))L) {
        \(indent)        runCatching { \(assertion) }.isSuccess
        \(indent)    }
        \(indent)} catch (expected: ComposeTimeoutException) {
        \(indent)    // The assertion below says what the state was instead.
        \(indent)}
        \(indent)\(assertion)
        """
    }

    /// Whether the step names its node by a test tag, its own or its parent's. Compose never merges a
    /// tag into the parent that merges its children's semantics (a clickable row, a button), so a tag
    /// on such a child exists only in the unmerged tree, where UIAutomator finds it too. The merged
    /// tree still holds what a merging parent shows (its children's text), so a tagged node is looked
    /// for in both: the merged node when there is one, otherwise the unmerged one.
    static func isTagged(_ operation: StudioToolOperation, idKey: String = "id") -> Bool {
        operation.arguments[idKey] != nil || !(operation.arguments["parent_id"] ?? "").isEmpty
    }

    static func waitForNodePresent(_ matcher: String, timeout: Int64, tagged: Bool = false) -> String {
        guard tagged else {
            return "\(indent)composeTestRule.waitUntil(timeoutMillis = \(timeout)L) { "
                + "composeTestRule.onAllNodes(\(matcher)).fetchSemanticsNodes().isNotEmpty() }"
        }
        // One line, as `KotlinSourceFinishing.withoutRepeatedWaits` reads a wait.
        return "\(indent)composeTestRule.waitUntil(timeoutMillis = \(timeout)L) { anyTaggedNode(\(matcher)) }"
    }

    static func waitForNodeAbsent(
        _ matcher: String,
        timeout: Int64,
        shared: Bool = false,
        tagged: Bool = false
    ) -> String {
        if tagged {
            return "\(indent)composeTestRule.waitUntil(timeoutMillis = \(timeout)L) { noTaggedNode(\(matcher)) }"
        }
        if shared {
            return "\(indent)composeTestRule.waitUntilGone(\(matcher), timeout = \(timeout).milliseconds)"
        }
        return "\(indent)composeTestRule.waitUntil(timeoutMillis = \(timeout)L) { "
            + "composeTestRule.onAllNodes(\(matcher)).fetchSemanticsNodes().isEmpty() }"
    }

    /// Scrolls the axis container to the node `matcher` names, retrying until `budget`'s timeout.
    /// `performScrollToNode` scans the list once and throws when no item matches, and
    /// `scrollContainer` throws while the screen has no scroll node yet, so an item a lazy list
    /// composes only after an async state change (a dialog closing, a list rebuilding) fails a single
    /// attempt. The runtime's `scroll_to_element` retries for the same budget.
    static func retriedScrollToNode(
        _ matcher: String,
        receiver: String,
        vertical: Bool,
        budget: StudioToolOperation
    ) throws -> String {
        let scroll = "\(receiver)scrollContainer(vertical = \(vertical)).performScrollToNode(\(matcher))"
        return try """
        \(indent)composeTestRule.waitUntil(timeoutMillis = \(timeoutMilliseconds(for: budget))L) {
        \(indent)    runCatching { \(scroll) }.isSuccess
        \(indent)}
        """
    }
}
