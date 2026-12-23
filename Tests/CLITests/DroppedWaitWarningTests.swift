@testable import CLI
import Foundation
import StudioProtocol
import TestCommons
import XCTest

/// A plan drops a flow's `wait` steps. Before an `assert_absent` that changes what the check proves:
/// the flow looks after the pause, the generated test passes as soon as the element is absent.
final class DroppedWaitWarningTests: XCTestCase {
    private let launch = #"{ "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } }"#
    private let tap = #"{ "tool": "tap_element", "arguments": { "id": "save" } }"#
    private let wait = #"{ "tool": "wait", "arguments": { "duration_ms": 2000 } }"#
    private let absent = #"{ "tool": "assert_absent", "arguments": { "id": "error.banner" } }"#
    private let visible = #"{ "tool": "assert_visible", "arguments": { "id": "home.title" } }"#

    private func plan(_ steps: [String], vars: String = "{}") throws -> StudioAuthoredTest {
        let url = try makeScratchDirectory().url.appendingPathComponent("save.amoo.json")
        let json = #"{ "platform": "ios", "vars": \#(vars), "steps": [ \#(steps.joined(separator: ", ")) ] }"#
        try Data(json.utf8).write(to: url)
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(flowPath: url.path))
        XCTAssertEqual(result.exitCode, 0, result.output)
        return try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
    }

    private func planWarnings(_ test: StudioAuthoredTest) -> [StudioPlanWarning] {
        (test.compiledPlan?.warnings ?? []).filter { $0.category?.rawValue == "wait_before_absence_dropped" }
    }

    func testAWaitBeforeAnAbsenceCheckIsNamedInThePlanAndByGenerateTest() throws {
        let test = try plan([launch, tap, wait, absent])
        XCTAssertEqual(test.compiledPlan?.toolOperations?.map(\.tool), ["tap_element", "assert_not_visible"])
        let warnings = planWarnings(test)
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
        let warning = try XCTUnwrap(warnings.first)
        XCTAssertEqual(warning.kind, .notApplicable)
        XCTAssertEqual(warning.actionIndex, 1)
        XCTAssertEqual(warning.toolName, "assert_absent")
        XCTAssertEqual(warning.selector, "id=error.banner")
        XCTAssertTrue(warning.reason.contains("wait at flow step 3 (duration_ms=2000)"), warning.reason)
        XCTAssertTrue(warning.reason.contains("assert_absent at flow step 4 (id=error.banner)"), warning.reason)

        let printed = try XCTUnwrap(generateWarnings(for: test))
        XCTAssertTrue(printed.contains("warning: the wait at flow step 3 (duration_ms=2000)"), printed)
        XCTAssertEqual(test.compiledPlan?.excludedWarnings, [])
    }

    /// Checks, screenshots, idle waits and extension steps leave the app as it was, so the pause still
    /// counts for the absence check after them.
    func testTheWaitCountsAcrossStepsThatDoNotDriveTheApp() throws {
        let test = try plan([
            launch, tap, wait, #"{ "tool": "screenshot" }"#,
            #"{ "tool": "wait_for", "arguments": { "idle": true } }"#,
            #"{ "tool": "example.mark", "arguments": {} }"#, visible,
            #"{ "tool": "wait", "arguments": { "seconds": "${pause}" } }"#, absent
        ], vars: #"{ "pause": "1" }"#)
        let warnings = planWarnings(test)
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
        let reason = try XCTUnwrap(warnings.first?.reason)
        XCTAssertTrue(reason.contains("waits at flow steps 3 (duration_ms=2000), 8 (seconds=1)"), reason)
        XCTAssertTrue(reason.contains("assert_absent at flow step 9"), reason)
    }

    func testOtherWaitsAreDroppedWithoutAWarning() throws {
        XCTAssertEqual(try planWarnings(plan([launch, wait, tap, absent])), [], "a tap follows the wait")
        XCTAssertEqual(try planWarnings(plan([launch, tap, wait, visible])), [], "a presence check waits by itself")
        XCTAssertEqual(try planWarnings(plan([launch, tap, absent, wait])), [], "the wait comes after the check")
        XCTAssertEqual(try planWarnings(plan([wait, launch, absent])), [], "the launch follows the wait")
    }

    func testRepeatedStepsAreNamedOnce() throws {
        let twice = { (step: String) in String(step.dropLast()) + #", "repeat": 2 }"# }
        let warnings = try planWarnings(plan([launch, tap, twice(wait), twice(absent)]))
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
        XCTAssertTrue(
            warnings.first?.reason.contains("flow step 3 (duration_ms=2000, repeat=2)") == true,
            "\(warnings)"
        )
    }
}
