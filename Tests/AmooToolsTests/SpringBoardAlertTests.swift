import AmooCore
@testable import AmooTools
import XCTest

/// An alert SpringBoard draws over the app ("Apple Account Verification") is never in the app's own
/// tree; the failing step still names it, and `dismiss_system_dialogs` answers it with Not Now.
final class SpringBoardAlertTests: XCTestCase {
    private let alert = #""Apple Account Verification" (Not Now, Settings)"#

    func testAFailedStepNamesTheAlert() async {
        let driver = DialogDriver(platform: .ios, dialog: .accountVerification, appBehind: true)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "assert_visible", arguments: ["id": "account.missing", "timeout_ms": "200"])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.contains("A system dialog is in front: \(alert)"), result.content)
        let dialog = result.structuredContent?.objectValue?["blocking_dialog"]?.objectValue
        XCTAssertEqual(dialog?["system"], .bool(true))
        let taps = await driver.taps
        XCTAssertTrue(taps.isEmpty, "naming a dialog never answers it")
    }

    func testAnUnmetTapExpectationNamesTheAlertInsteadOfGuessing() async {
        let driver = DialogDriver(
            platform: .ios, dialog: .accountVerification, droppedPresses: 10, appBehind: true
        )
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "tap_element", arguments: [
            "id": "account.sign_out", "expect_id": "welcome.title", "expect_timeout_ms": "200"
        ])
        XCTAssertTrue(result.content.contains("A system dialog is in front: \(alert)"), result.content)
        XCTAssertFalse(result.content.contains("a window the companion cannot read"), result.content)
    }

    func testDismissalPressesNotNowAndNeverSettings() async {
        let driver = DialogDriver(platform: .ios, dialog: .accountVerification)
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "assert_visible", arguments: [
            "id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"
        ])
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now"])
    }

    func testATapAnswersTheAlertBeforeItIsSent() async {
        let driver = DialogDriver(platform: .ios, dialog: .accountVerification, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now", "Sign out"])
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["dismissed_dialog_when"], .string("before_gesture"))
    }

    func testAnAppIDSharingAWordWithThePromptDoesNotMakeItTheAppsOwn() {
        let dialog = BlockingSystemDialog(title: "Apple Account Verification", actions: ["Not Now", "Settings"])
        XCTAssertFalse(dialog.belongs(to: "com.example.account"))
    }

    func testTheAccountPromptTitlesAreSystemPrompts() {
        for title in ["Apple Account Verification", "Apple Account Required", "Apple ID Verification"] {
            XCTAssertFalse(ApplePromptPolicy.matches(title, ApplePromptPolicy.titles(for: nil)), title)
            XCTAssertTrue(
                ApplePromptPolicy.matches(title, ApplePromptPolicy.titles(for: ApplePromptPolicy.springboard)), title
            )
        }
    }
}
