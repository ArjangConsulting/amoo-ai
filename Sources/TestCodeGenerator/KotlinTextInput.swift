import StudioProtocol

/// The field a generated Espresso or Compose `set_text` writes to, resolved the way the live tool
/// resolves it (`DriverToolExecutor.resolveTextInput`): when a selector with no recorded pick matches
/// several elements of which exactly one is a text input, the input is the target; any other multiple
/// match stays strict. A text input is an `EditText` view, or a Compose node that takes text
/// (`hasSetTextAction()`). The wait before it still waits for the plain selector, so the count is taken
/// on the screen the step acts on.
enum KotlinTextInput {
    /// `textInput(<matcher>)` for an unpicked selector, else the matcher unchanged.
    static func espresso(_ matcher: String, _ operation: StudioToolOperation) throws -> String {
        try XCUITestEmitter.elementPick(operation) == nil ? "textInput(\(matcher))" : matcher
    }

    /// The imports `textInput` needs beyond what each mode already imports.
    static func espressoImports(body: String, shared: Bool) -> [String] {
        guard body.contains("onView(textInput(") else { return [] }
        let always = [
            "import android.widget.EditText",
            "import androidx.test.espresso.matcher.ViewMatchers.isAssignableFrom"
        ] + (body.contains("allOf(") && !shared ? [] : ["import org.hamcrest.Matchers.allOf"])
        guard shared else { return always }
        return always + [
            "import android.view.View",
            "import androidx.test.espresso.UiController",
            "import androidx.test.espresso.ViewAction",
            "import androidx.test.espresso.util.TreeIterables",
            "import org.hamcrest.Matcher"
        ]
    }

    static let espressoHelper = """
        // The view set_text writes to: the matcher's one view, or among several the one EditText.
        private fun textInput(matcher: Matcher<View>): Matcher<View> {
            var matches = 0
            var inputs = 0
            onView(isRoot()).perform(object : ViewAction {
                override fun getConstraints(): Matcher<View> = isRoot()

                override fun getDescription(): String = "count the views matching $matcher"

                override fun perform(uiController: UiController, root: View) {
                    for (view in TreeIterables.breadthFirstViewTraversal(root)) {
                        if (matcher.matches(view)) {
                            matches++
                            if (view is EditText) inputs++
                        }
                    }
                }
            })
            return if (matches > 1 && inputs == 1) allOf(matcher, isAssignableFrom(EditText::class.java)) else matcher
        }
    """

    /// `target` with its `onNode` replaced by `textInputNode` for an unpicked selector.
    static func composeTarget(
        _ target: (wait: String, node: String),
        _ operation: StudioToolOperation
    ) throws -> (wait: String, node: String) {
        let prefix = "composeTestRule.onNode("
        guard try XCUITestEmitter.elementPick(operation) == nil, target.node.hasPrefix(prefix) else { return target }
        return (target.wait, "textInputNode(" + target.node.dropFirst(prefix.count))
    }

    /// The Compose helper at member indentation, for a body that calls it.
    static func composeHelper(body: String) -> String {
        guard body.contains("textInputNode(") else { return "" }
        return """
            // The node set_text writes to: the matcher's one node, or among several the one that takes text.
            private fun textInputNode(
                matcher: SemanticsMatcher,
                useUnmergedTree: Boolean = false
            ): SemanticsNodeInteraction {
                val inputs = matcher and hasSetTextAction()
                fun count(of: SemanticsMatcher) =
                    composeTestRule.onAllNodes(of, useUnmergedTree).fetchSemanticsNodes().size
                val oneInput = count(matcher) > 1 && count(inputs) == 1
                return composeTestRule.onNode(if (oneInput) inputs else matcher, useUnmergedTree)
            }

        """
    }

    /// The imports `textInputNode` needs that `existing` does not already hold.
    static func composeImports(body: String, existing: String) -> [String] {
        guard body.contains("textInputNode(") else { return [] }
        return [
            "import androidx.compose.ui.test.SemanticsMatcher",
            "import androidx.compose.ui.test.SemanticsNodeInteraction",
            "import androidx.compose.ui.test.hasSetTextAction"
        ].filter { !existing.contains($0 + "\n") }
    }
}

extension EspressoEmitter {
    /// The standalone imports the body's keyboard and text-input calls need.
    static func optionalStandaloneImports(_ body: String) -> String {
        (KeyboardDismissal.kotlinImports(body: body) + KotlinTextInput.espressoImports(body: body, shared: false))
            .map { "\n" + $0 }
            .joined()
    }
}
