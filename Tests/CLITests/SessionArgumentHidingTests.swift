import AmooTools
@testable import CLI
import Foundation
import XCTest

/// A one-call `amoo device` or `amoo flow` process holds no session, so it neither advertises nor
/// accepts `session_id` and `check_id`.
final class SessionArgumentHidingTests: XCTestCase {
    func testDeviceHelpListsNoSessionArguments() {
        let help = renderDeviceHelp()
        XCTAssertFalse(help.contains("session_id"), help)
        XCTAssertFalse(help.contains("check_id"), help)
    }

    func testDeviceRejectsSessionArgumentsAsUnknown() throws {
        for key in ["session_id", "check_id"] {
            let message = try XCTUnwrap(
                unknownArgumentMessage(tool: "assert_visible", arguments: ["label": "Done", key: "x"]), key
            )
            XCTAssertTrue(message.contains("Unknown argument for assert_visible: \(key)."), message)
            XCTAssertFalse(message.contains("session_id,"), message)
            XCTAssertFalse(message.contains("check_id,"), message)
        }
    }

    func testFlowCheckRejectsSessionArgumentsAsUnknown() async {
        let findings = await checkFlow(
            Data("""
            { "platform": "ios", "steps": [
              { "tool": "assert_visible", "arguments": { "label": "Done", "check_id": "done" } },
              { "tool": "tap_element", "arguments": { "label": "Done", "session_id": "abc" } } ] }
            """.utf8),
            context: FlowCheckContext(variables: ["device": "booted", "output_dir": "<output-dir>"], environment: [:])
        )
        XCTAssertEqual(findings.map(\.code), ["unknown_argument", "unknown_argument"])
        XCTAssertEqual(findings.compactMap(\.key), ["check_id", "session_id"])
    }

    func testCapabilitiesForAToolOmitSessionArguments() {
        let result = runCapabilitiesCommand(["--tool", "tap_element"], store: .temporary())
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertFalse(result.output.contains("session_id"), result.output)
        XCTAssertFalse(result.output.contains("check_id"), result.output)
    }

    func testTheToolsListNamesNoCheckIDTool() async {
        let tools = await CLIApp().run(args: ["--tools"]).output.split(separator: ",").map(String.init)
        XCTAssertFalse(tools.contains("check_id"))
        XCTAssertTrue(tools.contains("assert_visible"))
    }

    func testCallingCheckIDFromTheDeviceCommandIsAnUnknownTool() async {
        let options = DeviceCommandOptions(
            platform: .ios, port: 22087, deviceID: "SIM", tool: "check_id", arguments: [:], json: true
        )
        let result = await runDeviceCommand(options: options)
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("Unknown tool"), result.output)
        XCTAssertFalse(result.output.contains("MCP"), result.output)
    }
}
