import AmooCore
@testable import AmooTools
import XCTest

/// A system dialog in front of the app ("Save Password?", another app's "isn't responding") is named in
/// the failing step, and with `dismiss_system_dialogs=true` answered with its harmless button and retried.
final class SystemDialogDismissalTests: XCTestCase {
    func testAFailedStepNamesAnIOSSystemSheet() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "assert_visible", arguments: ["id": "account.sign_out", "timeout_ms": "200"])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.contains(#""Save Password?" (Not Now, Save)"#), result.content)
        XCTAssertNotNil(result.structuredContent?.objectValue?["blocking_dialog"])
        let taps = await driver.taps
        XCTAssertTrue(taps.isEmpty, "naming a dialog never answers it")
    }

    func testOptInPressesNotNowAndRetries() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now"])
        XCTAssertNotNil(result.structuredContent?.objectValue?["dismissed_dialog"])
    }

    func testASheetUnderInvisibleWrappersIsStillAnswered() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, wrapsSheetInHiddenNodes: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now"])
    }

    /// Once the link that shows the sheet inside the app's tree drops, the app's tree is the application
    /// element and an unnamed container; only a read of Safari's view service, which draws it, finds it.
    func testASheetOnlyItsHostProcessShowsIsNamedAndAnswered() async {
        let named = await DriverToolExecutor(driver: DialogDriver(platform: .ios, dialog: .savePassword, hosted: true))
            .execute(toolName: "assert_visible", arguments: ["id": "account.sign_out", "timeout_ms": "200"])
        XCTAssertTrue(named.content.contains(#""Save Password?" (Not Now, Save)"#), named.content)

        let driver = DialogDriver(platform: .ios, dialog: .savePassword, hosted: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now"])
        let hostReads = await driver.hostReads
        XCTAssertGreaterThan(hostReads, 0)
    }

    func testAScreenWithoutASheetAnywhereIsAPlainMiss() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.missing", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertNil(result.structuredContent?.objectValue?["blocking_dialog"])
        let taps = await driver.taps
        XCTAssertTrue(taps.isEmpty)
    }

    func testTheAppsOwnAlertIsNamedButNeverAnswered() async {
        let driver = DialogDriver(platform: .ios, dialog: .appAlert)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError, "cancelling the app's alert would hide a behaviour change")
        XCTAssertTrue(result.content.contains(#"A dialog is in front: "Discard changes?""#), result.content)
        XCTAssertEqual(result.structuredContent?.objectValue?["blocking_dialog"]?.objectValue?["system"], .bool(false))
        let taps = await driver.taps
        XCTAssertTrue(taps.isEmpty)
    }

    /// SpringBoard draws Apple's account prompts, so one in the app's own tree is the app's.
    func testAnAppAlertTitledLikeAnAccountPromptIsLeftAlone() async {
        let driver = DialogDriver(platform: .ios, dialog: .appAccountAlert)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.structuredContent?.objectValue?["blocking_dialog"]?.objectValue?["system"], .bool(false))
        let taps = await driver.taps
        XCTAssertTrue(taps.isEmpty)
    }

    func testOnlyKnownAppleTitlesAreSystemPrompts() {
        for host in [nil, ApplePromptPolicy.safari] {
            let titles = ApplePromptPolicy.titles(for: host)
            XCTAssertTrue(ApplePromptPolicy.matches("Save Password?", titles))
            XCTAssertTrue(ApplePromptPolicy.matches("update password?", titles))
            XCTAssertFalse(ApplePromptPolicy.matches("Discard changes?", titles))
            XCTAssertFalse(ApplePromptPolicy.matches("Delete password?", titles))
        }
    }

    func testAnotherAppsANRIsWaitedOutButTheTargetsOwnIsNot() async {
        let foreign = DialogDriver(platform: .android, dialog: .anr("Pixel Launcher isn't responding"))
        let answered = await DriverToolExecutor(driver: foreign).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(answered.isError, answered.content)
        let foreignTaps = await foreign.taps
        XCTAssertEqual(foreignTaps, ["Wait"])

        let own = DialogDriver(platform: .android, dialog: .anr("Exampleapp isn't responding"))
        let refused = await DriverToolExecutor(driver: own).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(refused.isError)
        let ownTaps = await own.taps
        XCTAssertTrue(ownTaps.isEmpty, "the target app's own hang is a finding")
    }

    func testAPressDroppedWhileTheSheetAppearsIsMadeAgain() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, droppedPresses: 1)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now", "Not Now"])
    }

    func testTheHintNeverSuggestsTheSwitchTheCallAlreadyHas() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, droppedPresses: 10)
        let executor = DriverToolExecutor(driver: driver)
        await executor.setDismissSystemDialogsByDefault(true)
        let result = await executor.execute(
            toolName: "assert_visible", arguments: ["id": "account.sign_out", "timeout_ms": "200"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertTrue(
            result.content
                .contains("dismiss_system_dialogs is on, but it was still in front after amoo pressed Not Now"),
            result.content
        )
        XCTAssertFalse(result.content.contains("pass dismiss_system_dialogs=true"), result.content)
    }

    /// A selector miss throws before anything is sent; behind a sheet it is answered and the tap runs.
    func testATapWhoseSelectorMissesBehindASheetAnswersItAndTaps() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, ["Not Now", "Sign out"])
        let fields = result.structuredContent?.objectValue
        XCTAssertNotNil(fields?["dismissed_dialog"])
        XCTAssertNotNil(fields?["stage_ms"]?.objectValue?["system_dialog"], "\(fields ?? [:])")
    }

    func testAThrownSelectorMissIsNotAnsweredWithoutTheSwitch() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "timeout_ms": "200"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.structuredContent?.objectValue?["dispatch_status"], .string("not_dispatched"))
        XCTAssertTrue(result.content.contains("pass dismiss_system_dialogs=true"), result.content)
        let taps = await driver.taps
        XCTAssertTrue(taps.isEmpty)
    }

    /// The companion throws `commandFailed` for a swipe it could not send while a sheet holds the front.
    func testASwipeTheCompanionCouldNotSendBehindASheetIsAnsweredAndRetried() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "swipe_in_direction",
            arguments: ["direction": "up", "dismiss_system_dialogs": "true"]
        )
        XCTAssertFalse(result.isError, result.content)
        let (taps, swipes) = await (driver.taps, driver.swipes)
        XCTAssertEqual(taps, ["Not Now"])
        XCTAssertEqual(swipes, 1)
        XCTAssertNotNil(result.structuredContent?.objectValue?["dismissed_dialog"])
    }

    func testASwipeWhoseElementIsNeverFoundIsNotDispatchedAndTimed() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "swipe_in_direction",
            arguments: ["direction": "left", "element_id": "row.missing"]
        )
        XCTAssertTrue(result.isError)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["dispatch_status"], .string("not_dispatched"), result.content)
        XCTAssertEqual(fields?["failure_kind"], .string("selector_miss"))
        XCTAssertNotEqual(fields?["last_successful_stage"], .string("host_dispatch_started"))
        XCTAssertNotNil(fields?["stage_ms"]?.objectValue?["total"], "\(fields ?? [:])")
        let swipes = await driver.swipes
        XCTAssertEqual(swipes, 0)
    }

    func testASwipeReportsStageTimings() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "swipe_in_direction", arguments: ["direction": "up"])
        XCTAssertFalse(result.isError, result.content)
        let stages = result.structuredContent?.objectValue?["stage_ms"]?.objectValue
        XCTAssertNotNil(stages?["run"])
        XCTAssertNotNil(stages?["total"])
    }

    /// "pressed" only after a press was sent: a press that failed to send says so instead.
    func testTheHintSaysPressedOnlyAfterAPressWasSent() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, pressesFail: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_visible",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertFalse(result.content.contains("after amoo pressed"), result.content)
        XCTAssertTrue(
            result.content.contains("amoo did not press Not Now: its press could not be sent"),
            result.content
        )
    }

    /// The dismissal's look for a dialog already found none, so the failure's diagnosis does not look again.
    func testAMissWithTheSwitchOnLooksForADialogOnce() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element",
            arguments: ["id": "account.missing", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("element_not_found"), result.content)
        let hostReads = await driver.hostReads
        XCTAssertEqual(hostReads, 1)
    }

    /// After a system sheet closes, the app's tree can show only the application element for a moment;
    /// an element swipe keeps looking for its element instead of failing on the first miss.
    func testASwipeKeepsLookingForAnElementNotThereYet() async {
        let driver = DialogDriver(platform: .ios, dialog: nil, swipeMissesBeforeFound: 3)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "swipe_in_direction", arguments: ["direction": "left", "element_id": "account.sign_out"]
        )
        XCTAssertFalse(result.isError, result.content)
        let swipes = await driver.swipes
        XCTAssertEqual(swipes, 1)
    }

    func testASwipeStopsLookingAtItsTimeout() async {
        let driver = DialogDriver(platform: .ios, dialog: nil)
        let clock = ContinuousClock()
        let started = clock.now
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "swipe_in_direction",
            arguments: ["direction": "left", "element_id": "row.missing", "timeout_ms": "500"]
        )
        XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("element_not_found"), result.content)
        XCTAssertLessThan(started.duration(to: clock.now), .seconds(2))
    }

    /// A look for a dialog that ran out of time is not "none found": the failure's diagnosis still
    /// looks, and names the sheet, on a host too busy for the first look.
    func testALookThatRanOutOfTimeStillLetsTheDiagnosisNameTheSheet() async {
        let driver = DialogDriver(platform: .ios, dialog: .savePassword, slowFullReads: 1)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element",
            arguments: ["id": "account.sign_out", "timeout_ms": "200", "dismiss_system_dialogs": "true"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertNotNil(result.structuredContent?.objectValue?["blocking_dialog"], result.content)
    }

    func testOwnershipIgnoresGenericPackageSegments() {
        let dialog = BlockingSystemDialog(title: "Android System isn't responding", actions: [])
        XCTAssertFalse(dialog.belongs(to: "com.exampleapp.android.qa"))
        XCTAssertTrue(
            BlockingSystemDialog(title: "Exampleapp isn't responding", actions: [])
                .belongs(to: "com.exampleapp.android.qa")
        )
    }
}
