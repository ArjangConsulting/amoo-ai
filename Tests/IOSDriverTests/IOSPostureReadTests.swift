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
        let backend = SimulatorHostBackend(simctl: MockSimctlRunner(), devicectl: devicectl)

        let observation = try await backend.posture(device: "SIM-A")

        XCTAssertEqual(observation.known, .closed)
        let devices = await devicectl.devices
        XCTAssertEqual(devices, ["SIM-A"])
    }

    func testBootedResolvesToTheOnlyBootedSimulator() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setDevicesJSON(Self.simulators(booted: ["SIM-B"], shutdown: ["SIM-A"]))
        let devicectl = PostureDeviceCtl(answers: [.success(IOSDisplayPostureTests.recordedClosed)])

        let observation = try await SimulatorHostBackend(simctl: simctl, devicectl: devicectl)
            .posture(device: "booted")

        XCTAssertEqual(observation.known, .closed)
        let devices = await devicectl.devices
        XCTAssertEqual(devices, ["SIM-B"])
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
        let driver = IOSDriver(
            companion: MockCompanionClient(),
            backend: SimulatorHostBackend(simctl: MockSimctlRunner(), devicectl: devicectl),
            deviceID: "SIM-A"
        )

        let observation = try await driver.posture()

        XCTAssertEqual(observation.candidates, [.halfOpened, .opened])
        XCTAssertEqual(observation.indeterminacy, .indistinguishable)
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
