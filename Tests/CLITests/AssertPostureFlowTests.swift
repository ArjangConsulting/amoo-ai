import AmooCore
import AmooTools
@testable import CLI
import Foundation
import XCTest

/// `assert_posture` in a flow, through the real tool executor: a wrong posture fails the run with
/// exit 1, a read that cannot tell ends it unknown with exit 4, and `flow check` refuses an optional
/// posture gate.
final class AssertPostureFlowTests: XCTestCase {
    private func run(_ steps: [TestFlow.Step], reads: [PostureObservation]) async -> FlowRunResult {
        let executor = DriverToolExecutor(driver: FlowPostureDriver(reads), defaultPlatform: .ios)
        var context = FlowRunContext(environment: [:], continueOnError: false)
        context.sleep = { _ in }
        return await runFlowSteps(TestFlow(platform: "ios", steps: steps), executor: executor, context: context)
    }

    func testTheExpectedPosturePasses() async {
        let result = await run(
            [.init(tool: "assert_posture", arguments: ["expected": "closed"])],
            reads: [.determined(.closed, source: "simulator_hinge_log")]
        )

        XCTAssertEqual(result.verdict, .pass)
        XCTAssertEqual(result.verdict.exitCode, 0)
    }

    func testAWrongPostureFailsTheRunWithExitOne() async {
        let result = await run(
            [
                .init(tool: "assert_posture", arguments: ["expected": "opened"]),
                .init(tool: "get_posture")
            ],
            reads: [.determined(.closed, source: "simulator_hinge_log")]
        )

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.verdict.exitCode, 1)
        XCTAssertEqual(result.verdictReason, "posture_mismatch")
        XCTAssertEqual(result.notRun, 1)
    }

    func testAPostureTheReadCannotTellEndsTheRunUnknownWithExitFour() async {
        let unknown = PostureObservation(
            candidates: Set(DevicePosture.allCases), indeterminacy: .unrecognizedState, source: "simulator_hinge_log"
        )
        let result = await run(
            [
                .init(tool: "assert_posture", arguments: ["expected": "closed"]),
                .init(tool: "get_posture")
            ],
            reads: [unknown]
        )

        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.verdict.exitCode, 4)
        XCTAssertEqual(result.verdictReason, "posture_unknown")
        XCTAssertEqual(result.notRun, 1)
        XCTAssertTrue(result.verdictLine.hasPrefix("Verdict: UNKNOWN"), result.verdictLine)
    }

    func testFlowCheckAcceptsOnePostureAndRefusesAListOrAnOptionalGate() async {
        let findings = await checkFlow(Data("""
        { "platform": "ios", "steps": [
          { "tool": "assert_posture", "arguments": { "expected": "closed" } },
          { "tool": "assert_posture", "arguments": { "expected": "half_opened,opened" } },
          { "tool": "assert_posture", "arguments": { "expected": "opened" }, "optional": true } ] }
        """.utf8), context: FlowCheckContext(variables: [:], environment: [:], describe: nil))

        XCTAssertEqual(findings.map(\.code), ["invalid_argument", "optional_gate"], findings.map(\.line).joined())
        XCTAssertEqual(findings.map(\.step), [2, 3])
    }
}

/// Answers `posture()` from a script; after it runs out, the device has no posture.
private actor FlowPostureDriver: PlatformDriver {
    private var answers: [PostureObservation]

    init(_ answers: [PostureObservation]) {
        self.answers = answers
    }

    func posture() async throws -> PostureObservation {
        guard !answers.isEmpty else {
            throw AmooError.unsupportedCapability(key: "device.posture", reason: "This device has no hinge posture.")
        }
        return answers.removeFirst()
    }
}
