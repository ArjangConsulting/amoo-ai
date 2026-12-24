import AmooCore
import Foundation
@testable import IOSDriver
import ProcessRunner
import XCTest

/// What the host tools print about devices and apps, and what a missing or odd answer turns into.
final class IOSDeviceListingTests: XCTestCase {
    /// The old-style property list `simctl listapps` prints, whose nested groups end like an app does.
    func testReadsAppsFromTheListingSimctlPrints() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setAppListOutput("""
        {
            "com.example.maps" =     {
                ApplicationType = User;
                CFBundleDisplayName = Maps;
                CFBundleIdentifier = "com.example.maps";
                CFBundleName = Maps;
                CFBundleShortVersionString = "1.2";
                GroupContainers =         {
                    "group.com.example.maps" = "file:///groups/maps/";
                };
                Path = "/apps/Maps.app";
            };
            "com.example.notes" =     {
                CFBundleIdentifier = "com.example.notes";
                CFBundleName = "Example Notes";
            };
        }
        """)

        let apps = try await SimulatorHostBackend(simctl: simctl).listApps(device: "SIM-1")

        XCTAssertEqual(apps, [
            AppInfo(appID: "com.example.maps", name: "Maps", version: "1.2"),
            AppInfo(appID: "com.example.notes", name: "Example Notes")
        ])
    }

    /// `simctl` prints an app's display name above its bundle identifier.
    func testReportsTheDisplayNameSimctlPrintsAboveTheIdentifier() {
        let apps = SimulatorHostBackend.parseAppList(plistOutput: """
        {
            "com.example.app" =     {
                ApplicationType = User;
                CFBundleDisplayName = "Example Notes";
                CFBundleIdentifier = "com.example.app";
                CFBundleName = ExampleApp;
            };
            "com.example.widget" =     {
                CFBundleDisplayName = "Caf\\U00e9 Widget";
                CFBundleIdentifier = "com.example.widget";
            };
        }
        """)

        XCTAssertEqual(apps, [
            AppInfo(appID: "com.example.app", name: "Example Notes"),
            AppInfo(appID: "com.example.widget", name: "Café Widget")
        ])
    }

    func testKeepsTheDisplayNameInAListingThatWasCutShort() {
        let apps = SimulatorHostBackend.parseAppList(plistOutput: """
        {
            "com.example.app" =     {
                CFBundleDisplayName = "Example Notes";
                CFBundleIdentifier = "com.example.app";
                CFBundleName = ExampleApp;
        """)

        XCTAssertEqual(apps, [AppInfo(appID: "com.example.app", name: "Example Notes")])
    }

    /// The last app of a listing that was cut short is still reported.
    func testReadsAnUnterminatedListing() {
        let apps = SimulatorHostBackend.parseAppList(plistOutput: """
        CFBundleIdentifier = "com.example.first";
        CFBundleIdentifier = "com.example.second";
        CFBundleShortVersionString = 3;
        """)

        XCTAssertEqual(apps, [
            AppInfo(appID: "com.example.first"), AppInfo(appID: "com.example.second", version: "3")
        ])
    }

    func testReadsAppsKeyedByBundleIDAndSkipsEntriesWithoutOne() {
        let apps = SimulatorHostBackend.parseAppList(plistOutput: """
        {
          "com.example.app": {"CFBundleIdentifier": "com.example.app", "CFBundleName": "App"},
          "broken": {"CFBundleName": "No identifier"}
        }
        """)

        XCTAssertEqual(apps, [AppInfo(appID: "com.example.app", name: "App")])
    }

    func testASimulatorThatIsNotListedHasAnUnknownState() {
        let info = SimulatorHostBackend.parseDeviceInfo(json: #"{"devices": {}}"#, deviceID: "SIM-1")

        XCTAssertEqual(info.id, "SIM-1")
        XCTAssertEqual(info.state, .unknown)
    }

    /// An unreadable list must not pass for one with no booted simulator.
    func testAnUnreadableDeviceListIsAnError() throws {
        XCTAssertThrowsError(try SimulatorHostBackend.bootedSimulatorIDs(json: #"{"unexpected": 1}"#)) { error in
            XCTAssertTrue(String(describing: error).contains("Unrecognized device list"), "\(error)")
        }
        XCTAssertEqual(try SimulatorHostBackend.bootedSimulatorIDs(json: #"{"devices": {}}"#), [])
    }

    func testAPhysicalDeviceIsReadFromDevicectlListings() async throws {
        let devicectl = MockDeviceCtlRunner()
        await devicectl.setListings(
            devices: """
            {"result": {"devices": [{
              "identifier": "ID-1", "hardwareProperties": {"udid": "UDID-1"},
              "deviceProperties": {"name": "Example Phone", "osVersionNumber": "27.1"},
              "connectionProperties": {"tunnelState": "connected"}
            }]}}
            """,
            apps: #"{"result": {"apps": [{"bundleIdentifier": "com.example.app", "name": "App", "version": "4"}]}}"#
        )
        let backend = PhysicalDeviceHostBackend(devicectl: devicectl)

        let info = try await backend.deviceInfo(device: "UDID-1")
        let apps = try await backend.listApps(device: "UDID-1")

        XCTAssertEqual(
            info,
            DeviceInfo(id: "UDID-1", name: "Example Phone", platform: .ios, osVersion: "27.1", state: .booted)
        )
        XCTAssertEqual(apps, [AppInfo(appID: "com.example.app", name: "App", version: "4")])
    }

    func testAPhysicalDeviceRefusesASettingValueIOSDoesNotAccept() async throws {
        let devicectl = MockDeviceCtlRunner()
        do {
            _ = try await PhysicalDeviceHostBackend(devicectl: devicectl)
                .setDisplaySetting(device: "phone", setting: .appearance, value: "sepia")
            XCTFail("iOS has no such appearance")
        } catch let AmooError.commandFailed(_, output) {
            XCTAssertTrue(output.contains("'sepia' is not a value iOS accepts"), output)
        }
        let options = await devicectl.appearanceOptions()
        XCTAssertEqual(options, [])
    }
}
