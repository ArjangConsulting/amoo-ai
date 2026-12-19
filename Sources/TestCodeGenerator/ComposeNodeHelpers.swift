import StudioProtocol

/// The generated Compose helpers that look a node up, so each step passes only its matcher.
///
/// A test tag on a child that a merging parent hides (a clickable row, a button) exists only in the
/// unmerged tree, so a tagged node is the merged one when there is one, otherwise the unmerged one.
/// Writing that choice into every step repeated the matcher inline and ran lines past 200 characters;
/// `taggedNode(M)` / `taggedNodes(M)` make it once, and `anyTaggedNode(M)` / `noTaggedNode(M)` wait on both
/// trees. `textInputNode(M)` is `set_text`'s target, resolved
/// as the live tool does (`KotlinTextInput`). Each helper is emitted only when the body calls it.
enum ComposeNodeHelpers {
    /// The handle for `matcher`: `taggedNode` / `taggedNodes` for a tagged node, else the rule's own
    /// lookup. `pick` is a recorded `index` / `first` position, which `onNode` would reject.
    static func node(_ matcher: String, tagged: Bool, pick: Int?) -> String {
        switch (tagged, pick) {
        case let (true, .some(position)): "taggedNodes(\(matcher))[\(position)]"
        case (true, nil): "taggedNode(\(matcher))"
        case let (false, .some(position)): "composeTestRule.onAllNodes(\(matcher))[\(position)]"
        case (false, nil): "composeTestRule.onNode(\(matcher))"
        }
    }

    /// `target` acting on `set_text`'s text input, for an unpicked selector. With KotlinTestCommons
    /// (0.4.0 or later) it is the library's `onTextInputNode`, given the tree the pasted helper would
    /// pick: the unmerged one for a test tag only a merging parent hides.
    static func textInput(
        _ target: (wait: String, node: String),
        _ operation: StudioToolOperation,
        shared: Bool = false
    ) throws -> (wait: String, node: String) {
        guard try XCUITestEmitter.elementPick(operation) == nil,
              let prefix = singleNodeCalls.first(where: target.node.hasPrefix)
        else { return target }
        let arguments = target.node.dropFirst(prefix.count)
        guard shared, arguments.hasSuffix(")") else {
            return (target.wait, "textInputNode(" + arguments)
        }
        let matcher = arguments.dropLast()
        let tree = prefix == "taggedNode(" ? ", useUnmergedTree = inUnmergedTreeOnly(\(matcher))" : ""
        return (target.wait, "composeTestRule.onTextInputNode(\(matcher)\(tree))")
    }

    /// The calls that name one node by its matcher alone.
    static let singleNodeCalls = ["composeTestRule.onNode(", "taggedNode(", "textInputNode("]

    /// The helpers `body` calls, at member indentation, each followed by a blank line.
    static func source(body: String) -> String {
        let tagged = body.contains("taggedNode(")
        let many = body.contains("taggedNodes(")
        let input = body.contains("textInputNode(")
        let none = body.contains("noTaggedNode(")
        return [
            body.contains("anyTaggedNode(") || none ? anyTaggedNode : nil,
            none ? noTaggedNode : nil,
            tagged || many || input || body.contains("inUnmergedTreeOnly(") ? unmergedOnly : nil,
            tagged ? taggedNode : nil,
            many ? taggedNodes : nil,
            input ? textInputNode : nil
        ]
        .compactMap(\.self)
        .map { $0 + "\n" }
        .joined()
    }

    /// The imports those helpers need that `existing` does not already hold.
    static func imports(body: String, existing: String) -> [String] {
        let many = body.contains("taggedNodes(")
        let any = many || ["taggedNode(", "textInputNode(", "anyTaggedNode(", "noTaggedNode(", "inUnmergedTreeOnly("]
            .contains(where: body.contains)
        guard any else { return [] }
        return [
            "import androidx.compose.ui.test.SemanticsMatcher",
            ["taggedNode(", "taggedNodes(", "textInputNode("].contains(where: body.contains)
                ? "import androidx.compose.ui.test.SemanticsNodeInteraction" : nil,
            many ? "import androidx.compose.ui.test.SemanticsNodeInteractionCollection" : nil,
            body.contains("textInputNode(") ? "import androidx.compose.ui.test.hasSetTextAction" : nil
        ]
        .compactMap(\.self)
        .filter { !existing.contains($0 + "\n") }
    }

    private static let anyTaggedNode = """
        // Whether either tree holds a node matching a test tag; see inUnmergedTreeOnly.
        private fun anyTaggedNode(matcher: SemanticsMatcher): Boolean =
            composeTestRule.onAllNodes(matcher).fetchSemanticsNodes().isNotEmpty() ||
                composeTestRule.onAllNodes(matcher, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    """

    private static let noTaggedNode = """
        private fun noTaggedNode(matcher: SemanticsMatcher): Boolean = !anyTaggedNode(matcher)

    """

    private static let unmergedOnly = """
        // A test tag on a child that a merging parent hides exists only in the unmerged tree.
        private fun inUnmergedTreeOnly(matcher: SemanticsMatcher): Boolean =
            composeTestRule.onAllNodes(matcher).fetchSemanticsNodes().isEmpty()

    """

    private static let taggedNode = """
        private fun taggedNode(matcher: SemanticsMatcher): SemanticsNodeInteraction =
            composeTestRule.onNode(matcher, useUnmergedTree = inUnmergedTreeOnly(matcher))

    """

    private static let taggedNodes = """
        private fun taggedNodes(matcher: SemanticsMatcher): SemanticsNodeInteractionCollection =
            composeTestRule.onAllNodes(matcher, useUnmergedTree = inUnmergedTreeOnly(matcher))

    """

    private static let textInputNode = """
        // The node set_text writes to: the matcher's one node, or among several the one that takes text.
        private fun textInputNode(matcher: SemanticsMatcher): SemanticsNodeInteraction {
            val unmerged = inUnmergedTreeOnly(matcher)
            val inputs = matcher and hasSetTextAction()

            fun count(of: SemanticsMatcher) =
                composeTestRule.onAllNodes(of, useUnmergedTree = unmerged).fetchSemanticsNodes().size

            val oneInput = count(matcher) > 1 && count(inputs) == 1
            return composeTestRule.onNode(if (oneInput) inputs else matcher, useUnmergedTree = unmerged)
        }

    """
}

extension ComposeEspressoEmitter {
    /// The shared-library imports for the helpers the generated body actually calls.
    static func sharedImports(body: String) -> [String] {
        [
            "assertSelectedCount", "scrollByViewport", "scrollContainer", "waitUntilDisplayed", "waitUntilGone",
            "onTextInputNode"
        ]
        .filter { body.contains("\($0)(") }
        .map { "import io.github.maniramezan.testcommons.compose.\($0)" }
        // KotlinTestCommons takes its wait budgets as a Duration.
        + (body.contains(".milliseconds)") || body.contains(".milliseconds,")
            ? ["import kotlin.time.Duration.Companion.milliseconds"] : [])
    }
}
