import AmooCore
@testable import AmooTools
import XCTest

final class UninstallToolTests: XCTestCase {
    private func uninstall(installed: [AppInfo]) async -> ToolResult {
        let driver = MockDriver()
        await driver.failUninstall(AmooError.notImplemented("DELETE_FAILED_INTERNAL_ERROR"), installed: installed)
        return await DriverToolExecutor(driver: driver)
            .execute(toolName: "device_uninstall_app", arguments: ["app_id": "com.example.app"])
    }

    func testAnAppThatIsNotInstalledSucceeds() async {
        let result = await uninstall(installed: [])
        XCTAssertFalse(result.isError, result.content)
        XCTAssertTrue(result.content.contains("not installed"), result.content)
    }

    func testAFailureToRemoveAnInstalledAppStaysAnError() async {
        let result = await uninstall(installed: [AppInfo(appID: "com.example.app")])
        XCTAssertTrue(result.isError, result.content)
    }
}
