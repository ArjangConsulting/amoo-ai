import AmooCore
@testable import AndroidDriver
import ProcessRunner
import XCTest

final class AndroidAppStateTests: XCTestCase {
    private static let noProcess = ProcessRunnerError.nonZeroExit(command: "adb shell pidof", exitCode: 1, stderr: "")

    /// A lost or hung device is not an app that does not run: `activate_application` would refuse it.
    func testAppStateReportsAnADBErrorInsteadOfNotRunning() async {
        for error in [
            ProcessRunnerError.deviceDisconnected(command: "adb", output: "adb: device 'emulator-5554' not found"),
            .deviceUnresponsive(operation: "adb shell pidof", seconds: 20),
            .nonZeroExit(command: "adb shell pidof", exitCode: 1, stderr: "error: closed"),
            .nonZeroExit(command: "adb shell pidof", exitCode: 255, stderr: "")
        ] {
            let adb = MockADBRunner()
            await adb.setFailingRawCommandSuffix(["shell", "pidof", "com.example.app"], error: error)
            let driver = AndroidDriver(companion: MockCompanionClient(), adb: adb, serial: "emulator-5554")
            do {
                let state = try await driver.appState(appID: "com.example.app")
                XCTFail("Reported \(state) for \(error)")
            } catch let thrown {
                XCTAssertEqual(thrown as? ProcessRunnerError, error)
            }
        }
    }

    /// `adb shell pidof <pkg>` exits non-zero when the package has no live process, and adb
    /// propagates that exit code — so "not running" arrives as a thrown error, not empty stdout.
    func testAppStateReportsNotRunningWhenPidofExitsNonZero() async throws {
        let adb = MockADBRunner()
        await adb.setFailingRawCommandSuffix(["shell", "pidof", "com.example.app"], error: Self.noProcess)
        let driver = AndroidDriver(companion: MockCompanionClient(), adb: adb, serial: "emulator-5554")

        let installed = try await driver.appState(appID: "com.example.app")
        XCTAssertEqual(installed, .notRunning)
    }

    func testAppStateReportsNotInstalledWhenPackageIsAbsent() async throws {
        let adb = MockADBRunner()
        await adb.setFailingRawCommandSuffix(["shell", "pidof", "com.other.app"], error: Self.noProcess)
        await adb.setPackageList("package:com.example.app\n")
        let driver = AndroidDriver(companion: MockCompanionClient(), adb: adb, serial: "emulator-5554")

        let state = try await driver.appState(appID: "com.other.app")
        XCTAssertEqual(state, .notInstalled)
    }
}
