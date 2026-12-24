@testable import CLI
import Foundation
import StudioProtocol
import TestCodeGenerator
import XCTest

/// `amoo flow` reports an optional step's failure and goes on. The plan carries the flag, so the generated
/// test does the same.
final class GenerateOptionalStepTests: XCTestCase {
    private let launch = #"{ "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } }"#

    private func plan(_ steps: [String], platform: String = "ios") throws -> StudioAuthoredTest {
        let url = try makeScratchDirectory().url.appendingPathComponent("promo.amoo.json")
        let json = #"{ "platform": "\#(platform)", "steps": [ \#(steps.joined(separator: ", ")) ] }"#
        try Data(json.utf8).write(to: url)
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(flowPath: url.path))
        XCTAssertEqual(result.exitCode, 0, result.output)
        return try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
    }

    private func optional(_ tool: String, _ arguments: String = "{}") -> String {
        #"{ "tool": "\#(tool)", "optional": true, "arguments": \#(arguments) }"#
    }

    private func optionalWarnings(_ test: StudioAuthoredTest) -> [StudioPlanWarning] {
        (test.compiledPlan?.warnings ?? []).filter { $0.reason.hasPrefix("optional in the flow") }
    }

    func testThePlanAndTheGeneratedTestKeepTheFlagAndTheStatedTimeout() throws {
        let test = try plan([
            launch,
            optional("tap_element", #"{ "id": "promo.close", "timeout_ms": 3000 }"#),
            optional("wait_for", #"{ "id": "tooltip", "timeout_ms": 1500 }"#),
            #"{ "tool": "tap_element", "arguments": { "id": "home.tab" } }"#
        ])
        let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(operations.map(\.tool), ["tap_element", "assert_visible", "tap_element"])
        XCTAssertEqual(operations.map(\.optional), [true, true, nil])
        XCTAssertEqual(optionalWarnings(test), [])
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains("toEqual: true, timeout: 3.0) else { return }"), source)
        XCTAssertTrue(source.contains("timeout: 1.5)"), source)
        XCTAssertTrue(source.contains("\n        waitForHittability(homeTab"), source)
    }

    func testATapsExpectationIsOptionalWithIt() throws {
        let test = try plan([
            launch, optional("tap_element", #"{ "id": "filter.open", "expect_id": "filter.panel" }"#)
        ])
        XCTAssertEqual(test.compiledPlan?.toolOperations?.map(\.tool), ["tap_element", "assert_visible"])
        XCTAssertEqual(test.compiledPlan?.toolOperations?.map(\.optional), [true, true])
    }

    /// The test cannot run without its app.
    func testAnOptionalFirstLaunchIsRequiredAndSaysSo() throws {
        let test = try plan([
            optional("device_launch_app", #"{ "app_id": "com.example.app" }"#),
            #"{ "tool": "tap_element", "arguments": { "id": "home.tab" } }"#
        ])
        let warnings = optionalWarnings(test)
        XCTAssertEqual(warnings.map(\.kind), [.approximate])
        XCTAssertEqual(warnings.first?.toolName, "device_launch_app")
    }

    /// A terminate and a launch are one relaunch, which is optional only when both of them are.
    func testARelaunchIsOptionalOnlyWhenBothItsStepsAre() throws {
        let tap = #"{ "tool": "tap_element", "arguments": { "id": "home.tab" } }"#
        let app = #"{ "app_id": "com.example.app" }"#
        let stop = #"{ "tool": "device_terminate_app", "arguments": \#(app) }"#
        for platform in ["ios", "android"] {
            let half = try plan([launch, tap, stop, optional("device_launch_app", app), tap], platform: platform)
            let relaunch = try XCTUnwrap(
                half.compiledPlan?.toolOperations?.first { $0.tool == "relaunch_application" }
            )
            XCTAssertNil(relaunch.optional)
            XCTAssertEqual(optionalWarnings(half).map(\.kind), [.approximate])
            XCTAssertEqual(optionalWarnings(half).first?.toolName, "device_launch_app")

            let both = try plan([
                launch, tap, optional("device_terminate_app", app), optional("device_launch_app", app), tap
            ], platform: platform)
            XCTAssertEqual(
                both.compiledPlan?.toolOperations?.first { $0.tool == "relaunch_application" }?.optional, true
            )
            XCTAssertEqual(optionalWarnings(both), [])
        }
    }

    /// What an optional step asserts proves nothing, so the last change still has no check after it.
    func testAnOptionalAssertionDoesNotCountAsACheck() throws {
        let tap = #"{ "tool": "tap_element", "arguments": { "id": "save" } }"#
        let title = #"{ "id": "home.title" }"#
        let checked = try plan([launch, tap, #"{ "tool": "assert_visible", "arguments": \#(title) }"#])
        let optional = try plan([launch, tap, optional("assert_visible", title)])
        let bare = try plan([launch, tap])
        func reasons(_ test: StudioAuthoredTest) -> [String] {
            (test.compiledPlan?.warnings ?? []).filter { $0.kind != .preserved }.map(\.reason)
        }
        XCTAssertEqual(reasons(optional), reasons(bare))
        XCTAssertNotEqual(reasons(optional), reasons(checked))
    }
}
