import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Focused coverage for semantic-first local-variable naming: label/role priority, opaque-id
/// rejection, punctuation/emoji/localization handling, collisions, and determinism.
final class ElementVariableNamingTests: XCTestCase {
    private func makeTest(operations: [StudioToolOperation]) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Sign In Flow",
            description: "",
            platform: .ios,
            steps: [.init(id: "step-1", instruction: "Sign in", expected: "Home screen appears")],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: operations)
        )
    }

    // MARK: - Semantic variable naming

    func testElementVariableBaseNamesFromLabelAndInferredRoleNotOpaqueID() {
        // accessibility ID with a trailing UUID + a real label → semantic name, never the UUID.
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(
                id: "app.task_list.row.a40fb286-e7ca-42ad-9163-5a316ba856bd",
                label: "Groceries"
            ),
            "groceriesTaskRow"
        )
    }

    func testElementVariableBaseWorkedExamples() {
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(id: "app.tab.tasks", label: "Tasks"),
            "tasksTab"
        )
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(id: "app.task_list.create_button", label: "New Task"),
            "newTaskButton"
        )
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(label: "Delete", elementType: "button"),
            "deleteButton"
        )
        // No label: keep the namespaced ID's meaningful suffix + role (unchanged behaviour).
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(id: "sample.home.feed.sectionTitle.most_loved"),
            "mostLovedSectionTitle"
        )
    }

    /// No label: a last segment that ends in a role word names the element with the words before it,
    /// not with the segment before it (`toolbarButton`).
    func testAnUnderscoreRoleSegmentNamesTheElementWithItsLeadingWords() {
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(id: "app.toolbar.search_button"), "searchButton")
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(id: "app.home.tasks_tab"), "tasksTab")
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(id: "app.settings.dark_mode_toggle"),
            "darkModeToggle"
        )
        // A bare role segment still takes its name from the segment before it.
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(id: "app.toolbar.button"), "toolbarButton")
        // A label still wins, and the path still adds its container.
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(id: "app.toolbar.search_button", label: "Find"),
            "findToolbarButton"
        )
    }

    func testObservedElementTypeSuppliesRoleWhenIdentifierDoesNot() {
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(
                id: "trash",
                label: "Delete",
                elementType: "button"
            ),
            "deleteButton"
        )
    }

    func testElementVariableBaseTreatsUUIDsHashesAndNumericIDsAsNonSemantic() {
        XCTAssertTrue(TestIdentifierNaming.isOpaqueToken("a40fb286-e7ca-42ad-9163-5a316ba856bd"))
        // 24 hex chars
        XCTAssertTrue(TestIdentifierNaming.isOpaqueToken("9f8c2b1a7d6e5f4c3b2a1908"))
        // numeric record id
        XCTAssertTrue(TestIdentifierNaming.isOpaqueToken("1048576"))
        // long mixed blob
        XCTAssertTrue(TestIdentifierNaming.isOpaqueToken("aGVsbG8gd29ybGQgb3BhcXVl"))
        XCTAssertFalse(TestIdentifierNaming.isOpaqueToken("create_button"))
        XCTAssertFalse(TestIdentifierNaming.isOpaqueToken("tasks"))

        // When the trailing segment is opaque, naming falls back to the role only — never the hash.
        let base = TestIdentifierNaming.elementVariableBase(id: "app.task_list.row.a40fb286e7ca42ad")
        XCTAssertFalse(base.lowercased().contains("a40fb286"))
        XCTAssertEqual(base, "taskListRow")
    }

    func testLongDescriptiveIdentifierSegmentIsNotMistakenForAnOpaqueBlob() {
        // 31 chars, has a digit, no separator — but it contains real words, so it is a name.
        XCTAssertFalse(TestIdentifierNaming.isOpaqueToken("recommendationsCarouselV2Section"))
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(id: "home.feed.recommendationsCarouselV2Section"),
            "recommendationsCarouselV2Section"
        )
    }

    func testElementVariableBaseStripsPunctuationEmojiAndCompositeLabelProse() {
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(label: "🧾 Groceries", elementType: "cell"),
            "groceriesCell"
        )
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(label: "Don't Panic!", elementType: "button"),
            "dontPanicButton"
        )
        // Combined SwiftUI label: only the first clause names the element.
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(
                id: "app.task_list.row.a40fb286-e7ca-42ad-9163-5a316ba856bd",
                label: "🧾 Groceries, three items to buy this week, Aisle 5"
            ),
            "groceriesTaskRow"
        )
    }

    func testElementVariableBaseFoldsAccents() {
        // An accented label keeps its words, spelled with the plain letters lint rules accept.
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(label: "Café", elementType: "button"),
            "cafeButton"
        )
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(label: "Recevoir le code", elementType: "button"),
            "recevoirLeCodeButton"
        )
    }

    func testElementVariableBaseFallsBackToElementWhenNothingSemantic() {
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(), "element")
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(label: "🔥🔥"), "element")
        XCTAssertEqual(
            TestIdentifierNaming.elementVariableBase(
                id: "session.a40fb286-e7ca-42ad-9163-5a316ba856bd.9f8c2b1a7d6e5f4c3b2a1908"
            ),
            "element"
        )
    }

    func testElementVariableBaseIsDeterministicAcrossRepeatedCalls() {
        let inputs = (
            id: "app.task_list.row.a40fb286-e7ca-42ad-9163-5a316ba856bd",
            label: "🧾 Groceries, three items to buy this week"
        )
        let names = (0 ..< 25).map { _ in
            TestIdentifierNaming.elementVariableBase(id: inputs.id, label: inputs.label)
        }
        XCTAssertEqual(Set(names), ["groceriesTaskRow"])
    }

    func testXCUITestEmitterNamesElementScopedSwipeFromResolvedLabelNotUUID() throws {
        let test = makeTest(operations: [.init(
            id: "step-3",
            tool: "swipe_in_direction",
            arguments: [
                "direction": "left",
                "element_id": "app.task_list.row.a40fb286-e7ca-42ad-9163-5a316ba856bd",
                "name_hint": "🧾 Groceries, three items to buy this week, Aisle 5"
            ]
        )])

        let result = try XCUITestEmitter().generate(test)

        XCTAssertTrue(result.source.contains("let groceriesTaskRow = app.descendants(matching: .any)["))
        XCTAssertTrue(result.source.contains("groceriesTaskRow.swipeLeft()"))
        // The UUID stays in the selector string (the stable contract) but never in an identifier.
        XCTAssertFalse(result.source.contains("let a40fb286"))
        XCTAssertFalse(result.source.contains("a40fb286E7ca"))
        for line in result.source.split(separator: "\n") where line.contains("let ") && line.contains("Row =") {
            XCTAssertTrue(line.contains("let groceriesTaskRow ="))
        }
    }

    func testXCUITestEmitterAppendsNumericSuffixForDuplicateLabels() throws {
        // Two distinct selectors that both derive `groceries` must get distinct, deterministic names.
        let test = makeTest(operations: [
            .init(id: "s0", tool: "tap_element", arguments: ["label": "Groceries"]),
            .init(id: "s1", tool: "tap_element", arguments: ["contains_text": "Groceries"])
        ])

        let result = try XCUITestEmitter().generate(test)

        XCTAssertTrue(result.source.contains("let groceries ="))
        XCTAssertTrue(result.source.contains("let groceries2 ="))
        XCTAssertFalse(result.source.contains("let groceries3 ="))
    }
}
