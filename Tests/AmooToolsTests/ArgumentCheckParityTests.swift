import AmooCore
@testable import AmooTools
import XCTest

// swiftlint:disable multiline_arguments

/// Every check a tool makes on its own arguments is made by `ToolCatalog.validateArguments` too, with the
/// same message, and before the device is asked for anything.
final class ArgumentCheckParityTests: XCTestCase {
    private struct Refusal {
        var tool: String
        var arguments: [String: String]
        var message: String

        init(_ tool: String, _ arguments: [String: String], _ message: String) {
            self.tool = tool
            self.arguments = arguments
            self.message = message
        }
    }

    private static let swipe = "swipe_in_direction"
    private static let app = "com.example.app"

    private let refusals = [
        Refusal("tap_element", ["id": "done", "expect_absent": "true"], "need expect_id"),
        Refusal("tap_element", ["id": "done", "expect_timeout_ms": "5000"], "need expect_id"),
        Refusal("tap_element", ["id": "done", "expect_id": "home", "expect_timeout_ms": "0"], "between 1 and 120000"),
        Refusal("tap", ["x": "1", "y": "1", "unit": "inches"], "Unknown unit 'inches'"),
        Refusal("find_elements", ["id": "row", "index": "0", "first": "true"], "either index or first"),
        Refusal("fill_field", ["field_description": "Email", "value": "a", "index": "1"], "need a precise selector"),
        Refusal("assert_absent", ["description": "Banner", "first": "true"], "need a precise selector"),
        Refusal("scroll_to_element", ["direction": "down"], "At least one of id, label, or contains_text"),
        Refusal("scroll", ["direction": "down", "distance": "4"], "must be at least 10"),
        Refusal(swipe, ["direction": "up", "distance": "4"], "must be at least 10"),
        Refusal(swipe, ["direction": "up", "from_x": "10"], "from_x and from_y must be passed together"),
        Refusal(swipe, ["direction": "up", "from_x": "1", "from_y": "1", "element_id": "a"], "not both"),
        Refusal(swipe, ["direction": "up", "index": "1"], "pass one of them"),
        Refusal(swipe, ["direction": "up", "distance_fraction": "0.5"], "pass element_id"),
        Refusal(
            swipe, ["direction": "up", "distance_fraction": "0.5", "element_id": "a", "distance": "90"],
            "takes neither distance"
        ),
        Refusal("drag", ["id": "card"], "Missing target"),
        Refusal("drag", ["id": "card", "to_id": "bin", "to_x": "1", "to_y": "1"], "not both"),
        Refusal("drag", ["id": "card", "to_id": "bin", "to_index": "-1"], "index must be a whole number"),
        Refusal("drag", ["id": "card", "to_id": "bin", "hold_ms": "90000"], "from 0 to 60000"),
        Refusal("pinch", ["scale": "1"], "other than 1"),
        Refusal("pinch", ["scale": "2", "velocity": "-1"], "velocity must be"),
        Refusal("pinch", ["scale": "2", "x": "5"], "both x and y"),
        Refusal("press_key", ["key": "hyper"], "key must be one of"),
        Refusal("press_key", ["key": "a", "modifiers": "hyper"], "modifiers must be"),
        Refusal(
            "set_permission",
            ["app_id": app, "permission": "camera", "granted": "maybe"],
            "Invalid value for granted"
        ),
        Refusal("device_install_app", ["path": "/x.apk", "compile": "fast"], "compile must be"),
        Refusal("device_install_app", ["path": "/x.apk", "compile": "speed"], "compile needs app_id"),
        Refusal("device_pull_app_file", ["app_id": app, "path": "../x"], "must stay inside"),
        Refusal("device_pull_app_file", ["app_id": app, "path": "x", "container": "cloud"], "container must be"),
        Refusal("record_video", ["output": "/tmp/a.mp4", "duration_seconds": "90"], "from 1 to 60"),
        Refusal("start_recording", ["output": ""], "output is required"),
        Refusal("start_recording", ["output": "/tmp/a.mp4", "max_seconds": "900"], "from 1 to 600"),
        Refusal("audit_app", ["app_id": app, "rule_packs": "speed"], "Unknown audit rule pack"),
        Refusal("audit_app", ["app_id": app, "fail_on": "awful"], "Unknown audit severity"),
        Refusal("audit_accessibility_native", ["app_id": app, "categories": "smell"], "supported, nonempty"),
        Refusal("test_voiceover", ["app_id": app, "steps": "99"], "1...30 steps"),
        Refusal("test_voiceover", ["app_id": app, "phases": "[]", "steps": "2"], "omit steps and direction"),
        Refusal("assert_talkback_speech", ["app_id": app, "speech": "[{}]"], "one equals/contains"),
        Refusal("assert_accessibility_journey", ["app_id": app, "journey": "{}"], "Invalid authored journey"),
        Refusal("check_accessibility", ["app_id": app, "settle_ms": "99999"], "settle_ms must be"),
        Refusal("check_accessibility", ["app_id": app, "exclude_elements": "contrast"], "exclude_elements entries"),
        Refusal("webview_eval", ["expression": ""], "Missing required argument: expression"),
        Refusal("type_text", ["text": "a", "credential": "user#password"], "either text or credential"),
        Refusal("type_text", ["credential": "user"], "credential must look like"),
        Refusal("set_text", ["id": "a", "credential": "u#p", "record_value": "fixture"], "cannot be combined")
    ]

