@testable import CLI
import XCTest

/// `amoo device <tool> --help` prints that tool's arguments, wherever the flags put it.
final class DeviceToolHelpTests: XCTestCase {
    func testHelpAfterAToolPrintsItsArgumentsRequiredOnesFirst() async {
        for args in [["tap", "--help"], ["--runtime-id", "R", "tap", "--help"], ["tap", "x=1", "-h"]] {
            let result = await CLIApp().run(args: ["device"] + args)
            XCTAssertEqual(result.exitCode, 0, result.output)
            XCTAssertTrue(result.output.hasPrefix("Usage: amoo device"), result.output)
            XCTAssertTrue(result.output.contains(" tap x=<string> y=<string>"), result.output)
            XCTAssertFalse(result.output.contains("Malformed argument"), result.output)
        }
        let help = await CLIApp().run(args: ["device", "tap_element", "--help"]).output
        XCTAssertTrue(help.contains("expect_id  <string>"), help)
        XCTAssertFalse(help.contains("Common tools:"), "one tool's help, not the command's")
    }

    func testJSONHelpIsTheCapabilitySchema() async {
        let result = await CLIApp().run(args: ["device", "--json", "tap", "--help"])
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("\"arguments\""), result.output)
    }

    func testAnUnknownToolAndAFlowStepSaySo() async {
        let unknown = await CLIApp().run(args: ["device", "tapp", "--help"])
        XCTAssertEqual(unknown.exitCode, 64)
        XCTAssertTrue(unknown.output.contains("Unknown tool 'tapp'"), unknown.output)
        let flowOnly = await CLIApp().run(args: ["device", "wait_for", "--help"])
        XCTAssertTrue(flowOnly.output.contains("is a flow step"), flowOnly.output)
    }

    func testHelpAsAnotherFlagsValueIsNotAHelpRequest() {
        XCTAssertNil(deviceToolHelpRequest(["device_launch_app", "app_id=com.example.app", "--arg", "--help"]))
        XCTAssertNil(deviceToolHelpRequest(["tap", "x=1", "y=2"]))
        XCTAssertNil(deviceToolHelpRequest(["--help"]))
        XCTAssertNil(deviceToolHelpRequest(["help"]))
    }
}
