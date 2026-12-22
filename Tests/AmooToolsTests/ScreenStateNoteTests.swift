import AmooCore
@testable import AmooTools
import XCTest

private struct ScreenStateDriver: PlatformDriver {
    var canReadScreenState: Bool
    var state: ScreenPowerState?

    func screenState() async throws -> ScreenPowerState? {
        state
    }

    func takeScreenshot(format _: ImageFormat) async throws -> ScreenshotData {
        ScreenshotData(bytes: [0x89, 0x50, 0x4E, 0x47], format: .png)
    }
}

/// `take_screenshot` warns about a screen that is off, locked or could not be read, and not about a
/// platform where amoo has no way to read the screen's state.
final class ScreenStateNoteTests: XCTestCase {
    private func capture(_ driver: ScreenStateDriver) async -> ToolResult {
        await DriverToolExecutor(driver: driver).execute(
            toolName: "take_screenshot", arguments: ["return_image": "false", "settle_timeout_ms": "0"]
        )
    }

    func testADriverWithoutAScreenStateReadIsUnsupportedAndNotWarnedAbout() async {
        let result = await capture(ScreenStateDriver(canReadScreenState: false))
        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(result.structuredContent?.objectValue?["screen_state"], .string("unsupported"))
        XCTAssertFalse(result.content.contains("may not reflect app content"), result.content)
    }

    func testAFailedReadAndALockedScreenStillWarn() async {
        let unknown = await capture(ScreenStateDriver(canReadScreenState: true))
        XCTAssertTrue(unknown.content.contains("warning: screen is unknown"), unknown.content)
        let locked = await capture(ScreenStateDriver(canReadScreenState: true, state: .locked))
        XCTAssertTrue(locked.content.contains("warning: screen is locked"), locked.content)
        let awake = await capture(ScreenStateDriver(canReadScreenState: true, state: .on))
        XCTAssertFalse(awake.content.contains("warning: screen is"), awake.content)
    }
}