    func testValidationRefusesWhatTheToolRefusesWithItsMessage() async {
        for refusal in refusals {
            let name = "\(refusal.tool) \(refusal.arguments)"
            let checked = ToolCatalog.validateArguments(tool: refusal.tool, arguments: refusal.arguments)
            guard let checked else {
                XCTFail("\(name): accepted")
                continue
            }
            XCTAssertTrue(checked.content.contains(refusal.message), "\(name): \(checked.content)")

            let driver = CountingDriver()
            let ran = await DriverToolExecutor(driver: driver).execute(
                toolName: refusal.tool, arguments: refusal.arguments
            )
            XCTAssertTrue(ran.isError, name)
            XCTAssertTrue(ran.content.contains(refusal.message), "\(name): \(ran.content)")
            let gestures = await driver.gestures
            XCTAssertEqual(gestures, 0, name)
        }
    }

    func testCallsTheToolsAcceptPass() {
        let accepted: [(String, [String: String])] = [
            ("tap_element", ["id": "done", "expect_id": "home", "expect_timeout_ms": "8000"]),
            ("tap", ["x": "0.5", "y": "0.5", "unit": "normalized"]),
            ("assert_visible", ["description": "Banner", "index": "0"]),
            (Self.swipe, ["direction": "up"]),
            (Self.swipe, ["direction": "up", "from_x": "10", "from_y": "20", "distance": "4"]),
            (Self.swipe, ["direction": "up", "distance_fraction": "0.5", "element_id": "a"]),
            ("scroll_to_element", ["id": "row"]),
            ("drag", ["id": "card", "to_x": "10", "to_y": "10"]),
            ("pinch", ["scale": "2"]),
            ("press_key", ["key": "a", "modifiers": "command, shift"]),
            ("audit_accessibility_native", ["app_id": Self.app]),
            ("test_voiceover", ["app_id": Self.app]),
            ("check_accessibility", ["app_id": Self.app, "exclude_elements": "contrast:footer"]),
            ("start_recording", ["output": "/tmp/a.mp4"]),
            ("type_text", ["credential": "user#password"])
        ]
        for (tool, arguments) in accepted {
            let refusal = ToolCatalog.validateArguments(tool: tool, arguments: arguments)
            XCTAssertNil(refusal, "\(tool) \(arguments): \(refusal?.content ?? "")")
        }
    }
}

// swiftlint:enable multiline_arguments

private actor CountingDriver: PlatformDriver {
    private(set) var gestures = 0

    func tap(at _: Point) async throws {
        gestures += 1
    }

    func swipe(from _: Point, to _: Point, duration _: AmooCore.Duration) async throws {
        gestures += 1
    }

    func currentApp() async throws -> CurrentApp {
        CurrentApp(bundleID: "com.example.app", targetBundleID: "com.example.app")
    }
}
