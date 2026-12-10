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
        let tree = tagged ? ", useUnmergedTree = \(mergedTreeLacks(matcher))" : ""
        // A recorded `index` / `first` picks one of several identical matches, which `onNode` rejects.
        if let pick = try XCUITestEmitter.elementPick(operation) {
            return (wait, "composeTestRule.onAllNodes(\(matcher)\(tree))[\(pick.position)]")
        }
        return (wait, "composeTestRule.onNode(\(matcher)\(tree))")
    }

    /// Whether the step names its node by a test tag, its own or its parent's. Compose never merges a
    /// tag into the parent that merges its children's semantics (a clickable row, a button), so a tag
    /// on such a child exists only in the unmerged tree, where UIAutomator finds it too. The merged
    /// tree still holds what a merging parent shows (its children's text), so a tagged node is looked
    /// for in both: the merged node when there is one, otherwise the unmerged one.
    static func isTagged(_ operation: StudioToolOperation, idKey: String = "id") -> Bool {
        operation.arguments[idKey] != nil || !(operation.arguments["parent_id"] ?? "").isEmpty
    }

    /// Kotlin that is true when the merged tree has no node matching `matcher`, so the unmerged one is
    /// searched instead.
    static func mergedTreeLacks(_ matcher: String) -> String {
        "composeTestRule.onAllNodes(\(matcher)).fetchSemanticsNodes().isEmpty()"
    }

    static func waitForNodePresent(_ matcher: String, timeout: Int64, tagged: Bool = false) -> String {
        guard tagged else {
            return "\(indent)composeTestRule.waitUntil(timeoutMillis = \(timeout)L) { "
                + "composeTestRule.onAllNodes(\(matcher)).fetchSemanticsNodes().isNotEmpty() }"
        }
        // One line, as `KotlinSourceFinishing.withoutRepeatedWaits` reads a wait.
        return "\(indent)composeTestRule.waitUntil(timeoutMillis = \(timeout)L) { "
            + "composeTestRule.onAllNodes(\(matcher)).fetchSemanticsNodes().isNotEmpty() || "
            + "composeTestRule.onAllNodes(\(matcher), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }"
    }

    static func waitForNodeAbsent(
        _ matcher: String,
        timeout: Int64,
        shared: Bool = false,
        tagged: Bool = false
    ) -> String {
        if tagged {
            return "\(indent)composeTestRule.waitUntil(timeoutMillis = \(timeout)L) { "
                + "composeTestRule.onAllNodes(\(matcher)).fetchSemanticsNodes().isEmpty() && "
                + "composeTestRule.onAllNodes(\(matcher), useUnmergedTree = true).fetchSemanticsNodes().isEmpty() }"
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
