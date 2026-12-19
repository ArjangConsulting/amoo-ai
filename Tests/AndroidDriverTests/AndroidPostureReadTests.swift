import AmooCore
@testable import AndroidDriver
import Foundation
import TestCommons
import XCTest

/// `get_posture` on Android: the committed `device_state`, on an emulator or a physical foldable.
final class AndroidPostureReadTests: XCTestCase {
    private static let stateCommand = ["shell", "cmd", "device_state", "state"]
    private static let printStatesCommand = ["shell", "cmd", "device_state", "print-states"]

    func testCommittedPosturesAreKnown() async throws {
        for (posture, name) in [(DevicePosture.closed, "CLOSED"), (.halfOpened, "HALF_OPENED"), (.opened, "OPENED")] {
            let adb = MockADBRunner()
            await adb.stubRawCommand(Self.stateCommand, outputs: [
                "Committed state: DeviceState{identifier=1, name='\(name)', app_accessible=true}\n"
                    + "Pending state: (none)\nBase state: DeviceState{identifier=1, name='\(name)'}\n"
            ])
            let observation = try await driver(adb, serial: "emulator-5554").posture()

            XCTAssertEqual(observation.known, posture)
            XCTAssertEqual(observation.source, "android_device_state")
            XCTAssertEqual(observation.evidence["committed_state"], name)
            XCTAssertTrue(observation.settable)
            let commands = await adb.rawCommands()
            XCTAssertEqual(commands, [["-s", "emulator-5554"] + Self.stateCommand])
        }
    }

    func testPhysicalFoldableIsReadButNotSettable() async throws {
        let adb = MockADBRunner()
        await adb.stubRawCommand(Self.stateCommand, outputs: ["Committed state: DeviceState{name='OPENED'}"])

        let observation = try await driver(adb, serial: "physical-foldable-1").posture()

        XCTAssertEqual(observation.known, .opened)
        XCTAssertFalse(observation.settable)
    }

    func testOtherCommittedStateOnAFoldableIsUnrecognized() async throws {
        let adb = MockADBRunner()
        await adb.stubRawCommand(Self.stateCommand, outputs: ["Committed state: DeviceState{name='REAR_DISPLAY_MODE'}"])
        await adb.stubRawCommand(Self.printStatesCommand, outputs: [
            "Supported states: [\n DeviceState{identifier=0, name='CLOSED'},\n DeviceState{identifier=2,"
                + " name='HALF_OPENED'},\n DeviceState{identifier=3, name='OPENED'},\n DeviceState{identifier=4,"
                + " name='REAR_DISPLAY_MODE'}\n]"
        ])

        let observation = try await driver(adb, serial: "emulator-5554").posture()

        XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
        XCTAssertEqual(observation.indeterminacy, .unrecognizedState)
        XCTAssertEqual(observation.evidence["committed_state"], "REAR_DISPLAY_MODE")
    }

    func testDeviceWithoutFoldStatesIsUnsupported() async {
        let adb = MockADBRunner()
        await adb.stubRawCommand(Self.stateCommand, outputs: ["Committed state: DeviceState{name='DEFAULT'}"])
        await adb.stubRawCommand(
            Self.printStatesCommand, outputs: ["Supported states: [ DeviceState{identifier=0, name='DEFAULT'} ]"]
        )
        await assertUnsupported(driver(adb, serial: "physical-foldable-1"), reasonContains: "no fold states")
    }

    func testDeviceWithoutTheServiceIsUnsupported() async {
        let adb = MockADBRunner()
        await adb.stubRawCommand(Self.stateCommand, outputs: ["cmd: Can't find service: device_state"], exitCode: 20)
        await assertUnsupported(driver(adb, serial: "emulator-5554"), reasonContains: "device_state")
    }

    func testTimedOutReadIsReadFailedNotAnError() async throws {
        let adb = MockADBRunner()
        await adb.failRawCommand(Self.stateCommand, times: 1)

        let observation = try await driver(adb, serial: "emulator-5554").posture()

        XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
        XCTAssertEqual(observation.indeterminacy, .readFailed)
        XCTAssertNotNil(observation.evidence["error"])
    }

    func testOutputWithoutACommittedStateIsReadFailed() async throws {
        let adb = MockADBRunner()
        await adb.stubRawCommand(Self.stateCommand, outputs: ["Pending state: (none)"])

        let observation = try await driver(adb, serial: "emulator-5554").posture()

        XCTAssertEqual(observation.indeterminacy, .readFailed)
    }

    func testUnnamedDeviceResolvesOnlyWhenExactlyOneIsConnected() async throws {
        let single = MockADBRunner()
        await single.stubRawCommand(Self.stateCommand, outputs: ["Committed state: DeviceState{name='CLOSED'}"])
        let resolved = try await driver(single, serial: nil).posture()
        XCTAssertEqual(resolved.known, .closed)
        let commands = await single.rawCommands()
        XCTAssertEqual(commands, [["-s", "emulator-5554"] + Self.stateCommand])

        let several = MockADBRunner()
        await several.setDeviceOutputs([
            "List of devices attached\nemulator-5554\tdevice\nemulator-5556\tdevice\n"
        ])
        let unresolved = try await driver(several, serial: nil).posture()
        XCTAssertEqual(unresolved.indeterminacy, .deviceNotResolved)
        XCTAssertEqual(unresolved.evidence["connected_devices"], "2")
        let severalCommands = await several.rawCommands()
        XCTAssertTrue(severalCommands.isEmpty, "it must never pick one of several devices")
    }

    func testCommittedStateNameParsing() {
        XCTAssertEqual(
            AndroidDriver.committedStateName("Committed state: DeviceState{identifier=4, name='REAR_DISPLAY_MODE'}"),
            "REAR_DISPLAY_MODE"
        )
        XCTAssertNil(AndroidDriver.committedStateName("Base state: DeviceState{name='OPENED'}"))
        XCTAssertFalse(AndroidDriver.offersFoldStates("DeviceState{name='CONCURRENT_INNER_DEFAULT'}"))
        XCTAssertTrue(AndroidDriver.offersFoldStates("DeviceState{name='HALF_OPENED'}"))
    }

    private func driver(_ adb: MockADBRunner, serial: String?) -> AndroidDriver {
        AndroidDriver(companion: MockCompanionClient(), adb: adb, emulator: MockEmulatorRunner(), serial: serial)
    }

    private func assertUnsupported(
        _ driver: AndroidDriver, reasonContains text: String, line: UInt = #line
    ) async {
        do {
            let observation = try await driver.posture()
            XCTFail("Expected unsupported, got \(observation)", line: line)
        } catch let AmooError.unsupportedCapability(key, reason) {
            XCTAssertEqual(key, "device.posture", line: line)
            XCTAssertTrue(reason.contains(text), reason, line: line)
        } catch {
            XCTFail("Unexpected error: \(error)", line: line)
        }
    }
}
