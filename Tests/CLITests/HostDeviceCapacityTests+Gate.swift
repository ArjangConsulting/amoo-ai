import AmooCore
@testable import CLI
import Foundation
import ProcessRunner
import XCTest

extension HostDeviceCapacityTests {
    // MARK: - Gate

    /// A call interrupted while its simulator boots leaves it `Booting`: the retry adds nothing to the host.
    func testADeviceAlreadyUpNeedsNoFurtherSlot() async throws {
        let scratch = try makeScratchDirectory()
        let gate = HostCapacityGate(limit: 1, lockDirectory: scratch.url) {
            [HostDevice(platform: "ios", id: "SIM", state: "Booting")]
        }
        try await gate.admit(1) { $0.id == "SIM" }
        gate.release()
        do {
            try await gate.admit(1) { $0.id == "OTHER" }
            XCTFail("another device needs a slot of its own")
        } catch let EnvError.hostFull(capacity) {
            XCTAssertEqual(capacity.up, 1)
        }
    }

    /// `.bootAVD` also stands for an emulator adb cannot reach yet; adopting it boots nothing. It still
    /// takes the lock: one that is exiting is replaced by a new process.
    func testAnEmulatorAlreadyRunningOfflineIsAdmittedUnderTheLock() async throws {
        let scratch = try makeScratchDirectory()
        let gate = HostCapacityGate(limit: 1, lockDirectory: scratch.url) {
            [HostDevice(platform: "android", id: "emulator-5554", name: "Example_API_35", state: "offline")]
        }
        try await admitEmulatorBoot(avd: "Example_API_35", gate: gate)
        do {
            try await assertCapacityLockIsFree(scratch.url)
            XCTFail("an adopted emulator must hold the lock until it is up")
        } catch let EnvError.companionFailed(message) {
            XCTAssertTrue(message.contains("Timed out"), message)
        }
        gate.release()
        do {
            try await admitEmulatorBoot(avd: "Other_API_35", gate: gate)
            XCTFail("a second emulator needs a slot")
        } catch let EnvError.hostFull(capacity) {
            XCTAssertEqual(capacity.requested, 1)
        }
    }

    /// Something else can start the AVD while this call waits its turn; booting it then adopts that one.
    func testAnEmulatorStartedDuringTheWaitIsNotRefused() async throws {
        let scratch = try makeScratchDirectory()
        let directory = scratch.url
        let host = StartedEmulators()
        let held = try await RuntimeAllocationLock.acquire("capacity", in: directory)
        let waiting = Task {
            let gate = HostCapacityGate(limit: 1, lockDirectory: directory) { host.devices }
            try await admitEmulatorBoot(avd: "Example_API_35", gate: gate)
        }
        try await Task.sleep(for: .milliseconds(200))
        host.start("Example_API_35")
        held.release()
        try await waiting.value
    }

    /// A listing that hangs under the host-wide lock would block every other limited `env up`.
    func testEveryListingHasATimeout() async throws {
        let scratch = try makeScratchDirectory()
        let runner = TimeoutRecorder()
        _ = await listHostDevices(
            store: DeviceRuntimeStore(directory: scratch.url.appending(path: "store")),
            processRunner: runner,
            testingSet: scratch.url
        )
        XCTAssertFalse(runner.commands.isEmpty)
        #if os(macOS)
        XCTAssertEqual(runner.commands.count { $0.arguments.contains("simctl") }, 2, "\(runner.commands)")
        #endif
        for command in runner.commands {
            let timeout = try XCTUnwrap(command.timeout, "no timeout: \(command.arguments)")
            XCTAssertLessThanOrEqual(timeout, .seconds(30), "\(command.arguments)")
        }
    }

    func testWaitingForAnotherBootTimesOutWithItsOwnMessage() async throws {
        let scratch = try makeScratchDirectory()
        let held = try await RuntimeAllocationLock.acquire("capacity", in: scratch.url)
        defer { held.release() }
        let gate = HostCapacityGate(limit: 1, lockDirectory: scratch.url, timeout: .seconds(1)) { [] }
        do {
            try await gate.admit(1)
            XCTFail("took a lock another caller holds")
        } catch {
            XCTAssertEqual(
                "\(error)",
                "Timed out after 1 s waiting for another `env up` to finish booting its device."
            )
        }
    }

    /// `--disable-password-autofill` boots a never-booted simulator twice, each with a restart, and shuts it
    /// down in between.
    func testTheDefaultWaitOutlastsTheLongestDefaultBoot() throws {
        let gate = try HostCapacityGate(limit: 1, lockDirectory: makeScratchDirectory().url) { [] }
        let boot = SimulatorBootRecovery.attemptTimeout * 2 + .seconds(30)
        XCTAssertGreaterThan(gate.deviceLockTimeout, boot * 2 + .seconds(60))
    }

