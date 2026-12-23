import AmooCore
@testable import IOSDriver
import MobileDeviceHub
import XCTest

/// What a person is told to do when a Device Hub session fails: each failure needs its own next step.
final class DeviceHubRecoveryTests: XCTestCase {
    func testEachFailureNamesItsOwnNextStep() {
        let cases: [(DeviceHubError, String)] = [
            (.launchFailed(path: "/A/DeviceHub.app", reason: "no answer"), "Open Device Hub once by hand"),
            (.busy(ownerPID: 7, waitedSeconds: 3), "Another process is using Device Hub"),
            (.nameAmbiguous(name: "Example Fold"), "xcrun simctl rename"),
            (.controlsMissing(found: 0), "Fold the device by hand"),
            (.selectionChanged, "run this step again"),
            (.timedOut(phase: "window", accessibilityTimeouts: 1), "without timeout_ms"),
            (.accessibility(code: -25204, phase: "press"), "Bring Device Hub to the front once")
        ]
        for (error, hint) in cases {
            let recovery = DeviceHubSupport.recovery(for: error)

            XCTAssertTrue(recovery.contains(hint), "\(error): \(recovery)")
        }
    }

    func testADeviceThatIsNotListedIsNamedWhenItIsKnown() {
        let error = DeviceHubError.deviceNotShown(reason: "no row")

        XCTAssertTrue(DeviceHubSupport.recovery(for: error, udid: "SIM-A").contains("so SIM-A is listed"))
        XCTAssertTrue(DeviceHubSupport.recovery(for: error).contains("so the simulator is listed"))
    }

    /// A chosen copy that is not the running one can be fixed from either side.
    func testAChosenCopyThatIsNotRunningOffersBothFixes() {
        let recovery = DeviceHubSupport.recovery(for: .unavailable(.chosenCopyNotRunning(
            chosen: DeviceHubApp(path: "/A/DeviceHub.app"),
            running: [DeviceHubApp(path: "/B/DeviceHub.app")]
        )))

        XCTAssertTrue(recovery.contains("Quit the running Device Hub"), recovery)
        XCTAssertTrue(recovery.contains(DeviceHubSupport.applicationEnvironmentKey), recovery)
    }
}
