@testable import CLI
import Foundation
import XCTest

/// A step whose arguments the tool itself refuses fails `amoo flow check` with the run's message,
/// before anything is launched.
final class FlowCheckArgumentTests: XCTestCase {
    private func check(_ step: String, platform: String = "ios") async -> [FlowCheckFinding] {
        await checkFlow(
            Data(#"{ "platform": "\#(platform)", "steps": [ \#(step) ] }"#.utf8),
            context: FlowCheckContext(variables: ["device": "booted"], environment: [:])
        )
    }

    func testAnExpectationWithoutAnElementIsRefusedAsTheRunRefusesIt() async {
        for extra in [#""expect_absent": true"#, #""expect_timeout_ms": 5000"#] {
            let findings = await check(#"{ "tool": "tap_element", "arguments": { "id": "sheet.done", \#(extra) } }"#)
            XCTAssertEqual(findings.map(\.code), ["invalid_argument"], extra)
            XCTAssertEqual(
                findings.first?.message,
                "expect_absent and expect_timeout_ms need expect_id, expect_label or expect_contains_text."
            )
            XCTAssertEqual(findings.first?.step, 1)
        }
        let named = await check("""
        { "tool": "tap_element", "arguments": { "id": "sheet.done", "expect_id": "sheet", "expect_absent": true } }
        """)
        XCTAssertEqual(named, [])
    }

    func testChecksThatDependOnThePlatformUseTheFlows() async {
        let step = #"{ "tool": "start_recording", "arguments": { "output": "clip.mp4", "max_seconds": 200 } }"#
        let android = await check(step, platform: "android")
        XCTAssertEqual(android.map(\.code), ["invalid_argument"])
        XCTAssertTrue(android.first?.message.contains("from 1 to 180") == true, "\(android)")
        let ios = await check(step)
        XCTAssertEqual(ios, [])
    }

    func testAStepWithAnUnknownValueIsNotRefusedForIt() async {
        let findings = await check(#"{ "tool": "scroll", "arguments": { "direction": "down", "distance": "${far}" } }"#)
        XCTAssertEqual(findings.map(\.code), ["undefined_variable"])
    }
}
