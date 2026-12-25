// swiftlint:disable multiline_arguments
import AmooCore
import AmooTools
@testable import CLI
import Foundation
import XCTest

/// A run's verdict is pass, fail or unknown. A step whose tool could not tell, and a failed
/// precondition, stop the run whatever `on_error` says, and the steps after them count as not run.
final class FlowVerdictTests: XCTestCase {
    /// Answers each tool from a fixed table; any other tool passes.
    private actor ScriptedExecutor: ToolExecutor {
        private let answers: [String: ToolResult]
        private(set) var calls: [String] = []

        init(_ answers: [String: ToolResult]) {
            self.answers = answers
        }

        func execute(toolName: String, arguments _: [String: String]) async -> ToolResult {
            calls.append(toolName)
            return answers[toolName] ?? .success("\(toolName) ok")
        }
    }

    private static let unknownGate = ToolResult.unknown(
        "Could not tell the posture.",
        structuredContent: [
            "failure_kind": .string("posture_unknown"),
            "recovery": .array([.string("Set the posture in the simulator, then run again.")])
        ]
    )

    private static let failedPrecondition = ToolResult(
        content: "Expected Home to be visible.", isError: true,
        structuredContent: .object([
            "failure_kind": .string("assertion_mismatch"), "failure_class": .string(ToolFailureClass.precondition)
        ])
    )

    private static let mismatch = ToolResult(
        content: "Value was Ready.", isError: true,
        structuredContent: .object(["failure_kind": .string("assertion_mismatch")])
    )

    private func run(
        _ steps: [TestFlow.Step],
        answers: [String: ToolResult],
        onError: TestFlow.OnError = .stop,
        continueOnError: Bool = false
    ) async -> (FlowRunResult, [String]) {
        let executor = ScriptedExecutor(answers)
        var context = FlowRunContext(environment: [:], continueOnError: continueOnError)
        context.sleep = { _ in }
        let result = await runFlowSteps(
            TestFlow(platform: "ios", onError: onError, steps: steps), executor: executor, context: context
        )
        return await (result, executor.calls)
    }

