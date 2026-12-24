import AmooCore
@testable import AmooTools
import XCTest

final class ActivateApplicationToolTests: XCTestCase {
    /// Records launches and activations; `front` is the app it reports as frontmost.
    private actor SwitchingDriver: PlatformDriver {
        private(set) var calls: [String] = []
        private(set) var front = "com.example.launcher"
        private let state: AppState
        private let ignoresActivation: Bool

        init(state: AppState = .running, ignoresActivation: Bool = false) {
            self.state = state
            self.ignoresActivation = ignoresActivation
        }

        func deviceInfo() async throws -> DeviceInfo {
            DeviceInfo(id: "phone", name: "Phone", platform: .ios, osVersion: "test", state: .booted)
        }

        func launchApp(appID: String, arguments _: [String], environment _: [String: String]) async throws {
            calls.append("launch:\(appID)")
            front = appID
        }

        func activateApp(appID: String) async throws {
            calls.append("activate:\(appID)")
            if !ignoresActivation {
                front = appID
            }
        }

        func pressHome() async throws {
            calls.append("home")
            front = "com.example.launcher"
        }

        func setTargetApp(bundleID _: String) async throws {}

        func appState(appID _: String) async throws -> AppState {
            state
        }

        func currentApp() async throws -> CurrentApp {
            CurrentApp(bundleID: front, targetBundleID: front)
        }
    }

    func testBringsTheLastLaunchedAppBackWithoutLaunchingIt() async {
        let driver = SwitchingDriver()
        let executor = DriverToolExecutor(driver: driver)
        for (tool, arguments) in [
            ("device_launch_app", ["app_id": "com.example.app"]), ("press_home", [:]), ("activate_application", [:])
        ] {
            let result = await executor.execute(toolName: tool, arguments: arguments)
            XCTAssertFalse(result.isError, result.content)
        }
        let calls = await driver.calls
        XCTAssertEqual(calls, ["launch:com.example.app", "home", "activate:com.example.app"])
    }

    func testAGivenAppIDWinsOverTheLaunchedOne() async {
        let driver = SwitchingDriver()
        let executor = DriverToolExecutor(driver: driver)
        _ = await executor.execute(toolName: "device_launch_app", arguments: ["app_id": "com.example.app"])
        let result = await executor.execute(
            toolName: "activate_application", arguments: ["app_id": "com.example.other"]
        )
        XCTAssertFalse(result.isError, result.content)
        XCTAssertTrue(result.content.contains("App activated: com.example.other (verified=true)"), result.content)
        let calls = await driver.calls
        XCTAssertEqual(calls.last, "activate:com.example.other")
    }

    func testWithoutAKnownAppNothingIsSent() async {
        let driver = SwitchingDriver()
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "activate_application", arguments: [:]
        )
        XCTAssertTrue(result.isError)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["code"], .string("invalid_argument"))
        XCTAssertEqual(fields?["dispatch_status"], .string("not_dispatched"))
        XCTAssertTrue(result.content.contains("needs app_id"), result.content)
        let calls = await driver.calls
        XCTAssertEqual(calls, [])
    }

    func testAnAppThatIsNotRunningIsRefusedInsteadOfStarted() async {
        for state in [AppState.notRunning, .notInstalled] {
            let driver = SwitchingDriver(state: state)
            let result = await DriverToolExecutor(driver: driver).execute(
                toolName: "activate_application", arguments: ["app_id": "com.example.app"]
            )
            XCTAssertTrue(result.isError)
            XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("app_not_running"))
            let calls = await driver.calls
            XCTAssertEqual(calls, [])
        }
    }

    func testAnAppThatStaysInTheBackgroundFailsUnderTheToolsOwnName() async {
        let driver = SwitchingDriver(ignoresActivation: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "activate_application", arguments: ["app_id": "com.example.app", "timeout_ms": "50"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.contains("activate_application failed"), result.content)
        XCTAssertFalse(result.content.contains("device_launch_app failed"), result.content)
    }
}
