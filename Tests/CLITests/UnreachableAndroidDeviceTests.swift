import AmooCore
@testable import CLI
import Foundation
import MobileDevices
import ProcessRunner
import XCTest

/// An emulator adb lists as offline (or does not list) cannot run cleanup inside it, but can still
/// be shut down, and every command that meets it says how.
final class UnreachableAndroidDeviceTests: XCTestCase {
    private let serial = "emulator-65530"

    func testShuttingDownAnOfflineEmulatorWithNoRuntimeSkipsTheCleanupInsideIt() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let shutdowns = Recorder()
        let result = await runEnvDown(
            EnvDownOptions(deviceID: serial, shutdown: true, force: true, json: true),
            store: store,
            dependencies: EnvDownDependencies(
                stopAndroid: { _ in
                    XCTFail("Cleanup inside an offline device must not run")
                    return false
                },
                androidState: { _ in .offline },
                shutdown: { platform, deviceID in
                    shutdowns.record("\(platform.rawValue) \(deviceID)")
                    return true
                }
            )
        )
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertEqual(shutdowns.values, ["android \(serial)"])
        let json = try decode(result.output)
        XCTAssertEqual(json["shutdown"] as? Bool, true)
        XCTAssertEqual(json["ok"] as? Bool, true)
        let skipped = try XCTUnwrap(json["skipped"] as? [[String: String]])
        XCTAssertEqual(skipped.map { $0["step"] }, ["on_device_cleanup"])
        XCTAssertTrue(skipped[0]["reason"]?.contains("adb reports \(serial) as offline") == true, "\(skipped)")
    }

    func testAnOfflineEmulatorWithNoRuntimeNamesTheCommandThatStopsIt() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let result = await runEnvDown(
            EnvDownOptions(deviceID: serial, json: true),
            store: store,
            dependencies: EnvDownDependencies(androidState: { _ in nil }, shutdown: { _, _ in
                XCTFail("No shutdown was asked for")
                return false
            })
        )
        XCTAssertEqual(result.exitCode, 1, result.output)
        let json = try decode(result.output)
        let error = try XCTUnwrap(json["error"] as? String)
        XCTAssertTrue(error.contains("adb does not list \(serial)"), error)
        XCTAssertTrue(error.contains("`amoo env down --device \(serial) --shutdown --force`"), error)
    }

    func testShutdownWithoutForceOfADeviceNoRuntimeBootedIsSkipped() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let result = await runEnvDown(
            EnvDownOptions(deviceID: serial, shutdown: true, json: true),
            store: store,
            dependencies: EnvDownDependencies(
                stopAndroid: { _ in true },
                androidState: { _ in .device },
                shutdown: { _, _ in
                    XCTFail("A device amoo did not boot needs --force to shut down")
                    return false
                }
            )
        )
        XCTAssertEqual(result.exitCode, 0, result.output)
        let json = try decode(result.output)
        XCTAssertEqual(json["shutdown"] as? Bool, false)
        let skipped = try XCTUnwrap(json["skipped"] as? [[String: String]])
        XCTAssertEqual(skipped.map { $0["step"] }, ["shutdown"])
        XCTAssertTrue(skipped[0]["reason"]?.contains("--force") == true)
    }

    func testAFailedShutdownOfAnOfflineEmulatorFails() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let result = await runEnvDown(
            EnvDownOptions(deviceID: serial, shutdown: true, force: true, json: true),
            store: store,
            dependencies: EnvDownDependencies(androidState: { _ in .offline }, shutdown: { _, _ in false })
        )
        XCTAssertEqual(result.exitCode, 1, result.output)
        let json = try decode(result.output)
        XCTAssertEqual(json["error"] as? String, "Could not shut down \(serial).")
        XCTAssertEqual(json["companion_stopped"] as? Bool, false)
    }

    func testARuntimeOnAnOfflineEmulatorShutsDownWithoutReachingInside() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let runtime = try store.start(platform: .android, deviceID: serial)
        let result = await runEnvDown(
            EnvDownOptions(runtimeID: runtime.id, shutdown: true, force: true, json: true),
            store: store,
            dependencies: EnvDownDependencies(
                stopAndroid: { _ in
                    XCTFail("Cleanup inside an offline device must not run")
                    return false
                },
                androidState: { _ in .offline },
                shutdown: { _, _ in true }
            )
        )
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertNil(store.runtime(id: runtime.id, includingExpired: true))
        let json = try decode(result.output)
        XCTAssertEqual(json["companion_stopped"] as? Bool, true)
        XCTAssertEqual((json["skipped"] as? [[String: String]])?.map { $0["step"] }, ["on_device_cleanup"])
    }

    func testARuntimeOnAnOfflineEmulatorIsKeptAndTheStopCommandNamed() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let runtime = try store.start(platform: .android, deviceID: serial)
        let result = await runEnvDown(
            EnvDownOptions(runtimeID: runtime.id, json: true),
            store: store,
            dependencies: EnvDownDependencies(androidState: { _ in .offline })
        )
        XCTAssertEqual(result.exitCode, 1, result.output)
        XCTAssertNotNil(store.runtime(id: runtime.id, includingExpired: true))
        let error = try XCTUnwrap(decode(result.output)["error"] as? String)
        XCTAssertTrue(error.contains("`amoo env down --device \(serial) --shutdown --force`"), error)
    }

    func testColdBootRefusesARunningAVDAndNamesTheStopCommand() throws {
        let registration = AndroidEmulatorRegistration(
            pid: 42,
            serial: serial,
            avdID: "Example_API_35",
            directory: URL(fileURLWithPath: "/tmp/Example_API_35.avd")
        )
        let refusal = try XCTUnwrap(coldBootRefusal(
            avd: "Example_API_35",
            registrations: [registration],
            states: [serial: .offline]
        ))
        XCTAssertTrue(refusal.contains("still running as \(serial) (pid 42)"), refusal)
        XCTAssertTrue(refusal.contains("adb reports \(serial) as offline"), refusal)
        XCTAssertTrue(refusal.contains("`amoo env down --device \(serial) --shutdown --force`"), refusal)
        XCTAssertNil(coldBootRefusal(avd: "Other_AVD", registrations: [registration], states: [:]))
    }

    func testDoctorReportsUnreachableAdbDevicesWithTheirRecovery() throws {
        var report = DoctorReport(
            ok: true,
            cli: .init(version: "test"),
            adbServerRunning: true,
            devices: [],
            companions: [],
            runtimes: [],
            issues: [],
            notes: [],
            unavailableDevices: [
                DoctorUnavailableDevice(id: serial, state: "offline", avd: "Example_API_35"),
                DoctorUnavailableDevice(id: "R5CT000000", state: "unauthorized")
            ]
        )
        applyDoctorDiagnostics(&report, simulatorRuntimeProblems: [])
        XCTAssertFalse(report.ok)
        XCTAssertEqual(report.issues.count, 2, "\(report.issues)")
        XCTAssertTrue(report.issues[0].contains("`amoo env down --device \(serial) --shutdown --force`"))
        XCTAssertTrue(report.issues[0].contains("`amoo env up --platform android --avd Example_API_35 --cold-boot`"))
        XCTAssertTrue(report.issues[1].contains("USB debugging"), report.issues[1])
        let json = try decode(renderJSON(report))
        let unavailable = try XCTUnwrap(json["unavailable_devices"] as? [[String: Any]])
        XCTAssertEqual(unavailable.first?["state"] as? String, "offline")
        XCTAssertFalse(humanDoctorSummary(report).contains("No issues found."))
    }

    private func decode(_ output: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var values: [String] {
        lock.withLock { recorded }
    }

    func record(_ value: String) {
        lock.withLock { recorded.append(value) }
    }
}
