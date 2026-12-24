import AmooCore
@testable import AmooTools
import XCTest

/// With `dismiss_system_dialogs` on, `tap_element` answers a system dialog it finds in front before it
/// taps, since a tap the dialog absorbs reports `completed` and is never sent again.
final class SystemDialogBeforeTapTests: XCTestCase {
    /// An app button behind the sheet with the same label, or a hidden or disabled one, is never pressed.
    func testDismissalRequiresAnEnabledVisibleDescendant() {
        let frame = Rect(x: 0, y: 0, width: 200, height: 200)
        let outside = ViewNode(id: "behind", label: "Cancel", type: .button, frame: frame)
        var button = ViewNode(id: "inside", label: "Not Now", type: .button, frame: frame)
        func candidate(_ child: ViewNode) -> ElementInfo? {
            let sheet = ViewNode(id: "", label: "Save Password?", type: .sheet, frame: frame, children: [child])
            return BlockingSystemDialog.findIOS(in: ViewNode(id: "", children: [outside, sheet]))?.harmlessButton
        }
        XCTAssertEqual(candidate(button)?.id, "inside")
        button.isVisible = false
        XCTAssertNil(candidate(button))
        button.isVisible = true
        button.isEnabled = false
        XCTAssertNil(candidate(button))
    }

    /// "Save Password?" covers the bottom half; a tap on a control above it would be absorbed by the
    /// sheet's backdrop yet report completed. The sheet is answered first and the control tapped once.
    func testASheetInFrontIsAnsweredBeforeTheTap() async {
        for mode in ["full", "compact"] {
            let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
            let result = await DriverToolExecutor(driver: driver).execute(
                toolName: "tap_element",
                arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true", "response_mode": mode]
            )
            XCTAssertFalse(result.isError, result.content)
            let taps = await driver.taps
            XCTAssertEqual(taps, ["Not Now", "Sign out"], mode)
            let fields = result.structuredContent?.objectValue
            XCTAssertNotNil(fields?["dismissed_dialog"], "\(mode): \(fields ?? [:])")
            XCTAssertEqual(fields?["dismissed_dialog_when"], .string("before_gesture"), mode)
            if mode == "full" {
                XCTAssertTrue(result.content.contains("before the gesture"), result.content)
                XCTAssertNotNil(fields?["stage_ms"]?.objectValue?["system_dialog_precheck"], "\(fields ?? [:])")
            }
        }
    }

