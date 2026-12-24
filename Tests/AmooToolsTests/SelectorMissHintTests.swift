import AmooCore
@testable import AmooTools
import XCTest

// swiftlint:disable multiline_arguments

/// A selector miss reads the screen again to explain itself. When that read holds what the selector
/// named, the miss was a matter of timing, and the hint says so instead of doubting the selector.
final class SelectorMissHintTests: XCTestCase {
    private func hint(
        _ tool: String, _ arguments: [String: String], visible: Bool = true, appears: Bool = true
    ) async -> String {
        let driver = LateScreenDriver(visible: visible, appears: appears)
        let result = await DriverToolExecutor(driver: driver).execute(toolName: tool, arguments: arguments)
        XCTAssertTrue(result.isError, result.content)
        return result.structuredContent?.objectValue?["selector_hint"]?.stringValue ?? ""
    }

    func testAMatchInTheMissesOwnCaptureIsReportedAsLate() async {
        let calls: [(String, [String: String])] = [
            ("fill_field", ["id": "form.email", "value": "a"]),
            ("fill_field", ["field_description": "email address", "value": "a"]),
            ("set_text", ["label": "Email address", "value": "a"]),
            ("tap_element", ["contains_text": "Email"]),
            ("assert_enabled", ["id": "form.email"]),
            ("swipe_in_direction", ["element_id": "form.email", "direction": "up", "index": "0"])
        ]
        for (tool, arguments) in calls {
            let hint = await hint(tool, arguments.merging(["timeout_ms": "1"]) { $1 })
            XCTAssertTrue(hint.contains("appeared after the lookup"), "\(tool): \(hint)")
            XCTAssertTrue(hint.contains("timeout_ms"), "\(tool): \(hint)")
            XCTAssertTrue(hint.contains("wait_for"), "\(tool): \(hint)")
            XCTAssertFalse(hint.contains("split"), "\(tool): \(hint)")
        }
    }

    func testAMissStillExplainedByTheSelectorKeepsTheTextHint() async {
        let absent = await hint("fill_field", ["id": "form.email", "value": "a", "timeout_ms": "1"], appears: false)
        XCTAssertTrue(absent.contains("split"), absent)
        let hidden = await hint("tap_element", ["id": "form.email", "timeout_ms": "1"], visible: false)
        XCTAssertTrue(hidden.contains("split"), hidden)
        let halfRight = await hint(
            "tap_element", ["id": "form.email", "label": "Phone", "timeout_ms": "1"]
        )
        XCTAssertTrue(halfRight.contains("split"), halfRight)
    }
}

/// A screen whose one field is drawn only once the failed look is over: selector queries miss it, and
/// the whole-screen read that explains the miss holds it.
private actor LateScreenDriver: PlatformDriver {
    private let visible: Bool
    private let appears: Bool
    private var drawn = false

    init(visible: Bool, appears: Bool) {
        self.visible = visible
        self.appears = appears
    }

    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
        try await findElements(selector, appID: nil)
    }

    func findElements(_: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
        guard drawn, appears else { return [] }
        return [ElementInfo(
            id: "form.email", label: "Email address", type: .textField,
            frame: Rect(x: 0, y: 0, width: 200, height: 40), isVisible: visible
        )]
    }

    /// The miss's explanation starts with the app in front, so the field is drawn by then.
    func currentApp() async throws -> CurrentApp {
        drawn = true
        return CurrentApp(bundleID: "com.example.app", targetBundleID: "com.example.app")
    }
}

// swiftlint:enable multiline_arguments
