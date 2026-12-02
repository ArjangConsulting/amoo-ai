import AmooCore
@testable import AmooTools
import XCTest

/// A call whose failure nothing acts on (an optional flow step) returns when its own work ends: it
/// answers no system dialog to run again and makes no reads to explain the miss, and says so.
final class FailureFollowUpTests: XCTestCase {
    private let arguments = ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]

    func testASkippedFollowUpAnswersNoDialogAndExplainsNothing() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword)
        let result = await FailureFollowUp.$skipped.withValue(true) {
            await DriverToolExecutor(driver: driver).execute(toolName: "tap_element", arguments: arguments)
        }

        XCTAssertTrue(result.isError)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["failure_follow_up"], .string("skipped"))
        XCTAssertNil(fields?["dismissed_dialog"])
        XCTAssertNil(fields?["blocking_dialog"])
        XCTAssertNil(fields?["available_controls"])
        let taps = await driver.taps
        XCTAssertTrue(taps.isEmpty, "no dialog is answered after the failure")
    }

    func testByDefaultAFailedStepStillAnswersTheDialogAndRetries() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "assert_visible", arguments: arguments)

        XCTAssertNil(result.structuredContent?.objectValue?["failure_follow_up"])
        XCTAssertNotNil(result.structuredContent?.objectValue?["dismissed_dialog"])
    }

    func testASkippedFollowUpLeavesASuccessUnmarked() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        let result = await FailureFollowUp.$skipped.withValue(true) {
            await DriverToolExecutor(driver: driver)
                .execute(toolName: "get_screen_context", arguments: [:])
        }

        XCTAssertNil(result.structuredContent?.objectValue?["failure_follow_up"])
    }
}
