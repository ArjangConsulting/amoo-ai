// swiftlint:disable multiline_arguments
import AmooCore
@testable import AmooTools
import XCTest

/// Compose reports `selected = true` on an element that is not a tab as checkable and checked with the
/// state description "Selected", and leaves its selected flag false. Live assertions read it as a
/// generated Compose `Selected` / `isOn()` check does.
final class ComposeSelectionTests: XCTestCase {
    private func run(
        _ tool: String,
        expected: String,
        checked: Bool,
        state: String?,
        mark: String? = nil,
        platform: Platform = .android
    ) async -> ToolResult {
        let element = ElementInfo(
            id: "filter.favorites", label: "Favorites", type: .button, isSelected: false,
            semantics: .init(
                attributes: mark.map { ["composeSelection": $0] } ?? [:],
                isCheckable: true, isChecked: checked, stateDescription: state
            )
        )
        let driver = NavigationMockDriver(elements: [element])
        return await DriverToolExecutor(driver: driver, defaultPlatform: platform).execute(
            toolName: tool, arguments: ["id": "filter.favorites", "expected": expected, "timeout_ms": "20"]
        )
    }

    private func fields(_ result: ToolResult) -> [String: Value] {
        result.structuredContent?.objectValue ?? [:]
    }

    func testASelectedComposeElementPassesAssertSelected() async {
        let result = await run("assert_selected", expected: "true", checked: true, state: "Selected")
        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(fields(result)["decided_by"], .string("checked_with_selection_state"))
    }

    func testAnUnselectedComposeElementPassesAssertSelectedFalse() async {
        let result = await run("assert_selected", expected: "false", checked: false, state: "Not selected")
        XCTAssertFalse(result.isError, result.content)
        let mismatch = await run("assert_selected", expected: "true", checked: false, state: "Not selected")
        XCTAssertTrue(mismatch.isError)
        XCTAssertEqual(fields(mismatch)["decided_by"], .string("checked_with_selection_state"))
    }

    /// A switch is checked, not selected: its checked flag never answers assert_selected.
    func testAToggleIsNotReadAsSelected() async {
        let result = await run("assert_selected", expected: "true", checked: true, state: "On")
        XCTAssertTrue(result.isError, result.content)
        XCTAssertEqual(fields(result)["decided_by"], .string("selected"))
        let checked = await run("assert_checked", expected: "true", checked: true, state: "On")
        XCTAssertFalse(checked.isError, checked.content)
    }

    func testAssertCheckedOnAComposeSelectableFailsAsTheGeneratedTestDoes() async {
        for expected in ["true", "false"] {
            let result = await run("assert_checked", expected: expected, checked: true, state: "Selected")
            XCTAssertTrue(result.isError, result.content)
            XCTAssertEqual(fields(result)["failure_kind"], .string("checked_reports_selection"))
            XCTAssertTrue(result.content.contains("assert_selected"), result.content)
        }
    }

    /// The companion marks Compose's selection state in the device's or the app's language, so the
    /// description's own words do not matter.
    func testTheCompanionsMarkRecognisesAnyLanguage() async {
        for (state, mark) in [("Ausgewählt", "selected"), ("選択済み", "selected"), ("انتخاب شد", "selected")] {
            let result = await run("assert_selected", expected: "true", checked: true, state: state, mark: mark)
            XCTAssertFalse(result.isError, "\(state): \(result.content)")
            XCTAssertEqual(fields(result)["decided_by"], .string("checked_with_selection_state"))
            let checked = await run("assert_checked", expected: "true", checked: true, state: state, mark: mark)
            XCTAssertEqual(fields(checked)["failure_kind"], .string("checked_reports_selection"), state)
        }
        let unselected = await run(
            "assert_selected", expected: "false", checked: false, state: "Nicht ausgewählt", mark: "not_selected"
        )
        XCTAssertFalse(unselected.isError, unselected.content)
    }

    /// Without the mark, a description in another language is not taken for Compose's selection state.
    func testAnUnmarkedForeignDescriptionIsReadByTheFlags() async {
        let result = await run("assert_checked", expected: "true", checked: true, state: "Ausgewählt")
        XCTAssertFalse(result.isError, result.content)
    }

    func testOnIOSTheFlagsAreReadAsTheyAre() async {
        let result = await run("assert_selected", expected: "true", checked: true, state: "Selected", platform: .ios)
        XCTAssertTrue(result.isError, result.content)
        XCTAssertEqual(fields(result)["decided_by"], .string("selected"))
    }
}

// swiftlint:enable multiline_arguments
