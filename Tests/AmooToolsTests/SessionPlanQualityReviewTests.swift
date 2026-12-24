// swiftlint:disable multiline_arguments
import Foundation
import SessionCompiler
import StudioProtocol
import TestCodeGenerator
import TestSession
import XCTest

final class SessionPlanQualityReviewTests: XCTestCase {
    func testWarnsAboutUnverifiedCleanup() {
        let warnings = SessionPlanQualityReview.warnings(for: [action("tap_element", ["label": "Sign out"])])
        XCTAssertEqual(warnings.map(\.reason).filter { $0.contains("cleanup") }.count, 1)
    }

    /// A label the context maps through `labelExpressions` is the project's localized lookup.
    func testVisibleCopyLeavesIdsAndMappedLabelsAlone() {
        let operations = [
            StudioToolOperation(id: "step-0", tool: "tap_element", arguments: ["label": "Sign out"]),
            StudioToolOperation(id: "step-1", tool: "tap_element", arguments: ["label": "Save"]),
            StudioToolOperation(id: "step-2", tool: "drag", arguments: ["id": "row", "to_label": "Trash"]),
            StudioToolOperation(id: "step-3", tool: "tap_element", arguments: ["id": "done"]),
            StudioToolOperation(id: "step-4", tool: "assert_visible", arguments: ["label": "Saved"])
        ]
        let warnings = SessionPlanQualityReview.visibleCopyWarnings(
            for: operations,
            labelExpressions: ["Sign out": "L10n.signOut"]
        )
        XCTAssertEqual(warnings.map(\.actionIndex), [1, 2])
    }

    func testWarnsWhenAbsentTargetWasNeverEstablished() {
        let warnings = SessionPlanQualityReview.warnings(for: [action("assert_absent", ["id": "app.row"])])
        XCTAssertEqual(warnings.count, 1)
    }

    func testVerifiedIdentifierBasedTransitionHasNoWarnings() {
        let warnings = SessionPlanQualityReview.warnings(for: [
            action("assert_visible", ["id": "app.row"]),
            action("tap_element", ["element_id": "app.delete"]),
            action("assert_absent", ["id": "app.row"])
        ])
        XCTAssertTrue(warnings.isEmpty)
    }

    // MARK: - expect_absent on an element never shown

    private func absenceWarnings(_ actions: [SessionAction]) -> [StudioPlanWarning] {
        SessionPlanQualityReview.warnings(for: actions).filter { $0.reason.hasPrefix("expect_absent names") }
    }

    private var closing: SessionAction {
        action("tap_element", ["id": "sheet.done", "expect_id": "sheet.title", "expect_absent": "true"])
    }

    func testWarnsWhenATapExpectsAnElementNeverShownToGo() throws {
        let warnings = absenceWarnings([action("assert_visible", ["id": "home.title"]), closing])
        XCTAssertEqual(warnings.count, 1)
        let warning = try XCTUnwrap(warnings.first)
        XCTAssertEqual(warning.kind, .approximate)
        XCTAssertEqual(warning.category?.rawValue, "expect_absent_never_shown")
        XCTAssertEqual(warning.actionIndex, 1)
        XCTAssertEqual(warning.toolName, "tap_element")
        XCTAssertEqual(warning.selector, "id=sheet.title")
        XCTAssertTrue(warning.reason.contains("already_satisfied"), warning.reason)
    }

    func testAnElementAnEarlierStepShowedIsExpectedToGoQuietly() {
        let earlier = [
            action("assert_visible", ["id": "sheet.title"]),
            action("assert_value", ["id": "sheet.title", "expected": "Filters"]),
            action("tap_element", ["id": "sheet.title"]),
            action("tap_element", ["id": "home.filter", "expect_id": "sheet.title"]),
            SessionAction(
                timestamp: Date(), toolName: "find_elements", arguments: [:], result: "ok", isError: false,
                intent: .diagnostic,
                observedElements: [RecordedElement(id: "sheet.title", label: nil, frame: nil, hitPoint: nil)]
            )
        ]
        for step in earlier {
            XCTAssertEqual(absenceWarnings([step, closing]), [], step.toolName)
        }
        let itself = action("tap_element", ["id": "banner", "expect_id": "banner", "expect_absent": "true"])
        XCTAssertEqual(absenceWarnings([itself]), [], "the tap needs its own target on screen")
    }

    func testAnElementAlreadyGoneIsNoLongerShown() {
        let shown = action("assert_visible", ["id": "sheet.title"])
        XCTAssertEqual(absenceWarnings([shown, closing, closing]).map(\.actionIndex), [2])
        XCTAssertEqual(
            absenceWarnings([shown, action("assert_absent", ["id": "sheet.title"]), closing]).map(\.actionIndex), [2]
        )
        XCTAssertEqual(absenceWarnings([action("find_elements", ["id": "sheet.title"]), closing]).count, 1)
    }

    private func closing(_ expected: [String: String]) -> SessionAction {
        let expectation = Dictionary(uniqueKeysWithValues: expected.map { ("expect_\($0.key)", $0.value) })
        return action("tap_element", ["id": "sheet.done", "expect_absent": "true"].merging(expectation) { $1 })
    }

