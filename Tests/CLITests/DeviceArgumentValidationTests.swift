@testable import CLI
import XCTest

final class DeviceArgumentValidationTests: XCTestCase {
    /// `query=` is not a `find_elements` argument; it used to be dropped silently, returning every
    /// element on screen as though the filter had matched them all.
    func testUnknownKeyIsRejectedWithTheAcceptedOnes() throws {
        let message = try XCTUnwrap(unknownArgumentMessage(tool: "find_elements", arguments: ["query": "Today"]))
        XCTAssertTrue(message.contains("Unknown argument for find_elements: query."), message)
        XCTAssertTrue(message.contains("label"), message)
        XCTAssertFalse(message.contains("session_id"), message)
    }

    func testEmptyExpectedValueAndEqualsInValueSurviveParsing() throws {
        let options = try parseDeviceCommandOptions(args: [
            "assert_value", "id=message", "expected=", "contains=a=b"
        ]).get()
        XCTAssertEqual(options.arguments["expected"], "")
        XCTAssertEqual(options.arguments["contains"], "a=b")
        XCTAssertThrowsError(try parseDeviceCommandOptions(args: ["assert_value", "=value"]).get())
    }

    func testDeclaredKeysPass() {
        XCTAssertNil(unknownArgumentMessage(tool: "find_elements", arguments: ["label": "Today", "limit": "5"]))
        XCTAssertNil(unknownArgumentMessage(tool: "device_launch_app", arguments: ["app_id": "com.example.app"]))
    }

    func testDocumentedLaunchFlagsPassParsingAndSchemaValidation() throws {
        let options = try parseDeviceCommandOptions(args: [
            "--platform", "ios", "--device", "phone", "--port", "22093", "--runtime-id", "owned",
            "device_launch_app", "app_id=com.example.app", "--arg", "-UITest", "--arg", "fast",
            "--env", "UITEST=1"
        ]).get()
        XCTAssertEqual(options.arguments["launch_args"], "-UITest,fast")
        XCTAssertNil(unknownArgumentMessage(tool: options.tool, arguments: options.arguments))
    }

    func testArgumentlessToolSaysSo() throws {
        let message = try XCTUnwrap(unknownArgumentMessage(tool: "press_home", arguments: ["force": "true"]))
        XCTAssertTrue(message.contains("Accepted: response_mode, run_id."), message)
    }

    func testUnknownToolIsLeftToTheExecutor() {
        XCTAssertNil(unknownArgumentMessage(tool: "no_such_tool", arguments: ["x": "1"]))
    }

    /// Arguments are snake_case; a camelCase spelling of a real one names it.
    func testACamelCaseArgumentNamesItsSnakeCaseSpelling() throws {
        let message = try XCTUnwrap(unknownArgumentMessage(tool: "tap_element", arguments: ["timeoutMs": "5000"]))
        XCTAssertTrue(message.contains("Did you mean timeout_ms?"), message)
    }

    /// Validation runs before any companion lookup or connection, so it answers instantly.
    func testRunDeviceCommandRejectsBeforeConnecting() async {
        let options = DeviceCommandOptions(
            platform: .ios, port: 1, deviceID: nil, tool: "find_elements", arguments: ["query": "x"]
        )
        let result = await runDeviceCommand(options: options) { _ in
            XCTFail("companion ownership must not be probed for an invalid call")
            return nil
        }
        XCTAssertEqual(result.exitCode, 1)
        XCTAssertTrue(result.output.hasPrefix("Unknown argument"), result.output)
    }
}
