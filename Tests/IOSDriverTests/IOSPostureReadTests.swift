import AmooCore
import Foundation
@testable import IOSDriver
import MobileDevices
import ProcessRunner
import XCTest

// swiftlint:disable multiline_arguments

/// The host read behind `get_posture` on iOS: which device is asked about, how the shared reader's
/// answer becomes amoo's, and that the companion is never involved.
final class IOSPostureReadTests: XCTestCase {
    func testSimulatorReadsTheNamedDevice() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed")

        let observation = try await simulator.backend.posture(device: "SIM-A")

        XCTAssertEqual(observation.known, .closed)
        XCTAssertEqual(observation.source, "simulator_hinge_log")
        XCTAssertEqual(observation.activeDisplayStale, false)
        XCTAssertEqual(observation.evidence["hinge_state"], "Closed")
        XCTAssertEqual(observation.evidence["cover_display_active"], "true")
        XCTAssertEqual(simulator.devicesRead(by: "log"), ["SIM-A"])
        XCTAssertEqual(simulator.devicesRead(by: "displays"), ["SIM-A"])
    }

    func testEveryHingeStateMapsToItsPosture() async throws {
        for (state, posture) in [
            ("Closed", DevicePosture.closed), ("PartiallyOpen", .halfOpened), ("OpenFlat", .opened)
        ] {
            let observation = try await FakeFoldableSimulator(hinge: state).backend.posture(device: "SIM-A")
            XCTAssertEqual(observation.known, posture, state)
        }
    }

    func testClosedHingeWithTheInnerDisplayActiveIsFlaggedStale() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.stale = true }

        let observation = try await simulator.backend.posture(device: "SIM-A")

        XCTAssertEqual(observation.known, .closed)
        XCTAssertEqual(observation.activeDisplayStale, true)
    }

    func testDisplaysNeverDecideWhenTheHingeCannotBeRead() async throws {
        for (hinge, reason) in [(nil, PostureIndeterminacy.readFailed), ("Ambiguous", .unrecognizedState)] {
            let observation = try await FakeFoldableSimulator(hinge: hinge).backend.posture(device: "SIM-A")

            XCTAssertNil(observation.known)
            XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
            XCTAssertEqual(observation.indeterminacy, reason)
            XCTAssertNil(observation.activeDisplayStale)
        }
    }

    func testSettableFollowsWhetherDeviceHubCanBeUsed() async throws {
        let ready = try await FakeFoldableSimulator(hinge: "Closed").backend.posture(device: "SIM-A")
        let blocked = try await FakeFoldableSimulator(hinge: "Closed") {
            $0.availability = .accessibilityNotGranted(hostApp: nil)
        }.backend.posture(device: "SIM-A")

        XCTAssertTrue(ready.settable)
        XCTAssertFalse(blocked.settable)
    }

    func testBootedResolvesOnlyToASingleBootedSimulator() async throws {
        for booted in [["SIM-B"], [], ["SIM-A", "SIM-B"]] {
            let simulator = FakeFoldableSimulator(hinge: "Closed")
            let simctl = MockSimctlRunner()
            await simctl.setDevicesJSON(Self.simulators(booted: booted, shutdown: ["SIM-C"]))
            let backend = SimulatorHostBackend(
                simctl: simctl, postureReader: simulator.reader, deviceHub: simulator,
                simulators: SimulatorManager(shell: simulator.shell), clock: simulator.clock
            )

            let observation = try await backend.posture(device: "booted")

            guard booted.count != 1 else {
                XCTAssertEqual(observation.known, .closed)
                XCTAssertEqual(simulator.devicesRead(by: "log"), booted)
                continue
            }
            XCTAssertEqual(observation.indeterminacy, .deviceNotResolved)
            XCTAssertEqual(observation.evidence["booted_simulators"], String(booted.count))
            XCTAssertTrue(simulator.devicesRead(by: "log").isEmpty, "it must never pick one of several simulators")
            do {
                _ = try await backend.setPosture(device: "booted", posture: .opened, timeout: nil)
                XCTFail("No device was resolved")
            } catch let failure as PostureChangeFailure {
                XCTAssertEqual(failure.kind, .postureUnknown)
                XCTAssertFalse(failure.acted)
            }
            XCTAssertTrue(simulator.presses.isEmpty)
        }
    }

    func testOneDisplayDeviceIsUnsupported() async {
        let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.displayCount = 1 }
        let physical = PhysicalDeviceHostBackend(devicectl: MockDeviceCtlRunner(), postureReader: simulator.reader)
        let backends: [any IOSHostBackend] = [simulator.backend, physical]
        for backend in backends {
            do {
                _ = try await backend.posture(device: "SIM-A")
                XCTFail("A one-display device has no posture")
            } catch let AmooError.unsupportedCapability(key, _) {
                XCTAssertEqual(key, "device.posture")
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertTrue(simulator.devicesRead(by: "log").isEmpty)
    }

    func testPhysicalFoldableReadsOnlyItsDisplays() async throws {
        for (hinge, known) in [("Closed", DevicePosture.closed), ("OpenFlat", nil)] {
            let device = FakeFoldableSimulator(hinge: hinge)
            let backend = PhysicalDeviceHostBackend(devicectl: MockDeviceCtlRunner(), postureReader: device.reader)

            let observation = try await backend.posture(device: "DEVICE-1")

            XCTAssertEqual(observation.known, known, "an active inner display rules nothing out")
            XCTAssertEqual(observation.source, "devicectl_displays")
            XCTAssertNil(observation.activeDisplayStale)
            XCTAssertFalse(observation.settable)
            XCTAssertTrue(device.devicesRead(by: "log").isEmpty)
        }
    }

    func testAHungDisplayReadIsBounded() async throws {
        let reader = BoundedDisplayReader(displays: HungDisplays(), limitSeconds: 0)
        do {
            _ = try await reader.displays(on: "SIM-A")
            XCTFail("A hung read must end")
        } catch let ProcessRunnerError.deviceUnresponsive(operation, _) {
            XCTAssertEqual(operation, "devicectl device info displays")
        }
    }

    func testMacHasNoPosture() async {
        let driver = IOSDriver(companion: MockCompanionClient(), backend: MacHostBackend(workspace: FakeMacWorkspace()))
        do {
            _ = try await driver.posture()
            XCTFail("The Mac has no hinge")
        } catch let AmooError.unsupportedCapability(key, _) {
            XCTAssertEqual(key, "device.posture")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private static func simulators(booted: [String], shutdown: [String]) -> String {
        let entries = booted.map { #"{"udid": "\#($0)", "state": "Booted", "name": "Example Foldable"}"# }
            + shutdown.map { #"{"udid": "\#($0)", "state": "Shutdown", "name": "Example Phone"}"# }
        return #"{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": ["#
            + entries.joined(separator: ", ") + "]}}"
    }
}

private struct HungDisplays: DeviceDisplayReading {
    func displays(on _: String) async throws -> CoreDeviceDisplays {
        try await Task.sleep(for: .seconds(60))
        throw CancellationError()
    }
}

// swiftlint:enable multiline_arguments