    /// Every way a step names an element counts, whichever one the expectation uses.
    func testAnElementIsShownUnderEachNameAStepGaveIt() {
        let both = action("assert_visible", ["id": "sheet.title", "label": "Filter results"])
        for expected in [
            ["id": "sheet.title"], ["label": "Filter results"], ["contains_text": "Filter"],
            ["id": "sheet.title", "label": "Filter results"], ["id": "sheet.title", "contains_text": "results"]
        ] {
            XCTAssertEqual(absenceWarnings([both, closing(expected)]), [], "\(expected)")
        }
        for expected in [
            ["label": "Filter"], ["contains_text": "Sort"], ["id": "sheet.title", "label": "Sort results"]
        ] {
            XCTAssertEqual(absenceWarnings([both, closing(expected)]).count, 1, "\(expected)")
        }
        let part = action("assert_visible", ["contains_text": "Filter results"])
        XCTAssertEqual(absenceWarnings([part, closing(["contains_text": "Filter"])]), [])
        XCTAssertEqual(absenceWarnings([part, closing(["contains_text": "Filter results for milk"])]).count, 1)

        let scoped = action("tap_element", ["label": "Apply", "parent_id": "sheet"])
        XCTAssertEqual(absenceWarnings([scoped, closing(["id": "sheet"])]), [])
        let drag = action("drag", ["id": "card", "to_id": "column.done"])
        XCTAssertEqual(absenceWarnings([drag, closing(["id": "column.done"])]), [])
    }

    /// One element known by two names is gone under both.
    func testAnElementGoneUnderOneNameIsGoneUnderTheOther() {
        let both = action("assert_visible", ["id": "sheet.title", "label": "Filters"])
        let gone = action("assert_absent", ["id": "sheet.title"])
        XCTAssertEqual(absenceWarnings([both, gone, closing(["label": "Filters"])]).count, 1)
        let goneFromTheRow = action("assert_absent", ["id": "sheet.title", "parent_id": "row"])
        XCTAssertEqual(absenceWarnings([both, goneFromTheRow, closing(["label": "Filters"])]), [])
    }

    func testALaunchOrATerminationClearsWhatWasShown() {
        let shown = action("assert_visible", ["id": "sheet.title"])
        for tool in ["device_launch_app", "device_terminate_app"] {
            let restart = action(tool, ["app_id": "com.example.app"])
            XCTAssertEqual(absenceWarnings([shown, restart, closing]).map(\.actionIndex), [2], tool)
            XCTAssertEqual(absenceWarnings([restart, shown, closing]), [], tool)
        }
    }

    /// The warning never touches the check: it reaches the plan as the absence the flow authored.
    func testTheAbsenceCheckStaysInThePlan() throws {
        let now = Date()
        let report = SessionReport(
            sessionID: "session", appID: "com.example.app", deviceID: "device", platform: "ios",
            startedAt: now, endedAt: now, durationSeconds: 1, actionCount: 1, errorCount: 0,
            isActive: false, actions: [closing]
        )
        let plan = try XCTUnwrap(
            SessionPlanCompiler.compile(report: report, testName: "Sheet", testDescription: nil).studioTest.compiledPlan
        )
        XCTAssertEqual(plan.toolOperations?.map(\.tool), ["tap_element", "assert_not_visible"])
        XCTAssertEqual((plan.warnings ?? []).filter { $0.reason.hasPrefix("expect_absent names") }.count, 1)
        XCTAssertEqual(plan.excludedWarnings, [])
    }

    /// Teams gate on the plan's visible-copy warnings, so the plan flags every step that
    /// `generate test` later counts as finding its element by text: a scroll to a heading, a swipe on
    /// a row and a filled field as well as a tap.
    func testThePlanFlagsEveryStepGenerateTestCountsAsFoundByText() throws {
        let now = Date()
        let actions = [
            action("tap_element", ["label": "Languages"]),
            action("scroll_to_element", ["label": "Section heading", "direction": "down"]),
            action("swipe_in_direction", ["element_label": "Row", "direction": "left"]),
            action("fill_field", ["contains_text": "Email", "value": "user@example.com"]),
            action("tap_element", ["id": "settings.save"]),
            action("assert_visible", ["id": "settings.title"])
        ]
        let report = SessionReport(
            sessionID: "session", appID: "com.example.app", deviceID: "device", platform: "android",
            startedAt: now, endedAt: now, durationSeconds: 1, actionCount: actions.count, errorCount: 0,
            isActive: false, actions: actions
        )
        let test = try SessionPlanCompiler.compile(report: report, testName: "Languages", testDescription: nil)
            .studioTest
        let flagged = (test.compiledPlan?.warnings ?? []).filter { $0.reason.hasPrefix("Visible-copy") }
        XCTAssertEqual(flagged.map(\.actionIndex), [0, 1, 2, 3])
        let generated = try XCTUnwrap(StableSelectorWarning.warning(for: test))
        XCTAssertTrue(generated.contains("\(flagged.count) step(s)"), generated)
    }

    private func action(_ tool: String, _ arguments: [String: String]) -> SessionAction {
        SessionAction(timestamp: Date(), toolName: tool, arguments: arguments, result: "ok", isError: false)
    }
}

// swiftlint:enable multiline_arguments
