@testable import CLI
import Foundation
import TestCommons
import XCTest

/// Covers the paths `amoo flow` can take before it ever opens a companion connection —
/// everything a bad flow file should be rejected on without needing a device.
final class FlowCommandTests: XCTestCase {
    private var root: URL!
    private var scratch: TemporaryDirectory?

    override func setUpWithError() throws {
        let scratch = try TemporaryDirectory()
        self.scratch = scratch
        root = scratch.url
    }

    override func tearDownWithError() throws {
        try? scratch?.remove()
    }

    func testRejectsAnUnknownPlatformAsAUsageError() async throws {
        let path = try writeFlow("""
        { "platform": "windows", "steps": [{ "tool": "press_back", "arguments": {} }] }
        """)

        let result = await runFlowCommand(path: path)

        XCTAssertEqual(result.exitCode, 64)
        XCTAssertTrue(result.output.contains("windows"), result.output)
    }

    func testRejectsAFlowWithNoSteps() async throws {
        let path = try writeFlow("""
        { "platform": "ios", "steps": [] }
        """)

        let result = await runFlowCommand(path: path)

        XCTAssertEqual(result.exitCode, 64)
        XCTAssertTrue(result.output.contains("no steps"), result.output)
    }

    func testReportsAMissingFlowFile() async {
        let result = await runFlowCommand(path: root.appendingPathComponent("absent.amoo.json").path)

        XCTAssertEqual(result.exitCode, 1)
        XCTAssertTrue(result.output.hasPrefix("Flow failed:"), result.output)
    }

    func testReportsMalformedJSON() async throws {
        let path = try writeFlow("{ not json ")

        let result = await runFlowCommand(path: path)

        XCTAssertEqual(result.exitCode, 1)
        XCTAssertTrue(result.output.hasPrefix("Flow failed:"), result.output)
    }

    func testFlowStepDefaultsArgumentsToEmpty() throws {
        let flow = try JSONDecoder().decode(TestFlow.self, from: Data("""
        { "platform": "android", "port": 1234, "steps": [{ "tool": "press_home", "arguments": {} }] }
        """.utf8))

        XCTAssertEqual(flow.port, 1234)
        XCTAssertNil(flow.deviceID)
        XCTAssertNil(flow.steps[0].name)
        XCTAssertEqual(flow.steps[0].arguments, [:])
    }

    /// An unknown key used to be ignored, so a camelCase `terminateAppAtEnd` silently did nothing.
    func testAnUnknownFlowKeyFailsAndNamesTheSnakeCaseOne() {
        XCTAssertThrowsError(try JSONDecoder().decode(TestFlow.self, from: Data("""
        { "platform": "ios", "terminateAppAtEnd": true, "steps": [] }
        """.utf8))) { error in
            XCTAssertTrue("\(error)".contains("Did you mean terminate_app_at_end?"), "\(error)")
        }
    }

    func testAnUnknownStepKeyFails() {
        XCTAssertThrowsError(try JSONDecoder().decode(TestFlow.self, from: Data("""
        { "platform": "ios", "steps": [{ "tool": "press_home", "onError": "continue" }] }
        """.utf8))) { error in
            XCTAssertTrue("\(error)".contains("Unknown step key 'onError'. Did you mean on_error?"), "\(error)")
        }
        XCTAssertThrowsError(try JSONDecoder().decode(TestFlow.self, from: Data("""
        { "platform": "ios", "steps": [{ "tool": "press_home", "comment": "x" }] }
        """.utf8))) { error in
            XCTAssertTrue("\(error)".contains("Accepted: "), "\(error)")
        }
    }

    // MARK: - Help

    func testHelpIsShownWithoutArgumentsAndExitsAsAUsageError() async {
        let result = await CLIApp().run(args: ["flow"])

        XCTAssertEqual(result.exitCode, 64)
        XCTAssertTrue(result.output.contains("amoo flow"), result.output)
    }

    func testExplicitHelpFlagExitsZero() async {
        let result = await CLIApp().run(args: ["flow", "--help"])

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("amoo flow"), result.output)
    }

    func testTooManyArgumentsIsAUsageError() async {
        let result = await CLIApp().run(args: ["flow", "a.json", "b.json"])

        XCTAssertEqual(result.exitCode, 64)
        XCTAssertTrue(result.output.contains("amoo flow"), result.output)
    }

    func testTopLevelHelpListsTheFlowCommand() {
        XCTAssertTrue(renderCLIHelp().contains("flow <path.amoo.json>"))
    }

    // MARK: - Helpers

    private func writeFlow(_ json: String) throws -> String {
        let path = root.appendingPathComponent("flow.amoo.json")
        try json.write(to: path, atomically: true, encoding: .utf8)
        return path.path
    }
}