    func testWaitingForAnotherBootCanBeCancelled() async throws {
        let scratch = try makeScratchDirectory()
        let directory = scratch.url
        let held = try await RuntimeAllocationLock.acquire("capacity", in: directory)
        let waiting = Task {
            try await HostCapacityGate(limit: 1, lockDirectory: directory) { [] }.admit(1)
        }
        try await Task.sleep(for: .milliseconds(200))
        let cancelled = ContinuousClock.now
        waiting.cancel()
        let result = await waiting.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertLessThan(cancelled.duration(to: .now), .seconds(5))
        held.release()
        try await assertCapacityLockIsFree(directory)
    }

    func testTheCapacityLockIgnoresAnIsolatedRuntimeDirectory() throws {
        let isolated = try makeScratchDirectory().url
        let previous = ProcessInfo.processInfo.environment["AMOO_RUNTIME_DIR"]
        setenv("AMOO_RUNTIME_DIR", isolated.path, 1)
        addTeardownBlock {
            if let previous {
                setenv("AMOO_RUNTIME_DIR", previous, 1)
            } else {
                unsetenv("AMOO_RUNTIME_DIR")
            }
        }
        XCTAssertEqual(DeviceRuntimeStore.sharedDirectory().path, isolated.path)
        XCTAssertEqual(
            EnvUpDependencies().capacityLockDirectory.path,
            FileManager.default.homeDirectoryForCurrentUser.appending(path: ".amoo/runtimes").path
        )
    }

    // MARK: - doctor

    func testDoctorReportsTheCountAgainstTheLimit() throws {
        let up = (1 ... 3).map { HostDevice(platform: "ios", id: "SIM-\($0)", state: "Booted") }

        let over = doctorReport(up: up, limit: { 2 })
        XCTAssertFalse(over.ok)
        XCTAssertEqual(over.issues.count, 1)
        XCTAssertTrue(over.issues[0].contains("the host limit is 2"), over.issues[0])
        XCTAssertTrue(over.issues[0].contains("Free one:"), over.issues[0])
        XCTAssertTrue(humanDoctorSummary(over).contains("Devices up: 3 of 2 (AMOO_MAX_DEVICES)"))

        let full = doctorReport(up: up, limit: { 3 })
        XCTAssertTrue(full.ok)
        XCTAssertTrue(full.notes.contains { $0.contains("will be refused") }, "\(full.notes)")
        XCTAssertTrue(humanDoctorSummary(full).contains("Devices up: 3 of 3 (AMOO_MAX_DEVICES)"))

        let unlimited = doctorReport(up: up, limit: { nil })
        XCTAssertTrue(unlimited.ok)
        XCTAssertTrue(unlimited.notes.isEmpty)
        XCTAssertTrue(humanDoctorSummary(unlimited).contains("Devices up: 3 (no limit set)"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(renderJSON(unlimited).utf8)) as? [String: Any])
        let capacity = try XCTUnwrap(json["capacity"] as? [String: Any])
        XCTAssertEqual(capacity["up"] as? Int, 3)
        XCTAssertNil(capacity["limit"])
        XCTAssertNil(capacity["requested"])
    }

    func testDoctorReportsAnInvalidLimitAsAnIssue() {
        let report = doctorReport(up: [], limit: { try hostDeviceLimit(environment: ["AMOO_MAX_DEVICES": "0"]) })
        XCTAssertFalse(report.ok)
        XCTAssertTrue(report.issues.contains { $0.contains("AMOO_MAX_DEVICES must be") }, "\(report.issues)")
        XCTAssertTrue(humanDoctorSummary(report).contains("Devices up: 0 (AMOO_MAX_DEVICES is invalid)"))
    }

    private func doctorReport(up: [HostDevice], limit: () throws -> Int?) -> DoctorReport {
        var report = DoctorReport(
            ok: true,
            cli: .init(version: "test"),
            adbServerRunning: false,
            devices: [],
            companions: [],
            runtimes: [],
            issues: [],
            notes: []
        )
        report.noteCapacity(devices: up, limit: limit)
        applyDoctorDiagnostics(&report, simulatorRuntimeProblems: [])
        return report
    }
}

/// Emulators started on a pretend host while a call waits.
private final class StartedEmulators: @unchecked Sendable {
    private let lock = NSLock()
    private var avds: [String] = []

    var devices: [HostDevice] {
        lock.withLock {
            avds.map { HostDevice(platform: "android", id: "emulator-5554", name: $0, state: "offline") }
        }
    }

    func start(_ avd: String) {
        lock.withLock { avds.append(avd) }
    }
}

/// Records each command with the deadline it would run under, and runs nothing.
private final class TimeoutRecorder: ProcessRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(arguments: [String], timeout: Swift.Duration?)] = []

    var commands: [(arguments: [String], timeout: Swift.Duration?)] {
        lock.withLock { recorded }
    }

    func run(_ arguments: [String]) async throws -> ProcessResult {
        record(arguments, timeout: nil)
    }

    func run(_ request: ProcessExecutionRequest) async throws -> ProcessResult {
        record(
            [request.command.executableName] + request.command.arguments,
            timeout: request.command.timeoutOverride ?? request.context.defaultTimeout
        )
    }

    private func record(_ arguments: [String], timeout: Swift.Duration?) -> ProcessResult {
        lock.withLock { recorded.append((arguments, timeout)) }
        return ProcessResult(exitCode: 0, stdout: "", stderr: "")
    }
}