    func testAPassingRunEndsWithAPassVerdictLine() async {
        let (result, _) = await run([.init(tool: "tap_element"), .init(tool: "assert_visible")], answers: [:])

        XCTAssertEqual(result.verdict, .pass)
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.verdictLine, "Verdict: PASS: 2 passed, 0 failed, 0 unknown, 0 not run")
        XCTAssertEqual(result.verdict.exitCode, 0)
    }

    func testAFailedStepStopsAndCountsTheStepsAfterItAsNotRun() async {
        let (result, calls) = await run(
            [.init(tool: "assert_value"), .init(tool: "tap_element", repeatCount: 2), .init(tool: "press_back")],
            answers: ["assert_value": Self.mismatch]
        )

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.notRun, 3)
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.verdictReason, "assertion_mismatch")
        XCTAssertEqual(
            result.verdictLine, "Verdict: FAIL (assertion_mismatch): 0 passed, 1 failed, 0 unknown, 3 not run"
        )
        XCTAssertEqual(result.verdict.exitCode, 1)
        XCTAssertEqual(calls, ["assert_value", "take_screenshot", "get_view_hierarchy"])
    }

    func testAnUnknownStepStopsTheRunEvenWhenEveryFailureContinues() async {
        let (result, calls) = await run(
            [
                .init(tool: "tap_element"),
                .init(tool: "get_posture", onError: .continue),
                .init(tool: "assert_visible", repeatCount: 3),
                .init(tool: "press_back")
            ],
            answers: ["get_posture": Self.unknownGate],
            onError: .continue,
            continueOnError: true
        )

        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.verdict.exitCode, 4)
        XCTAssertEqual(result.passed, 1)
        XCTAssertEqual(result.unknown, 1)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(result.notRun, 4)
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.steps.map(\.status), ["passed", "unknown"])
        XCTAssertNil(result.steps[1].failureScreenshot, "an unknown step asserted nothing, so it shows no failure")
        XCTAssertEqual(calls, ["tap_element", "get_posture"])
        XCTAssertEqual(
            result.lines[1],
            "? 2. get_posture: Could not tell the posture.\n  Set the posture in the simulator, then run again."
        )
        XCTAssertEqual(
            result.verdictLine, "Verdict: UNKNOWN (posture_unknown): 1 passed, 0 failed, 1 unknown, 4 not run"
        )
    }

    func testAnUnknownRepetitionCountsTheRemainingRepetitionsAsNotRun() async {
        let (result, _) = await run(
            [.init(tool: "get_posture", repeatCount: 3), .init(tool: "press_back")],
            answers: ["get_posture": Self.unknownGate]
        )

        XCTAssertEqual(result.unknown, 1)
        XCTAssertEqual(result.notRun, 3)
    }

    /// An optional step's failure does not matter to the check, but an unknown one still stops the
    /// run: nothing after it may report a pass on top of it.
    func testAnOptionalStepThatCannotTellStillStopsTheRun() async {
        let (result, _) = await run(
            [.init(tool: "get_posture", optional: true), .init(tool: "press_back")],
            answers: ["get_posture": Self.unknownGate]
        )

        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.optionalFailed, 0)
        XCTAssertEqual(result.notRun, 1)
    }

    func testAFailedPreconditionStopsTheRunUnderContinueAndFails() async {
        let (result, calls) = await run(
            [.init(tool: "assert_visible"), .init(tool: "tap_element"), .init(tool: "press_back")],
            answers: ["assert_visible": Self.failedPrecondition],
            onError: .continue,
            continueOnError: true
        )

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.verdict.exitCode, 1)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.notRun, 2)
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.steps.map(\.status), ["failed"])
        XCTAssertTrue(
            result.lines[0].hasPrefix("✗ 1. assert_visible (precondition): Expected Home"), result.lines[0]
        )
        XCTAssertEqual(calls, ["assert_visible", "take_screenshot", "get_view_hierarchy"])
    }

    func testAFailedPreconditionOnAnOptionalStepStaysOptional() async {
        let (result, _) = await run(
            [.init(tool: "assert_visible", optional: true), .init(tool: "press_back")],
            answers: ["assert_visible": Self.failedPrecondition]
        )

        XCTAssertEqual(result.verdict, .pass)
        XCTAssertEqual(result.optionalFailed, 1)
        XCTAssertEqual(result.passed, 1)
        XCTAssertTrue(result.verdictLine.hasSuffix(", 1 optional failed"), result.verdictLine)
    }

    /// A definite failure outranks an unknown step; the unknown step is still counted.
    func testAFailureBeforeAnUnknownStepDecidesTheVerdict() async {
        let (result, _) = await run(
            [.init(tool: "assert_value"), .init(tool: "get_posture"), .init(tool: "press_back")],
            answers: ["assert_value": Self.mismatch, "get_posture": Self.unknownGate],
            continueOnError: true
        )

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.unknown, 1)
        XCTAssertEqual(result.notRun, 1)
        XCTAssertEqual(result.verdictReason, "assertion_mismatch")

        let (unnamed, _) = await run(
            [.init(tool: "tap_element"), .init(tool: "get_posture")],
            answers: ["tap_element": .error("tap failed"), "get_posture": Self.unknownGate],
            continueOnError: true
        )
        XCTAssertEqual(unnamed.verdict, .fail)
        XCTAssertNil(unnamed.verdictReason, "the unknown step does not name a verdict it did not decide")
    }

    // MARK: - report.json

    func testTheReportCarriesTheVerdictAndItsCountsInPlace() async throws {
        let (result, _) = await run(
            [.init(tool: "tap_element"), .init(tool: "get_posture"), .init(tool: "press_back")],
            answers: ["get_posture": Self.unknownGate]
        )
        let directory = try makeScratchDirectory().url
        let report = FlowReport(
            flow: "/flows/fold.amoo.json", platform: "ios", deviceID: "SIM", port: 22093, result: result,
            elapsedMilliseconds: 3
        )
        _ = writeFlowReport(report, to: directory)

        let decoded = try JSONDecoder().decode(
            DecodedReport.self, from: Data(contentsOf: directory.appending(path: "report.json"))
        )
        XCTAssertEqual(decoded.formatVersion, 1, "the layout changed in place, without a version bump")
        XCTAssertEqual(decoded.verdict, .unknown)
        XCTAssertEqual(decoded.verdictReason, "posture_unknown")
        XCTAssertEqual(decoded.passed, 1)
        XCTAssertEqual(decoded.failed, 0)
        XCTAssertEqual(decoded.unknown, 1)
        XCTAssertEqual(decoded.notRun, 1)
        XCTAssertTrue(decoded.stopped)
        XCTAssertEqual(decoded.steps.map(\.status), ["passed", "unknown"])
    }

    func testAPassingReportLeavesOutTheVerdictReason() throws {
        var result = FlowRunResult()
        result.passed = 2
        let report = FlowReport(
            flow: "/flows/a.amoo.json", platform: "android", deviceID: nil, port: 22088, result: result,
            elapsedMilliseconds: 1
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])

        XCTAssertEqual(json["verdict"] as? String, "pass")
        XCTAssertNil(json["verdict_reason"])
        XCTAssertEqual(json["unknown"] as? Int, 0)
        XCTAssertEqual(json["not_run"] as? Int, 0)
    }

    // MARK: - --devices summary

    private func summary(_ codes: [Int32]) throws -> CLIResult {
        let entries = try codes.enumerated().map { index, code in
            try (
                XCTUnwrap(FlowDeviceTarget(parsing: "D\(index)")),
                FlowOutcome(output: "run \(index)", exitCode: code, unknown: code == 4 ? 1 : 0)
            )
        }
        return flowDevicesSummary(entries)
    }

    func testTheDevicesSummaryRanksFailAboveUnknownAbovePass() throws {
        XCTAssertEqual(try summary([0, 0]).exitCode, 0)
        XCTAssertEqual(try summary([0, 4]).exitCode, 4)
        XCTAssertEqual(try summary([4, 1]).exitCode, 1)
        XCTAssertEqual(try summary([0, 64]).exitCode, 1, "a device that could not run fails the summary")

        let output = try summary([0, 4, 1]).output
        XCTAssertTrue(output.contains("  PASS  D0  (0 passed, 0 failed, 0 unknown)"), output)
        XCTAssertTrue(output.contains("  UNKNOWN  D1  (0 passed, 0 failed, 1 unknown)"), output)
        XCTAssertTrue(output.contains("  FAIL  D2  (0 passed, 0 failed, 0 unknown)"), output)
    }

    // MARK: - exit codes

    func testEachVerdictHasItsOwnExitCode() {
        XCTAssertEqual(ToolVerdict.allCases.map(\.exitCode), [0, 1, 4])
        XCTAssertEqual([0, 1, 3, 4, 64].map { ToolVerdict(exitCode: $0) }, [.pass, .fail, .fail, .unknown, .fail])
    }

    func testADeviceCallThatCouldNotTellExitsFour() throws {
        let options = DeviceCommandOptions(platform: .ios, port: 22087, tool: "get_posture", arguments: [:], json: true)
        let result = deviceCommandResult(
            options: options, content: Self.unknownGate.content, verdict: Self.unknownGate.verdict,
            structured: Self.unknownGate.structuredContent
        )

        XCTAssertEqual(result.exitCode, 4)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        XCTAssertEqual(json["ok"] as? Bool, false)
        XCTAssertEqual(json["verdict"] as? String, "unknown")

        let failed = deviceCommandResult(options: options, content: "no", verdict: .fail, structured: nil)
        XCTAssertEqual(failed.exitCode, 1)
        let passed = deviceCommandResult(options: options, content: "ok", verdict: .pass, structured: nil)
        XCTAssertEqual(passed.exitCode, 0)
    }
}

private struct DecodedReport: Decodable {
    var formatVersion: Int
    var verdict: ToolVerdict
    var verdictReason: String?
    var passed: Int
    var failed: Int
    var unknown: Int
    var notRun: Int
    var stopped: Bool
    var steps: [DecodedStep]

    enum CodingKeys: String, CodingKey {
        case verdict, passed, failed, unknown, stopped, steps
        case formatVersion = "format_version"
        case verdictReason = "verdict_reason"
        case notRun = "not_run"
    }
}

private struct DecodedStep: Decodable {
    var status: String
}

// swiftlint:enable multiline_arguments
