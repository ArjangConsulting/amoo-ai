import AmooCore
@testable import AmooTools
import XCTest

/// `dismiss_keyboard` never submits by default; `method=return` taps the keyboard's own return key.
final class DismissKeyboardMethodTests: XCTestCase {
    func testWithoutADismissControlItRefusesAndNamesMethodReturn() async {
        let driver = KeyboardDriver(platform: .ios)
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "dismiss_keyboard", arguments: [:])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.contains("method=return"), result.content)
        let actions = await driver.actions
        XCTAssertTrue(actions.isEmpty)
    }

    func testMethodReturnTapsTheKeyboardsReturnKeyNotAnAppButton() async {
        let driver = KeyboardDriver(platform: .ios)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "dismiss_keyboard", arguments: ["method": "return"])
        XCTAssertFalse(result.isError, result.content)
        let actions = await driver.actions
        XCTAssertEqual(actions, ["tap 383.0,856.0"], "the 'search' key, not the app's Done button")
        XCTAssertEqual(result.structuredContent?.objectValue?["postcondition_verified"], .bool(true))
    }

    /// A long result list can fill the screen read before the keyboard; the key is then asked for by its
    /// identifier, since a hardware Return leaves a SwiftUI search keyboard up.
    func testAReturnKeyMissingFromTheScreenReadIsFoundByItsIdentifier() async {
        let driver = KeyboardDriver(platform: .ios, keyMissingFromFullRead: true)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "dismiss_keyboard", arguments: ["method": "return"])
        XCTAssertFalse(result.isError, result.content)
        let actions = await driver.actions
        XCTAssertEqual(actions, ["tap 383.0,856.0"], "the keyboard's own key, not a hardware Return")
        XCTAssertEqual(result.structuredContent?.objectValue?["return_method"], .string("keyboard_key"))
    }

    /// A keyboard still settling can lack its keys for a moment; the lookup waits for the key rather
    /// than sending a hardware Return, which left a SwiftUI search keyboard up every time.
    func testAReturnKeyThatAppearsLateIsStillTapped() async {
        let driver = KeyboardDriver(platform: .ios, keyMissingForReads: 6)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "dismiss_keyboard", arguments: ["method": "return"])
        XCTAssertFalse(result.isError, result.content)
        let actions = await driver.actions
        XCTAssertEqual(actions, ["tap 383.0,856.0"])
        XCTAssertEqual(result.structuredContent?.objectValue?["return_method"], .string("keyboard_key"))
    }

    /// The first read after the companion starts can report the keyboard's key not visible while the
    /// keyboard is up: the sole key-shaped button with a frame is still tapped, not a hardware Return.
    func testAReturnKeyReportedNotVisibleIsStillTapped() async {
        let driver = KeyboardDriver(platform: .ios, keyReportedHidden: true)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "dismiss_keyboard", arguments: ["method": "return"])
        XCTAssertFalse(result.isError, result.content)
        let actions = await driver.actions
        XCTAssertEqual(actions, ["tap 383.0,856.0"], "the key at its frame's centre, not the app's icon")
        XCTAssertEqual(result.structuredContent?.objectValue?["return_method"], .string("keyboard_key"))
    }

    /// Two keys reported not visible are ambiguous: neither is tapped on a guess.
    func testTwoReturnKeysReportedNotVisibleAreNotGuessedBetween() {
        let frame = Rect(x: 0, y: 800, width: 100, height: 50)
        let keys = [
            ElementInfo(id: "Search", label: "search", type: .button, frame: frame, isVisible: false),
            ElementInfo(id: "Go", label: "go", type: .button, frame: frame, isVisible: false)
        ]
        XCTAssertNil(DriverToolExecutor.soleReturnKey(keys))
        XCTAssertEqual(DriverToolExecutor.soleReturnKey([keys[0]])?.id, "Search")
        let unframed = ElementInfo(id: "Search", label: "search", type: .button, isVisible: false)
        XCTAssertNil(DriverToolExecutor.soleReturnKey([unframed]), "no frame to tap")
    }

    /// When no return key is found and a hardware Return is sent, the result shows what the screen read
    /// held that looked like one, so a missing key reads apart from a mislabelled one.
    func testAHardwareReturnSaysWhatTheLookupSaw() async {
        let driver = KeyboardDriver(platform: .ios, keyMissingForReads: .max)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "dismiss_keyboard", arguments: ["method": "return"])
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["return_method"], .string("hardware_return"), result.content)
        let candidates = fields?["return_key_candidates"]?.objectValue
        XCTAssertNotNil(candidates?["elements_read"], "\(fields ?? [:])")
        let matches = candidates?["matches"]?.arrayValue?.compactMap { $0.objectValue?["id"]?.stringValue }
        XCTAssertEqual(matches, ["Done", "search.icon"], "near misses are listed; the missing key is not")
    }

    /// The hide animation can outlast a quick check: a keyboard still up for a second is waited out.
    func testAKeyboardStillHidingIsWaitedForAndTimed() async {
        let driver = KeyboardDriver(platform: .ios, visibleReadsAfterAction: 3)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "dismiss_keyboard", arguments: ["method": "return"])
        XCTAssertFalse(result.isError, result.content)
        let stages = result.structuredContent?.objectValue?["stage_ms"]?.objectValue
        for stage in ["find", "gesture", "confirm", "total"] {
            XCTAssertNotNil(stages?[stage], "\(stage): \(stages ?? [:])")
        }
    }

    /// The key was sent, so the failure is `completed` with the postcondition unmet, not `unknown`.
    func testAKeyboardThatStaysUpWasStillDispatched() async {
        let driver = KeyboardDriver(platform: .ios, visibleReadsAfterAction: .max)
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "dismiss_keyboard", arguments: ["method": "return"])
        XCTAssertTrue(result.isError)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["dispatch_status"], .string("completed"), result.content)
        XCTAssertEqual(fields?["postcondition_verified"], .bool(false))
        XCTAssertEqual(fields?["keyboard_visible"], .bool(true))
        XCTAssertGreaterThan(fields?["keyboard_checks"]?.intValue ?? 0, 3)
        XCTAssertNotNil(fields?["stage_ms"]?.objectValue?["confirm"])
        let actions = await driver.actions
        XCTAssertEqual(actions.count, 1, "no further action")
    }

    func testAndroidUsesBackWithoutAnOptIn() async {
        let driver = KeyboardDriver(platform: .android)
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "dismiss_keyboard", arguments: [:])
        XCTAssertFalse(result.isError, result.content)
        let actions = await driver.actions
        XCTAssertEqual(actions, ["back"])
    }
}

