import AmooTools
@testable import CLI
import Foundation
import XCTest

/// `session_id`, `check_id`, `start_session checks`, `run_steps` and `get_verification_report` are
/// gone from the command line: help, capabilities and the tool list never name them, and a call
/// that uses one is refused as an unknown tool or argument.
final class RemovedSessionArgumentsTests: XCTestCase {
    func testDeviceHelpNamesNoRemovedArgumentOrTool() {
        let help = renderDeviceHelp()
        for removed in ["session_id", "check_id", "run_steps", "get_verification_report"] {
            XCTAssertFalse(help.contains(removed), removed)
        }
    }

    func testDeviceRejectsRemovedArgumentsAsUnknown() throws {
        for key in ["session_id", "check_id"] {
            let message = try XCTUnwrap(
                unknownArgumentMessage(tool: "assert_visible", arguments: ["label": "Done", key: "x"]), key
            )
            XCTAssertTrue(message.contains("Unknown argument for assert_visible: \(key)."), message)
            XCTAssertFalse(message.contains("session_id,"), message)
            XCTAssertFalse(message.contains("check_id,"), message)
        }
    }

    func testFlowCheckRejectsRemovedArgumentsAndTools() async {
        let findings = await checkFlow(
            Data("""
            { "platform": "ios", "steps": [
              { "tool": "assert_visible", "arguments": { "label": "Done", "check_id": "done" } },
              { "tool": "tap_element", "arguments": { "label": "Done", "session_id": "abc" } },
              { "tool": "run_steps", "arguments": { "steps": "[]" } } ] }
            """.utf8),
            context: FlowCheckContext(variables: ["device": "booted", "output_dir": "<output-dir>"], environment: [:])
        )
        XCTAssertEqual(findings.map(\.code), ["unknown_argument", "unknown_argument", "unknown_tool"])
        XCTAssertEqual(findings.compactMap(\.key), ["check_id", "session_id"])
    }

    func testCapabilitiesNameNoRemovedArgument() {
        let result = runCapabilitiesCommand(["--tool", "tap_element"], store: .temporary())
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertFalse(result.output.contains("session_id"), result.output)
        XCTAssertFalse(result.output.contains("check_id"), result.output)
    }

    func testCapabilitiesForARemovedToolIsAnUnknownTool() {
        let result = runCapabilitiesCommand(["--tool", "get_verification_report"], store: .temporary())
        XCTAssertNotEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("Unknown tool"), result.output)
    }

    func testTheToolsListNamesNoRemovedTool() async {
        let tools = await CLIApp().run(args: ["--tools"]).output.split(separator: ",").map(String.init)
        for removed in ["check_id", "run_steps", "get_verification_report"] {
            XCTAssertFalse(tools.contains(removed), removed)
        }
        XCTAssertTrue(tools.contains("assert_visible"))
    }

    func testCallingARemovedToolFromTheDeviceCommandIsAnUnknownTool() async {
        for removed in ["check_id", "run_steps", "get_verification_report"] {
            let options = DeviceCommandOptions(
                platform: .ios, port: 22087, deviceID: "SIM", tool: removed, arguments: [:], json: true
            )
            let result = await runDeviceCommand(options: options)
            XCTAssertNotEqual(result.exitCode, 0, removed)
            XCTAssertTrue(result.output.contains("Unknown tool"), result.output)
            XCTAssertFalse(result.output.contains("MCP"), result.output)
        }
    }
}
