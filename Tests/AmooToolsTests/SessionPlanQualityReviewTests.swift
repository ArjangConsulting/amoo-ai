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
