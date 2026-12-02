import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Compose never merges a test tag into a parent that merges its children's semantics (a clickable
/// row, a button), so a tag on such a child exists only in the unmerged tree, where UIAutomator, and
/// so a flow, finds it. The merged tree still holds what the parent shows, such as its children's
/// text. A tagged node is looked for in both trees: the merged node when there is one, otherwise the
/// unmerged one. Steps without a tag stay in the merged tree.
final class ComposeMergedTreeCodegenTests: XCTestCase {
    private func generate(_ operations: [StudioToolOperation], shared: Bool = false) throws -> String {
        try ComposeEspressoEmitter(useTestCommons: shared).generate(StudioAuthoredTest(
            formatVersion: 1,
            name: "Task Done Marker",
            description: "",
            platform: .android,
            steps: [.init(id: "step-1", instruction: "Check the marker", expected: "It is shown")],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: operations)
        )).source
    }

    private let operations: [StudioToolOperation] = [
        .init(id: "1", tool: "assert_visible", arguments: ["id": "tasks.row.task-024.done"]),
        .init(id: "2", tool: "assert_text", arguments: ["id": "tasks.row.task-024", "value": "Buy milk"]),
        .init(id: "3", tool: "assert_not_visible", arguments: ["id": "tasks.spinner"]),
        .init(id: "4", tool: "tap_element", arguments: ["label": "Done"])
    ]

    func testATaggedNodeIsLookedForInBothTrees() throws {
        let source = try generate(operations)
        let done = #"hasTestTag("tasks.row.task-024.done")"#

        XCTAssertTrue(source.contains(
            "composeTestRule.onAllNodes(\(done)).fetchSemanticsNodes().isNotEmpty() || "
                + "composeTestRule.onAllNodes(\(done), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()"
        ), source)
        XCTAssertTrue(source.contains(
            "composeTestRule.onNode(\(done), useUnmergedTree = "
                + "composeTestRule.onAllNodes(\(done)).fetchSemanticsNodes().isEmpty()).assertIsDisplayed()"
        ), source)
        let spinner = #"hasTestTag("tasks.spinner")"#
        XCTAssertTrue(source.contains(
            "composeTestRule.onAllNodes(\(spinner)).fetchSemanticsNodes().isEmpty() && "
                + "composeTestRule.onAllNodes(\(spinner), useUnmergedTree = true).fetchSemanticsNodes().isEmpty()"
        ), source)
    }

    /// A row's text is merged in from its children, so a text check on a tagged merging parent reads
    /// the merged node, as before; only a node the merged tree lacks is read unmerged.
    func testATextCheckOnATaggedParentPrefersTheMergedNode() throws {
        let source = try generate(operations)
        let row = #"hasTestTag("tasks.row.task-024")"#

        XCTAssertTrue(source.contains(
            "composeTestRule.onNode(\(row), useUnmergedTree = "
                + "composeTestRule.onAllNodes(\(row)).fetchSemanticsNodes().isEmpty()).assertTextEquals(\"Buy milk\")"
        ), source)
    }

    func testAStepWithoutATagStaysInTheMergedTree() throws {
        let source = try generate(operations)
        let done = #"(hasText("Done") or hasContentDescription("Done"))"#

        XCTAssertTrue(source.contains("composeTestRule.onNode(\(done)).assertIsDisplayed().performClick()"), source)
        XCTAssertFalse(source.contains("\(done), useUnmergedTree"), source)
    }

    func testBothFormsCompile() throws {
        try CompileVerification.verifyKotlinCompiles(generate(operations))
        try CompileVerification.verifyKotlinCompiles(generate(operations, shared: true))
    }
}
