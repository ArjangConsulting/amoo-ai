@testable import CLI
import MobileDeviceHub
import XCTest

// swiftlint:disable large_tuple

final class DeviceHubPreflightTests: XCTestCase {
    func testDeviceHubIsReadyWhenItRunsOrCanBeStarted() {
        let app = DeviceHubApp(path: "/Example/DeviceHub.app")
        for availability in [DeviceHubAvailability.running(app), .launchable(app)] {
            let check = DefaultPreflightChecker.deviceHubPostureCheck(availability)
            XCTAssertEqual(check.id, "ios.device-hub-posture")
            XCTAssertEqual(check.status, .pass)
        }
    }

    /// Only foldable simulators need Device Hub, so nothing about it fails preflight.
    func testAnythingMissingWarnsWithWhatToDo() {
        let copies = [DeviceHubApp(path: "/A/DeviceHub.app"), DeviceHubApp(path: "/B/DeviceHub.app")]
        let cases: [(DeviceHubAvailability, message: String, remediation: String)] = [
            (.accessibilityNotGranted(hostApp: "Example Terminal"), "Example Terminal", "Privacy & Security"),
            (.noDesktopSession, "desktop session", "desktop session"),
            (.notInstalled, "no copy is installed", "Xcode 27"),
            (.multipleCopies(copies), "/B/DeviceHub.app", "AMOO_DEVICE_HUB_PATH"),
            (.unsupportedHost, "macOS", "Mac")
        ]
        for (availability, message, remediation) in cases {
            let check = DefaultPreflightChecker.deviceHubPostureCheck(availability)
            XCTAssertEqual(check.status, .warn)
            XCTAssertTrue(check.message.contains(message), check.message)
            XCTAssertTrue(check.remediation.contains(remediation), check.remediation)
        }
    }
}

// swiftlint:enable large_tuple
