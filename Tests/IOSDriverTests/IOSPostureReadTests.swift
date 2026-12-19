import AmooCore
import Foundation
@testable import IOSDriver
import ProcessRunner
import XCTest

/// The host read behind `get_posture` on iOS: which device devicectl is asked about, what a failed
/// or hung read becomes, and that the companion is never involved.
final class IOSPostureReadTests: XCTestCase {
    func testSimulatorReadsTheNamedDevice() async throws {
        let devicectl = PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.recordedClosed)])
        let simctl = try await Self.simctl(hinge: "Closed")

        let observation = try await Self.backend(simctl, devicectl).posture(device: "SIM-A")

        XCTAssertEqual(observation.known, .closed)
        XCTAssertEqual(observation.source, "simulator_hinge_log")
        XCTAssertEqual(observation.activeDisplayStale, false)
        let devices = await devicectl.devices
        XCTAssertEqual(devices, ["SIM-A"])
        let reads = await simctl.logReads()
        XCTAssertEqual(reads.map(\.device), ["SIM-A"])
    }

    func testBootedResolvesToTheOnlyBootedSimulator() async throws {
        let simctl = try await Self.simctl(hinge: "Closed")
        await simctl.setDevicesJSON(Self.simulators(booted: ["SIM-B"], shutdown: ["SIM-A"]))
        let devicectl = PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.recordedClosed)])

        let observation = try await Self.backend(simctl, devicectl).posture(device: "booted")

        XCTAssertEqual(observation.known, .closed)
        let devices = await devicectl.devices
        XCTAssertEqual(devices, ["SIM-B"])
        let reads = await simctl.logReads()
        XCTAssertEqual(reads.map(\.device), ["SIM-B"])
    }

    /// The stale case: the hinge says closed while devicectl still names the inner display active.
    func testHingeLineDecidesAndAStaleDisplayReadIsFlagged() async throws {
        let devicectl = PostureDeviceCtl(answers: [
            .success(IOSDisplayPostureTests.foldable(cover: false, inner: true))
        ])
        let simctl = try await Self.simctl(hinge: "Closed")

        let observation = try await Self.backend(simctl, devicectl).posture(device: "SIM-A")

        XCTAssertEqual(observation.known, .closed)
        XCTAssertEqual(observation.activeDisplayStale, true)
        XCTAssertEqual(observation.evidence["hinge_state"], "Closed")
        XCTAssertEqual(observation.evidence["inner_display_active"], "true")
    }

    func testHingeLineSeparatesHalfOpenedFromOpened() async throws {
        for (state, posture) in [("PartiallyOpen", DevicePosture.halfOpened), ("OpenFlat", .opened)] {
            let devicectl = PostureDeviceCtl(answers: [
                .success(IOSDisplayPostureTests.foldable(cover: false, inner: true))
            ])
            let simctl = try await Self.simctl(hinge: state)

            let observation = try await Self.backend(simctl, devicectl).posture(device: "SIM-A")

            XCTAssertEqual(observation.known, posture, state)
            XCTAssertEqual(observation.activeDisplayStale, false, state)
        }
    }

    func testOpenHingeWithTheCoverDisplayActiveIsFlaggedNotOverridden() async throws {
        let devicectl = PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.recordedClosed)])
        let simctl = try await Self.simctl(hinge: "OpenFlat")

        let observation = try await Self.backend(simctl, devicectl).posture(device: "SIM-A")

        XCTAssertEqual(observation.known, .opened)
        XCTAssertEqual(observation.activeDisplayStale, true)
    }

    func testDisplaysNeverDecideWhenTheHingeReadFails() async throws {
        let devicectl = PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.recordedClosed)])
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([
            .failure(ProcessRunnerError.deviceUnresponsive(operation: "simctl spawn log show", seconds: 10))
        ])

        let observation = try await Self.backend(simctl, devicectl).posture(device: "SIM-A")

        XCTAssertNil(observation.known, "an active cover display must not stand in for the hinge")
        XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
        XCTAssertEqual(observation.indeterminacy, .readFailed)
        XCTAssertNil(observation.activeDisplayStale)
        XCTAssertEqual(observation.evidence["cover_display_active"], "true")
    }

    func testAFailedDisplayReadLeavesTheHingeInCharge() async throws {
        let devicectl = PostureDeviceCtl(answers: [
            .failure(ProcessRunnerError.deviceUnresponsive(operation: "devicectl device info displays", seconds: 15))
        ])
        let simctl = try await Self.simctl(hinge: "PartiallyOpen")

        let observation = try await Self.backend(simctl, devicectl).posture(device: "SIM-A")

        XCTAssertEqual(observation.known, .halfOpened)
        XCTAssertNil(observation.activeDisplayStale)
        XCTAssertTrue(observation.evidence["displays_error"]?.contains("did not respond") == true)
    }

    func testOneDisplaySimulatorIsUnsupportedWithoutReadingTheLog() async throws {
        let devicectl = PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.singleDisplay)])
        let simctl = try await Self.simctl(hinge: "Closed")
        do {
            _ = try await Self.backend(simctl, devicectl).posture(device: "SIM-A")
            XCTFail("A one-display simulator has no posture")
        } catch let AmooError.unsupportedCapability(key, _) {
            XCTAssertEqual(key, "device.posture")
        }
        let reads = await simctl.logReads()
        XCTAssertTrue(reads.isEmpty)
    }

    func testPhysicalFoldableKeepsTheDisplayReadAndItsSource() async throws {
        let closed = try await PhysicalDeviceHostBackend(
            devicectl: PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.recordedClosed)])
        ).posture(device: "DEVICE-1")
        XCTAssertEqual(closed.known, .closed)
        XCTAssertEqual(closed.source, "devicectl_displays")
        XCTAssertNil(closed.activeDisplayStale)

        let inner = try await PhysicalDeviceHostBackend(
            devicectl: PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.foldable(cover: false, inner: true))])
        ).posture(device: "DEVICE-1")
        XCTAssertEqual(inner.candidates, Set(DevicePosture.allCases), "an active inner display rules nothing out")
    }

    func testBootedWithNoneOrSeveralBootedReadsNothing() async throws {
        for booted in [[], ["SIM-A", "SIM-B"]] {
            let simctl = MockSimctlRunner()
            await simctl.setDevicesJSON(Self.simulators(booted: booted, shutdown: ["SIM-C"]))
            let devicectl = PostureDeviceCtl(answers: [])

            let observation = try await SimulatorHostBackend(simctl: simctl, devicectl: devicectl)
                .posture(device: "booted")

            XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
            XCTAssertEqual(observation.indeterminacy, .deviceNotResolved)
            XCTAssertEqual(observation.evidence["booted_simulators"], String(booted.count))
            let devices = await devicectl.devices
            XCTAssertTrue(devices.isEmpty, "it must never pick one of several simulators")
        }
    }

    func testTimedOutReadIsReadFailedNotAnError() async throws {
        let devicectl = PostureDeviceCtl(answers: [
            .failure(ProcessRunnerError.deviceUnresponsive(operation: "devicectl device info displays", seconds: 15))
        ])
        let observation = try await PhysicalDeviceHostBackend(devicectl: devicectl).posture(device: "DEVICE-1")

        XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
        XCTAssertEqual(observation.indeterminacy, .readFailed)
        XCTAssertTrue(observation.evidence["error"]?.contains("did not respond") == true)
    }

    func testOneDisplayDeviceIsUnsupported() async {
        let devicectl = PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.singleDisplay)])
        do {
            _ = try await PhysicalDeviceHostBackend(devicectl: devicectl).posture(device: "DEVICE-1")
            XCTFail("A one-display device has no posture")
        } catch let AmooError.unsupportedCapability(key, _) {
            XCTAssertEqual(key, "device.posture")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancellationIsNotReportedAsAFailedRead() async {
        let devicectl = PostureDeviceCtl(answers: [.failure(CancellationError())])
        do {
            _ = try await PhysicalDeviceHostBackend(devicectl: devicectl).posture(device: "DEVICE-1")
            XCTFail("Cancellation must propagate")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testDriverReadsThroughTheHostWithoutTheCompanion() async throws {
        let devicectl = PostureDeviceCtl(answers: [
            .success(IOSDisplayPostureTests.foldable(cover: false, inner: true))
        ])
        let driver = try await IOSDriver(
            companion: MockCompanionClient(),
            backend: Self.backend(Self.simctl(hinge: "OpenFlat"), devicectl),
            deviceID: "SIM-A"
        )

        let observation = try await driver.posture()

        XCTAssertEqual(observation.known, .opened)
        XCTAssertEqual(observation.source, "simulator_hinge_log")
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

    func testSettingAPostureIsRefusedWithWhereToChangeIt() async {
        let cases: [(any IOSHostBackend, String)] = [
            (SimulatorHostBackend(simctl: MockSimctlRunner(), devicectl: PostureDeviceCtl(answers: [])), "Device Hub"),
            (PhysicalDeviceHostBackend(devicectl: PostureDeviceCtl(answers: [])), "cannot be changed from the host")
        ]
        for (backend, hint) in cases {
            let driver = IOSDriver(companion: MockCompanionClient(), backend: backend, deviceID: "SIM-A")
            do {
                _ = try await driver.setPosture(.opened)
                XCTFail("iOS cannot set a posture")
            } catch let AmooError.unsupportedCapability(key, reason) {
                XCTAssertEqual(key, "device.posture.set")
                XCTAssertTrue(reason.contains(hint), reason)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    /// A simulator whose recent log holds one settled hinge line in `hinge`.
    private static func simctl(hinge: String) async throws -> MockSimctlRunner {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([.success(IOSHingeLogTests.log([IOSHingeLogTests.line(hinge)]))])
        return simctl
    }

    private static func backend(_ simctl: MockSimctlRunner, _ devicectl: PostureDeviceCtl) -> SimulatorHostBackend {
        SimulatorHostBackend(simctl: simctl, devicectl: devicectl, hingeLogClock: IOSHingeLogTests.clock())
    }

    private static func simulators(booted: [String], shutdown: [String]) -> String {
        let entries = booted.map { #"{"udid": "\#($0)", "state": "Booted", "name": "Example Foldable"}"# }
            + shutdown.map { #"{"udid": "\#($0)", "state": "Shutdown", "name": "Example Phone"}"# }
        return #"{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": ["#
            + entries.joined(separator: ", ") + "]}}"
    }
}

/// Answers `displayInfo` from a script and records which device each read asked about.
private actor PostureDeviceCtl: DeviceCtlRunning {
    private var answers: [Result<String, any Error>]
    private(set) var devices: [String] = []

    init(answers: [Result<String, any Error>]) {
        self.answers = answers
    }

    func displayInfo(device: String) async throws -> String {
        devices.append(device)
        guard !answers.isEmpty else {
            throw ProcessRunnerError.nonZeroExit(command: "devicectl", exitCode: 1, stderr: "no scripted answer")
        }
        return try answers.removeFirst().get()
    }

    func run(_ arguments: [String]) async throws -> ProcessResult {
        ProcessResult(exitCode: 0, stdout: arguments.joined(separator: " "), stderr: "")
    }

    func listDevices() async throws -> String {
        "{}"
    }

    func install(device _: String, appPath _: String) async throws {}
    func launch(
        device _: String,
        appID _: String,
        arguments _: [String],
        environment _: [String: String]
    ) async throws {}
    func terminate(device _: String, appID _: String) async throws {}
    func uninstall(device _: String, appID _: String) async throws {}
    func listApps(device _: String) async throws -> String {
        "{}"
    }

    func screenshot(device _: String) async throws -> Data {
        Data()
    }

    func startRecording(device _: String, outputPath _: String) async throws -> Int32 {
        0
    }

    func stopRecording(pid _: Int32) async throws {}
    func setLocation(device _: String, latitude _: Double, longitude _: Double) async throws {}
    func clearLocation(device _: String) async throws {}
    func setAppearance(device _: String, appearance _: Appearance) async throws {}
    func openURL(device _: String, url _: String) async throws {}
}