/// A keyboard that closes on any of the dismissal actions, next to an app "Done" button.
actor KeyboardDriver: PlatformDriver {
    private let platform: Platform
    private var visible = true
    private(set) var actions: [String] = []
    /// Reads that still show the keyboard after the action, as its hide animation runs.
    private var visibleReadsAfterAction: Int

    /// A read of the whole screen leaves the keyboard's Search key out, as a capture filled by a long list.
    private let keyMissingFromFullRead: Bool

    /// Reads, of any kind, that leave the keyboard's keys out, as a keyboard still settling does.
    private var keyMissingForReads: Int

    /// The keyboard's keys come back not visible, as on the first read after the companion starts.
    private let keyReportedHidden: Bool

    init(
        platform: Platform,
        visibleReadsAfterAction: Int = 0,
        keyMissingFromFullRead: Bool = false,
        keyMissingForReads: Int = 0,
        keyReportedHidden: Bool = false
    ) {
        self.platform = platform
        self.visibleReadsAfterAction = visibleReadsAfterAction
        self.keyMissingFromFullRead = keyMissingFromFullRead
        self.keyMissingForReads = keyMissingForReads
        self.keyReportedHidden = keyReportedHidden
    }

    func deviceInfo() async throws -> DeviceInfo {
        DeviceInfo(id: "device", name: "Device", platform: platform, osVersion: "27.0", state: .booted)
    }

    func isKeyboardVisible() async throws -> Bool {
        guard !visible, visibleReadsAfterAction > 0 else { return visible }
        visibleReadsAfterAction -= 1
        return true
    }

    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
        let all = [
            ElementInfo(
                id: "Done", label: "Done", type: .button, frame: Rect(x: 340, y: 60, width: 50, height: 30)
            ),
            ElementInfo(
                id: "Search",
                label: "search",
                type: .button,
                frame: Rect(x: 329, y: 828, width: 108, height: 56),
                isVisible: !keyReportedHidden
            ),
            ElementInfo(
                id: "search.icon",
                label: "Search",
                type: .image,
                frame: Rect(x: 20, y: 120, width: 20, height: 20),
                isVisible: !keyReportedHidden
            )
        ]
        let settling = keyMissingForReads > 0
        keyMissingForReads -= 1
        let read = settling || (keyMissingFromFullRead && selector == ElementSelector())
            ? all.filter { $0.id != "Search" } : all
        return read.filter { element in
            (selector.label.map { $0 == element.label } ?? true) && (selector.id.map { $0 == element.id } ?? true)
        }
    }

    func tap(at point: Point) async throws {
        actions.append("tap \(point.x),\(point.y)")
        visible = false
    }

    func pressBack() async throws {
        actions.append("back")
        visible = false
    }

    func pressKey(_: KeyboardKey, modifiers _: Set<KeyModifier>) async throws {
        actions.append("hardware return")
        visible = false
    }
}
