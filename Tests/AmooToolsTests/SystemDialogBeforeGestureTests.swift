import AmooCore
@testable import AmooTools
import XCTest

/// With `dismiss_system_dialogs` on, a gesture that names no element answers a system dialog in front
/// before it is sent, as `tap_element` does: a pull to refresh under "Save Password?" lands on the
/// sheet, reports success, and leaves the sheet up for the next check.
final class SystemDialogBeforeGestureTests: XCTestCase {
    func testASheetInFrontIsAnsweredBeforeASwipe() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "swipe_in_direction",
            arguments: ["direction": "down", "distance": "400", "duration_ms": "800", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let (taps, swipes) = await (driver.taps, driver.swipes)
        XCTAssertEqual(taps, ["Not Now"])
        XCTAssertEqual(swipes, 1)
        let fields = result.structuredContent?.objectValue
        XCTAssertNotNil(fields?["dismissed_dialog"], "\(fields ?? [:])")
        XCTAssertEqual(fields?["dismissed_dialog_when"], .string("before_gesture"))
        XCTAssertEqual(fields?["system_dialog_precheck"]?.objectValue?["result"], .string("answered"))
    }

    func testAGestureWithNothingInFrontReportsTheLookAndIsSent() async {
        let driver = DialogDriver(platform: .ios, dialog: nil, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "swipe_in_direction", arguments: ["direction": "up", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let swipes = await driver.swipes
        XCTAssertEqual(swipes, 1)
        let precheck = result.structuredContent?.objectValue?["system_dialog_precheck"]?.objectValue
        XCTAssertEqual(precheck?["result"], .string("none_found"), "\(precheck ?? [:])")
        XCTAssertNotNil(precheck?["ms"])
    }

    func testWithoutTheSwitchAGestureDoesNotLook() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        _ = await DriverToolExecutor(driver: driver)
            .execute(toolName: "swipe_in_direction", arguments: ["direction": "up"])
        let (taps, hostReads) = await (driver.taps, driver.hostReads)
        XCTAssertEqual(taps, [])
        XCTAssertEqual(hostReads, 0)
    }

    func testASwipeUnderASheetThatStaysIsRefusedNotSent() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, droppedPresses: 10, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "swipe_in_direction", arguments: ["direction": "down", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError)
        let swipes = await driver.swipes
        XCTAssertEqual(swipes, 0)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["code"], .string("system_dialog_in_front"), result.content)
        XCTAssertEqual(fields?["dispatch_status"], .string("not_dispatched"))
        XCTAssertEqual(fields?["system_dialog_precheck"]?.objectValue?["result"], .string("refused"))
    }

    /// A coordinate tap on the sheet's own button is aimed at the sheet, so the sheet is not answered
    /// for it first.
    func testATapInsideTheSheetIsLeftAlone() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap", arguments: ["x": "330", "y": "905", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Save"])
    }

    func testAnAppAlertIsNeverAnswered() async {
        let driver = DialogDriver(platform: .ios, dialog: .appAlert, appBehind: true)
        _ = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap", arguments: ["x": "100", "y": "100", "dismiss_system_dialogs": "true"]
        )
        let taps = await driver.taps
        XCTAssertFalse(taps.contains("Cancel"), "\(taps)")
    }
}
