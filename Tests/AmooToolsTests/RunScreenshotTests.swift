import AmooCore
@testable import AmooTools
import Foundation
import StudioProtocol
import XCTest

/// A screen with one button, `account.sign_out`, that hands out a small fixed image.
private actor ScreenDriver: PlatformDriver {
    private(set) var captures = 0
    private(set) var taps = 0

    func deviceInfo() async throws -> DeviceInfo {
        DeviceInfo(id: "device", name: "Device", platform: .ios, osVersion: "27", state: .booted)
    }

    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
        let frame = Rect(x: 20, y: 300, width: 400, height: 50)
        let button = ElementInfo(id: "account.sign_out", label: "Sign out", type: .button, frame: frame)
        return selector.id.map { $0 == button.id } ?? true ? [button] : []
    }

    func tap(at _: Point) async throws {
        taps += 1
    }

    func takeScreenshot(format _: ImageFormat) async throws -> ScreenshotData {
        try await takeScreenshot(ScreenshotRequestOptions())
    }

    func takeScreenshot(_: ScreenshotRequestOptions) async throws -> ScreenshotData {
        captures += 1
        return ScreenshotData(bytes: [0x89, 0x50, 0x4E, 0x47], appliedScale: 1)
    }
}

/// `amoo device` saves screens to the run's folder: a failed call's screen, and with
/// `screenshots=actions` the screen before every action.
final class RunScreenshotTests: XCTestCase {
    private var runID = ""
    private var folder: URL {
        FileManager.default.temporaryDirectory.appending(path: "amoo-screenshots/\(runID)")
    }

    override func setUp() {
        super.setUp()
        runID = UUID().uuidString
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func executor(_ driver: ScreenDriver, _ capture: ScreenshotCapture) -> DriverToolExecutor {
        DriverToolExecutor(driver: driver, run: RunCapture(runID: runID, screenshots: capture))
    }

    private func saved() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func testAFailedTapKeepsTheScreenItLeftInTheRunsFolder() async throws {
        let driver = ScreenDriver()
        let result = await executor(driver, .failures).execute(
            toolName: "tap_element", arguments: ["id": "account.missing", "timeout_ms": "100"]
        )
        XCTAssertTrue(result.isError, result.content)
        let path = try XCTUnwrap(result.structuredContent?.objectValue?["failure_screenshot"]?.stringValue)
        XCTAssertTrue(path.hasPrefix(folder.path), path)
        XCTAssertTrue(path.contains("tap_element-failure"), path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(result.content.contains("Screenshot: \(path)"), result.content)
        let permissions = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o700, "only this user can read a run's screens")
    }

    func testAPassingTapSavesNothingByDefault() async {
        let driver = ScreenDriver()
        let result = await executor(driver, .failures).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "check_effect": "false"]
        )
        XCTAssertFalse(result.isError, result.content)
        XCTAssertNil(result.structuredContent?.objectValue?["failure_screenshot"])
        XCTAssertEqual(saved(), [])
    }

    func testWithActionsEveryActionSavesTheScreenBeforeIt() async {
        let driver = ScreenDriver()
        let executor = executor(driver, .actions)
        _ = await executor.execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "check_effect": "false"]
        )
        _ = await executor.execute(toolName: "find_elements", arguments: [:])
        let files = saved()
        XCTAssertEqual(files.count, 1, "the tap's screen, none for a read: \(files)")
        XCTAssertTrue(files.first?.contains("tap_element-before") == true, "\(files)")
    }

    func testOffSavesNothingEvenOnFailure() async {
        let driver = ScreenDriver()
        let result = await executor(driver, .off).execute(
            toolName: "tap_element", arguments: ["id": "account.missing", "timeout_ms": "100"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertNil(result.structuredContent?.objectValue?["failure_screenshot"])
        XCTAssertEqual(saved(), [])
    }

    /// A call refused before it reached the device left the screen as it was; nothing is saved.
    func testACallRejectedBeforeTheDeviceSavesNothing() async {
        let driver = ScreenDriver()
        let result = await executor(driver, .failures).execute(
            toolName: "tap_element", arguments: ["id": "account.sign_out", "unknown_key": "1"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertNil(result.structuredContent?.objectValue?["failure_screenshot"])
        let captures = await driver.captures
        XCTAssertEqual(captures, 0)
    }

    /// Outside a run, a `take_screenshot` without `output` still goes to the shared `adhoc` folder;
    /// inside one, to the run's.
    func testAnAdHocScreenshotGoesToTheRunsFolder() async throws {
        let driver = ScreenDriver()
        let result = await executor(driver, .failures).execute(
            toolName: "take_screenshot", arguments: ["settle_timeout_ms": "0"]
        )
        XCTAssertFalse(result.isError, result.content)
        let path = try XCTUnwrap(result.structuredContent?.objectValue?["saved_path"]?.stringValue)
        XCTAssertTrue(path.hasPrefix(folder.path), path)
    }

    /// Pruning keeps a live runtime's run however old its folder is.
    func testPruningKeepsALiveRunsFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "amoo-prune-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["live", "old"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        let removed = DriverToolExecutor.pruneScratchScreenshots(
            olderThan: 60, keeping: ["live"], root: root, now: Date().addingTimeInterval(3600)
        )
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["live"])
    }
}
