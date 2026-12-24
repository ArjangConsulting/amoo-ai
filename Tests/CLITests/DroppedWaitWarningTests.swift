@testable import CLI
import Foundation
import StudioProtocol
import TestCommons
import XCTest

/// A plan drops a flow's `wait` steps. Before an `assert_absent` or an exact request count that changes
/// what the check proves: the flow looks after the pause, the generated test as soon as it can.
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
        let categories = ["wait_before_absence_dropped", "exact_count_wait_dropped"]
        return (test.compiledPlan?.warnings ?? []).filter { categories.contains($0.category?.rawValue ?? "") }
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
        XCTAssertEqual(warning.category?.rawValue, "wait_before_absence_dropped")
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

    // MARK: - Exact request counts

    private func request(_ arguments: String, tool: String = "example.assert_request") -> String {
        #"{ "tool": "\#(tool)", "arguments": { "endpoint": "GET /v1/me", \#(arguments) } }"#
    }

    func testAWaitBeforeAnExactRequestCountIsNamed() throws {
        for count in [0, 2] {
            let test = try plan([launch, tap, wait, request(#""times": \#(count)"#)])
            let warnings = planWarnings(test)
            XCTAssertEqual(warnings.count, 1, "\(warnings)")
            let warning = try XCTUnwrap(warnings.first)
            XCTAssertEqual(warning.kind, .notApplicable)
            XCTAssertEqual(warning.actionIndex, 1)
            XCTAssertEqual(warning.toolName, "example.assert_request")
            XCTAssertEqual(warning.category?.rawValue, "exact_count_wait_dropped")
            XCTAssertTrue(warning.reason.contains("wait at flow step 3 (duration_ms=2000)"), warning.reason)
            XCTAssertTrue(
                warning.reason.contains("example.assert_request at flow step 4 (times=\(count))"), warning.reason
            )
            let printed = try XCTUnwrap(generateWarnings(for: test))
            XCTAssertTrue(printed.contains("warning: \(warning.reason)"), printed)
        }
    }

    func testACountFromAFlowVariableIsRead() throws {
        let test = try plan([launch, tap, wait, request(#""times": "${n}""#)], vars: #"{ "n": "0" }"#)
        XCTAssertEqual(planWarnings(test).count, 1)
    }

    /// One pause serves every check after it, until a step drives the app.
    func testAPauseCountsForEachCheckAfterIt() throws {
        let test = try plan([launch, tap, wait, request(#""times": 1"#), absent, tap, request(#""times": 0"#)])
        XCTAssertEqual(planWarnings(test).map(\.actionIndex), [1, 2])
        XCTAssertEqual(planWarnings(test).map(\.category), [.exactCountWaitDropped, .waitBeforeAbsenceDropped])
    }

    func testRequestStepsWithoutAnExactCountStayQuiet() throws {
        let steps = [
            request(#""method": "GET""#),
            request(#""times": { "min": 1 }"#),
            request(#""times": 2"#, tool: "example.select_variant")
        ]
        for step in steps {
            XCTAssertEqual(try planWarnings(plan([launch, tap, wait, step])), [], step)
        }
        XCTAssertEqual(try planWarnings(plan([launch, tap, request(#""times": 0"#)])), [], "no wait")
    }
}
