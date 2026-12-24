@testable import CLI
import Foundation
import TestCommons
import XCTest

/// `amoo flow --output-dir` left no `report.json` when it ended before step 1, so a consumer could not
/// tell a flow amoo refused from a run that was killed. Every such exit now writes one.
final class FlowEarlyReportTests: XCTestCase {
    private func writeFlow(_ json: String, in scratch: TemporaryDirectory) throws -> String {
        let path = scratch.url.appending(path: "flow.amoo.json")
        try json.write(to: path, atomically: true, encoding: .utf8)
        return path.path
    }

    private func report(in directory: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appending(path: "report.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func assertNoStepRan(
        _ report: [String: Any],
        reason: String,
        notRun: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(report["format_version"] as? Int, 1, file: file, line: line)
        XCTAssertEqual(report["verdict"] as? String, "fail", file: file, line: line)
        XCTAssertEqual(report["verdict_reason"] as? String, reason, file: file, line: line)
        XCTAssertEqual(report["failed"] as? Int, 1, file: file, line: line)
        XCTAssertEqual(report["not_run"] as? Int, notRun, file: file, line: line)
        XCTAssertEqual(report["stopped"] as? Bool, true, file: file, line: line)
        XCTAssertEqual((report["steps"] as? [Any])?.count, 0, file: file, line: line)
    }

    func testARefusedFlowWritesAReport() async throws {
        let scratch = try makeScratchDirectory()
        let path = try writeFlow("""
        { "platform": "ios", "steps": [
          { "tool": "tap_element", "arguments": { "id": "a", "bogus": "b" } }, { "tool": "press_back", "repeat": 2 } ] }
        """, in: scratch)
        let output = scratch.url.appending(path: "out")

        let result = await CLIApp().run(
            args: ["flow", path, "--device", "NO-SUCH-DEVICE", "--port", "1", "--output-dir", output.path]
        )

        XCTAssertEqual(result.exitCode, 1)
        XCTAssertTrue(result.output.contains("Report: \(output.path)/report.json"), result.output)
        XCTAssertTrue(result.output.hasSuffix("Verdict: FAIL (flow_refused): no step ran"), result.output)
        let written = try report(in: output)
        assertNoStepRan(written, reason: "flow_refused", notRun: 3)
        let message = try XCTUnwrap(written["message"] as? String)
        XCTAssertTrue(message.contains("bogus"), message)
        XCTAssertTrue(result.output.hasPrefix(message + "\nReport: "), result.output)
        XCTAssertEqual(written["flow"] as? String, path)
        XCTAssertEqual(written["platform"] as? String, "ios")
        XCTAssertEqual(written["device_id"] as? String, "NO-SUCH-DEVICE")
        XCTAssertEqual(written["port"] as? Int, 1)
    }

    func testARuntimeErrorWritesAReportWithoutThePortItNeverSettled() async throws {
        let scratch = try makeScratchDirectory()
        let path = try writeFlow(#"{ "platform": "ios", "steps": [ { "tool": "press_back" } ] }"#, in: scratch)
        let output = scratch.url.appending(path: "out")

        let result = await CLIApp().run(
            args: ["flow", path, "--runtime-id", "no-such-runtime", "--output-dir", output.path]
        )

        XCTAssertEqual(result.exitCode, 1)
        let written = try report(in: output)
        assertNoStepRan(written, reason: "flow_error", notRun: 1)
        XCTAssertNil(written["port"])
        let message = try XCTUnwrap(written["message"] as? String)
        XCTAssertTrue(message.contains("no-such-runtime"), message)
        XCTAssertTrue(result.output.hasPrefix("Flow failed: \(message)\n"), result.output)
    }

    func testAFlowThatCannotBeReadWritesAReportWithoutItsPlatform() async throws {
        let scratch = try makeScratchDirectory()
        let malformed = try writeFlow("{ not json ", in: scratch)
        let absent = scratch.url.appending(path: "absent.amoo.json").path
        for path in [malformed, absent] {
            let output = scratch.url.appending(path: UUID().uuidString)

            let result = await CLIApp().run(args: ["flow", path, "--output-dir", output.path])

            XCTAssertEqual(result.exitCode, 1)
            let written = try report(in: output)
            assertNoStepRan(written, reason: "flow_error", notRun: 0)
            XCTAssertEqual(written["flow"] as? String, path)
            XCTAssertNil(written["platform"])
        }
    }

    func testAnUnknownPlatformAndAnEmptyFlowWriteAReport() async throws {
        let scratch = try makeScratchDirectory()
        for (json, notRun) in [
            (#"{ "platform": "windows", "steps": [ { "tool": "press_back" } ] }"#, 1),
            (#"{ "platform": "ios", "steps": [] }"#, 0)
        ] {
            let path = try writeFlow(json, in: scratch)
            let output = scratch.url.appending(path: UUID().uuidString)

            let result = await CLIApp().run(args: ["flow", path, "--output-dir", output.path])

            XCTAssertEqual(result.exitCode, 64)
            try assertNoStepRan(report(in: output), reason: "flow_refused", notRun: notRun)
        }
    }

    func testAUsageErrorAfterTheOutputDirectoryWritesAReport() async throws {
        let scratch = try makeScratchDirectory()
        for (arguments, flow) in [
            (["a.amoo.json", "--bogus"], "a.amoo.json"),
            (["a.amoo.json", "--screenshots", "sometimes"], nil),
            (["a.amoo.json", "b.amoo.json"], nil)
        ] as [([String], String?)] {
            let output = scratch.url.appending(path: UUID().uuidString)

            let result = await CLIApp().run(args: ["flow"] + arguments + ["--output-dir", output.path])

            XCTAssertEqual(result.exitCode, 64, "\(arguments)")
            let written = try report(in: output)
            assertNoStepRan(written, reason: "flow_refused", notRun: 0)
            let expected = flow.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            XCTAssertEqual(written["flow"] as? String, expected, "\(arguments)")
            let message = try XCTUnwrap(written["message"] as? String)
            XCTAssertTrue(result.output.hasPrefix(message + "\n"), result.output)
            XCTAssertFalse(message.contains("amoo flow <"), "the help text is not the cause: \(message)")
        }
    }

    func testEachDeviceGetsItsOwnReport() async throws {
        let scratch = try makeScratchDirectory()
        let path = try writeFlow(#"{ "platform": "ios", "steps": [ { "tool": "no_such_tool" } ] }"#, in: scratch)
        let output = scratch.url.appending(path: "out")

        _ = await CLIApp().run(args: ["flow", path, "--devices", "D1,D2:22112", "--output-dir", output.path])

        for device in ["D1", "D2"] {
            let written = try report(in: output.appending(path: device))
            assertNoStepRan(written, reason: "flow_refused", notRun: 1)
            XCTAssertEqual(written["device_id"] as? String, device)
        }
    }

    /// A run that is killed leaves no report, so the one an earlier run left must not stand in for it.
    func testAnEarlierReportIsRemovedBeforeTheRunStarts() throws {
        let scratch = try makeScratchDirectory()
        let earlier = scratch.url.appending(path: "report.json")
        try Data("{}".utf8).write(to: earlier)

        _ = FlowRunAttempt(path: "a.amoo.json", overrides: FlowOverrides(outputDirectory: scratch.url.path))

        XCTAssertFalse(FileManager.default.fileExists(atPath: earlier.path))
    }

    func testAnOutputDirectoryThatCannotBeWrittenIsSaidInTheOutput() async throws {
        let scratch = try makeScratchDirectory()
        let blocked = scratch.url.appending(path: "blocked")
        try Data().write(to: blocked)

        let result = await CLIApp().run(
            args: ["flow", "/no/such.amoo.json", "--output-dir", blocked.path]
        )

        XCTAssertEqual(result.exitCode, 1)
        XCTAssertTrue(result.output.contains("Report not written:"), result.output)
    }
}