    /// Nothing is in front once the sheet closed by itself, so the tap goes ahead with nothing pressed.
    func testASheetThatClosesBeforeThePressLetsTheTapThrough() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true, beforePress: .sheetCloses)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Sign out"])
        XCTAssertNil(result.structuredContent?.objectValue?["dismissed_dialog"], "amoo answered nothing")
    }

    /// A read that fails says nothing about the sheet, so the tap is refused rather than sent onto it.
    func testAnUnreadableSheetIsNotPressedAndRefusesTheTap() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true, beforePress: .readFails)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("system_dialog_in_front"))
        XCTAssertTrue(result.content.contains("amoo could not press Not Now"), result.content)
        let taps = await driver.taps
        XCTAssertTrue(taps.isEmpty)
    }

    func testWithoutTheSwitchTheTapIsSentAsToday() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "tap_element", arguments: ["id": "account.sign_out"])
        XCTAssertFalse(result.isError, result.content)
        let (taps, hostReads) = await (driver.taps, driver.hostReads)
        XCTAssertEqual(taps, ["Sign out"])
        XCTAssertEqual(hostReads, 0)
        XCTAssertNil(result.structuredContent?.objectValue?["dismissed_dialog"])
    }

    /// A step's own `dismiss_system_dialogs=false` overrides the flow's default, for an app alert that
    /// shares an Apple prompt's title.
    func testAStepCanTurnTheSwitchOffUnderAFlowDefault() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        let executor = DriverToolExecutor(driver: driver)
        await executor.setDismissSystemDialogsByDefault(true)
        _ = await executor.execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "false"]
        )
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Sign out"])
    }

    /// A sheet that keeps ignoring presses is pressed twice; the tap is then refused rather than sent
    /// onto it, and nothing answers it again in the same call.
    func testATapUnderASheetThatStaysIsRefusedNotSent() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, droppedPresses: 10, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now", "Not Now"], result.content)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["code"], .string("system_dialog_in_front"), result.content)
        XCTAssertEqual(fields?["dispatch_status"], .string("not_dispatched"))
        XCTAssertNotNil(fields?["blocking_dialog"])
        XCTAssertNil(fields?["dismissed_dialog"], "a dialog still in front was not answered")
        XCTAssertTrue(result.content.contains("stayed in front after amoo pressed Not Now"), result.content)
    }

    /// An app button labelled like one of the sheet's, outside the sheet, is not the sheet's own.
    func testAnAppButtonSharingASheetLabelStillGetsTheSheetAnswered() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.save", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now", "Save"])
    }

    func testASelectorScopedToAnotherAppIsLeftAlone() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        _ = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element",
            arguments: ["id": "account.sign_out", "bundle_id": "com.example.other", "dismiss_system_dialogs": "true"]
        )
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Sign out"])
    }

    /// The answer is reported on the failure that follows it, and the miss does not answer again. The
    /// budget is roomy so a slow machine finishes the answer inside it: the look after the answer is
    /// short anyway (about 2 s here), but CI's coverage build took 11 s and ran out of an 8 s budget.
    /// How long the look takes is `testTheLookAfterAnAnswerIsShortAndTimed`'s concern.
    func testATargetGoneAfterTheAnswerStillReportsIt() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true, appLeavesWithDialog: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element",
            arguments: ["id": "account.sign_out", "timeout_ms": "30000", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["code"], .string("element_not_found"), result.content)
        XCTAssertEqual(fields?["dispatch_status"], .string("not_dispatched"))
        XCTAssertEqual(fields?["dismissed_dialog_when"], .string("before_gesture"))
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now"])
    }

    /// The target was on screen a moment before the answer, so the look after it is short, not a second
    /// timeout_ms; the miss still says what the answer cost.
    func testTheLookAfterAnAnswerIsShortAndTimed() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true, appLeavesWithDialog: true)
        let clock = ContinuousClock()
        let started = clock.now
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element",
            arguments: ["id": "account.sign_out", "timeout_ms": "8000", "dismiss_system_dialogs": "true"]
        )
        XCTAssertLessThan(started.duration(to: clock.now), .seconds(6), result.content)
        let stages = result.structuredContent?.objectValue?["stage_ms"]?.objectValue ?? [:]
        XCTAssertNotNil(stages["system_dialog_precheck"], "\(stages)")
    }

    func testARefusalSaysWhatTheDialogCheckCost() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, droppedPresses: 10, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        let stages = result.structuredContent?.objectValue?["stage_ms"]?.objectValue ?? [:]
        XCTAssertNotNil(stages["system_dialog_precheck"], "\(stages)")
    }

    /// A tap with no dialog in front says the check looked and found none, so a report tells that apart
    /// from a check that never ran.
    func testAPlainTapReportsTheCheckFoundNothing() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let check = result.structuredContent?.objectValue?["system_dialog_precheck"]?.objectValue ?? [:]
        XCTAssertEqual(check["result"], .string("none_found"), "\(check)")
        XCTAssertEqual(check["host_state"], .string("notRunning"), "\(check)")
        XCTAssertNotNil(check["springboard_read_ms"])
        XCTAssertEqual(check["looked_in"], .array([.string("hierarchy"), .string("springboard")]), "\(check)")
    }

    func testWithoutTheSwitchNoCheckIsReported() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "tap_element", arguments: ["id": "account.sign_out"])
        XCTAssertNil(result.structuredContent?.objectValue?["system_dialog_precheck"])
    }

    /// Without the hittable check's read there is nothing to look in; the result says the check was skipped.
    func testASkippedCheckIsReported() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element",
            arguments: [
                "id": "account.sign_out", "check_hittable": "false", "check_effect": "false",
                "dismiss_system_dialogs": "true"
            ]
        )
        let check = result.structuredContent?.objectValue?["system_dialog_precheck"]?.objectValue ?? [:]
        XCTAssertEqual(check["result"], .string("skipped_no_hierarchy"), "\(check)")
    }

    /// The hierarchy read does not show a sheet Safari's view service draws over the app while the app's
    /// tree is intact; the check reads that process, while it runs, and answers the sheet before the tap.
    func testASheetOnlyItsHostShowsIsAnsweredBeforeTheTap() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true, sheetOnlyInHost: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let (taps, hostReads) = await (driver.taps, driver.hostReads)
        XCTAssertEqual(taps, ["Not Now", "Sign out"])
        XCTAssertGreaterThan(hostReads, 0)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["dismissed_dialog_when"], .string("before_gesture"))
        let check = fields?["system_dialog_precheck"]?.objectValue ?? [:]
        XCTAssertEqual(check["result"], .string("answered"), "\(check)")
        XCTAssertEqual(check["host_state"], .string("suspended"), "a view service runs in the background")
    }

    /// The host in the foreground with no sheet readable yet means the sheet is on its way: the check reads
    /// it again until the sheet shows, answers it, then taps once.
    func testASheetOnItsWayIsWaitedForAndAnsweredBeforeTheTap() async {
        let driver = DialogDriver(
            platform: .ios, dialog: nil, appBehind: true, sheetOnlyInHost: true, sheetArrivesAfterHostReads: 3
        )
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now", "Sign out"])
        let check = result.structuredContent?.objectValue?["system_dialog_precheck"]?.objectValue ?? [:]
        XCTAssertEqual(check["result"], .string("answered"), "\(check)")
        XCTAssertNotNil(check["waited_for_sheet_ms"], "\(check)")
    }

    /// A host that stays in the foreground without a sheet is waited for no longer than the bound, then the
    /// tap goes ahead.
    func testAHostThatNeverShowsASheetDelaysTheTapOnlyBriefly() async {
        let driver = DialogDriver(platform: .ios, dialog: nil, hostRunsWithoutSheet: true)
        let clock = ContinuousClock()
        let started = clock.now
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        XCTAssertLessThan(started.duration(to: clock.now), .seconds(4))
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Sign out"])
        let check = result.structuredContent?.objectValue?["system_dialog_precheck"]?.objectValue ?? [:]
        XCTAssertEqual(check["result"], .string("none_found"), "\(check)")
        XCTAssertEqual(check["host_state"], .string("running"), "\(check)")
        XCTAssertEqual(check["host_elements"], .int(1), "the last read of the host is counted")
    }

    /// With the sheet's host not running, a tap costs one state query and no read of it.
    func testNoHostReadWhileTheSheetsHostIsNotRunning() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        _ = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        let hostReads = await driver.hostReads
        XCTAssertEqual(hostReads, 0)
    }

    /// A field inside an Apple sheet belongs to it; the same label on the app's own screen does not.
    func testElementsInsideTheSheetNodeAreItsOwn() throws {
        let fieldFrame = Rect(x: 20, y: 600, width: 400, height: 44)
        let field = ViewNode(id: "", label: "Password", type: .textField, frame: fieldFrame)
        let buttonFrame = Rect(x: 20, y: 880, width: 180, height: 50)
        let notNow = ViewNode(id: "", label: "Not Now", type: .button, frame: buttonFrame)
        let sheet = ViewNode(
            id: "",
            label: "Sign in to Apple Account",
            type: .sheet,
            frame: Rect(x: 0, y: 500, width: 440, height: 456),
            children: [field, notNow]
        )
        let dialog = try XCTUnwrap(BlockingSystemDialog.findIOS(in: ViewNode(id: "app", children: [sheet])))
        let inside = ElementInfo(id: "", label: "Password", type: .textField, frame: fieldFrame)
        let appFrame = Rect(x: 20, y: 100, width: 400, height: 44)
        let outside = ElementInfo(id: "", label: "Password", type: .textField, frame: appFrame)
        XCTAssertTrue(dialog.owns(inside))
        XCTAssertFalse(dialog.owns(outside))
    }

    /// A step that taps the sheet's own button answers it itself.
    func testTappingTheSheetsOwnButtonIsLeftToTheStep() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["label": "Not Now", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now"])
        XCTAssertNil(result.structuredContent?.objectValue?["dismissed_dialog_when"])
    }

    func testTheAppsOwnAlertIsNotAnsweredBeforeATap() async {
        let driver = DialogDriver(platform: .ios, dialog: .appAlert, appBehind: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Sign out"])
    }

    /// Android: another app's ANR is waited out before the tap; a step that taps the ANR's own button,
    /// or the target app's own ANR, is left alone.
    func testAndroidAnswersAnotherAppsANRBeforeATapOnly() async {
        let launcher = DialogDriver.Dialog.anr("Pixel Launcher isn't responding")
        let foreign = DialogDriver(platform: .android, dialog: launcher, appBehind: true)
        let answered = await DriverToolExecutor(driver: foreign).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(answered.isError, answered.content)
        let foreignTaps = await foreign.taps
        XCTAssertEqual(foreignTaps, ["Wait", "Sign out"])

        let explicit = DialogDriver(platform: .android, dialog: launcher, appBehind: true)
        _ = await DriverToolExecutor(driver: explicit).execute(
            toolName: "tap_element", arguments: ["id": "aerr_close", "dismiss_system_dialogs": "true"]
        )
        let explicitTaps = await explicit.taps
        XCTAssertEqual(explicitTaps, ["Close app"])

        let own = DialogDriver(platform: .android, dialog: .anr("Exampleapp isn't responding"), appBehind: true)
        _ = await DriverToolExecutor(driver: own).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "dismiss_system_dialogs": "true"]
        )
        let ownTaps = await own.taps
        XCTAssertEqual(ownTaps, ["Sign out"], "the target app's own hang is a finding")
    }

    func testBlockingSystemDialogFoundInAHierarchy() {
        let notNowFrame = Rect(x: 20, y: 880, width: 180, height: 50)
        let notNow = ViewNode(id: "", label: "Not Now", type: .button, frame: notNowFrame)
        let sheetFrame = Rect(x: 0, y: 500, width: 440, height: 456)
        let sheet = ViewNode(id: "", label: "Save Password?", type: .sheet, frame: sheetFrame, children: [notNow])
        let root = ViewNode(id: "app", frame: Rect(x: 0, y: 0, width: 440, height: 956), children: [sheet])
        let dialog = BlockingSystemDialog.findIOS(in: root)
        XCTAssertEqual(dialog?.title, "Save Password?")
        XCTAssertEqual(dialog?.harmlessButton?.label, "Not Now")
        XCTAssertNotNil(dialog?.frame)
        var hidden = sheet
        hidden.isVisible = false
        XCTAssertNil(BlockingSystemDialog.findIOS(in: ViewNode(id: "app", children: [hidden])))
    }
}
