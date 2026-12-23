import AmooCore
@testable import CLI
import Foundation
import MobileDevices
import ProcessRunner
import XCTest

/// `AMOO_MAX_DEVICES`: `env up` refuses to boot a device past the host's limit, whoever started the
/// ones already up, and `doctor` reports the count.
final class HostDeviceCapacityTests: XCTestCase {
    // MARK: - Limit

    func testTheLimitIsAPositiveWholeNumberOrUnset() throws {
        XCTAssertNil(try hostDeviceLimit(environment: [:]))
        XCTAssertNil(try hostDeviceLimit(environment: ["AMOO_MAX_DEVICES": ""]))
        XCTAssertEqual(try hostDeviceLimit(environment: ["AMOO_MAX_DEVICES": "3"]), 3)
        for value in ["0", "-1", "abc", "3.5"] {
            XCTAssertThrowsError(try hostDeviceLimit(environment: ["AMOO_MAX_DEVICES": value])) { error in
                XCTAssertTrue("\(error)".contains("AMOO_MAX_DEVICES"), "\(error)")
                XCTAssertTrue("\(error)".contains("'\(value)'"), "\(error)")
            }
        }
    }

    // MARK: - Count

    func testRunningSimulatorsAndEmulatorsCountOnceAndPhysicalDevicesNever() throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        let runtime = try store.start(platform: AmooCore.Platform.android, deviceID: "emulator-5554", owner: "suite-a")
        let devices = mergeHostDevices(
            simulators: [
                simulator("SIM-BOOTED", .booted),
                simulator("SIM-BOOTING", .booting),
                simulator("SIM-SHUTDOWN", .shutdown)
            ],
            testingSimulators: [simulator("SIM-CLONE", .booted), simulator("SIM-IDLE-CLONE", .shutdown)],
            registrations: [registration("emulator-5554"), registration("emulator-5558")],
            adbStates: ["emulator-5554": .device, "emulator-5556": .offline, "R5CT000000": .device],
            runtimes: store.all()
        )
        XCTAssertEqual(
            devices.map(\.id),
            ["emulator-5554", "emulator-5556", "emulator-5558", "SIM-BOOTED", "SIM-BOOTING", "SIM-CLONE"]
        )
        XCTAssertEqual(devices.map(\.state), ["device", "offline", "unlisted", "Booted", "Booting", "Booted"])
        XCTAssertEqual(devices.map(\.set), [nil, nil, nil, nil, nil, "testing"])
        XCTAssertEqual(devices[0].name, "Example_API_35")
        XCTAssertEqual(devices[0].runtimeID, runtime.id)
        XCTAssertEqual(devices[0].owner, "suite-a")
        XCTAssertNil(devices[1].runtimeID)
    }

    /// `simctl --set testing` creates the set's folder, so a count must not list a set that is not there.
    func testTheTestingSetIsListedOnlyWhenItsFolderExists() async throws {
        #if os(macOS)
        let scratch = try makeScratchDirectory()
        let store = DeviceRuntimeStore(directory: scratch.url.appending(path: "store"))
        for exists in [false, true] {
            let runner = MockCLIProcessRunner(results: [])
            let set = exists ? scratch.url : scratch.url.appending(path: "missing")
            _ = await listHostDevices(store: store, processRunner: runner, testingSet: set)
            let commands = await runner.recordedCommands()
            XCTAssertEqual(commands.contains { $0.contains("--set") && $0.contains("testing") }, exists, "\(commands)")
            XCTAssertTrue(commands.contains { $0.contains("simctl") && !$0.contains("--set") }, "\(commands)")
        }
        #else
        throw XCTSkip("Simulators exist only on macOS")
        #endif
    }

    // MARK: - env up

    func testABootPastTheLimitIsRefusedNamingWhatIsUp() async throws {
        let scratch = try makeScratchDirectory()
        let store = DeviceRuntimeStore(directory: scratch.url.appending(path: "store"))
        let locks = scratch.url.appending(path: "locks")
        let up = [
            HostDevice(platform: "android", id: "emulator-5554", name: "Example_API_35", state: "offline"),
            HostDevice(
                platform: "ios",
                id: "SIM-A",
                name: "iPhone 17e",
                state: "Booted",
                runtimeID: "runtime-1a2b3c4d",
                owner: "suite-a"
            ),
            HostDevice(platform: "ios", id: "SIM-B", name: "Clone 1", state: "Booted", set: "testing")
        ]
        let result = await runEnvUp(
            EnvUpOptions(platform: .ios, json: true),
            store: store,
            dependencies: dependencies(limit: 3, locks: locks, up: { up }, resolve: booting("SIM-NEW"))
        )

        XCTAssertEqual(result.exitCode, 5, result.output)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        XCTAssertEqual(json["ok"] as? Bool, false)
        let capacity = try XCTUnwrap(json["capacity"] as? [String: Any])
        XCTAssertEqual(capacity["limit"] as? Int, 3)
        XCTAssertEqual(capacity["up"] as? Int, 3)
        XCTAssertEqual(capacity["requested"] as? Int, 1)
        let devices = try XCTUnwrap(capacity["devices"] as? [[String: Any]])
        XCTAssertEqual(devices.map { $0["id"] as? String }, up.map(\.id))
        XCTAssertEqual(devices[1]["runtime_id"] as? String, "runtime-1a2b3c4d")
        let error = try XCTUnwrap(json["error"] as? String)
        XCTAssertTrue(error.hasPrefix(
            "3 simulators/emulators are up and the host limit is 3 (AMOO_MAX_DEVICES); this call would boot 1 more."
        ), error)
        for row in [
            "android  emulator-5554  Example_API_35  offline  no runtime",
            "ios  SIM-A  iPhone 17e  runtime-1a2b3c4d by suite-a",
            "ios  SIM-B  Clone 1  set=testing  no runtime",
            "`amoo env down --runtime-id <id> --shutdown`",
            "`amoo env down --device <id> --shutdown --force`"
        ] {
            XCTAssertTrue(error.contains(row), "missing \(row) in:\n\(error)")
        }
        XCTAssertTrue(store.allIncludingExpired().isEmpty, "a refusal records nothing")
        try await assertCapacityLockIsFree(locks)
    }

    func testReusingARunningDeviceIsNeverRefusedOrCounted() async throws {
        let scratch = try makeScratchDirectory()
        let result = await runEnvUp(
            EnvUpOptions(platform: .ios, json: true),
            store: DeviceRuntimeStore(directory: scratch.url.appending(path: "store")),
            dependencies: dependencies(
                limit: 1,
                locks: scratch.url.appending(path: "locks"),
                up: {
                    XCTFail("Reuse must not count devices")
                    return []
                },
                resolve: { _, _, _ in EnvDeviceReport(id: "SIM", bootedByEnv: false) }
            )
        )
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertFalse(result.output.contains("\"capacity\""), result.output)
    }

    func testWithoutALimitNothingIsCountedOrLocked() async throws {
        let scratch = try makeScratchDirectory()
        let locks = scratch.url.appending(path: "locks")
        let result = await runEnvUp(
            EnvUpOptions(platform: .ios, json: true),
            store: DeviceRuntimeStore(directory: scratch.url.appending(path: "store")),
            dependencies: dependencies(
                limit: nil,
                locks: locks,
                up: {
                    XCTFail("No limit must not count devices")
                    return []
                },
                resolve: booting("SIM")
            )
        )
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: locks.path), "no lock file without a limit")
    }

    func testAnInvalidLimitFailsBeforeAnyDeviceIsChosen() async throws {
        let scratch = try makeScratchDirectory()
        var dependencies = dependencies(limit: nil, locks: scratch.url, up: { [] }, resolve: { _, _, _ in
            XCTFail("An invalid limit must stop env up first")
            throw EnvError.noDevice("unexpected")
        })
        dependencies.hostLimit = { try hostDeviceLimit(environment: ["AMOO_MAX_DEVICES": "many"]) }
        let result = await runEnvUp(
            EnvUpOptions(platform: .ios, json: true),
            store: DeviceRuntimeStore(directory: scratch.url.appending(path: "store")),
            dependencies: dependencies
        )
        XCTAssertEqual(result.exitCode, 1, result.output)
        let report = try JSONDecoder().decode(EnvUpReport.self, from: Data(result.output.utf8))
        XCTAssertTrue(report.error?.contains("AMOO_MAX_DEVICES") == true, result.output)
    }

    /// The two platforms take different device locks, and isolated stores share none, so only the
    /// host-wide capacity lock keeps both from counting the last slot as free.
    func testTwoPlatformsInSeparateStoresCannotBothTakeTheLastSlot() async throws {
        let scratch = try makeScratchDirectory()
        let host = FakeHost(up: 2)
        let locks = scratch.url.appending(path: "locks")
        let run: @Sendable (AmooCore.Platform) async -> CLIResult = { platform in
            var dependencies = EnvUpDependencies()
            dependencies.hostLimit = { 3 }
            dependencies.hostDevices = { _ in host.devices }
            dependencies.capacityLockDirectory = locks
            dependencies.resolve = { _, _, gate in
                try await gate.admit(1)
                try await Task.sleep(for: .milliseconds(200))
                host.boot()
                return EnvDeviceReport(id: "new-\(platform.rawValue)", bootedByEnv: true)
            }
            dependencies.start = { _, runtime, _ in runtime }
            dependencies.prepare = { _, _, _ in }
            return await runEnvUp(
                EnvUpOptions(platform: platform, json: true),
                store: DeviceRuntimeStore(directory: scratch.url.appending(path: platform.rawValue)),
                dependencies: dependencies
            )
        }
        async let android = run(.android)
        async let ios = run(.ios)
        let codes = await [android.exitCode, ios.exitCode]
        XCTAssertEqual(codes.sorted(), [0, 5])
        XCTAssertEqual(host.devices.count, 3)
    }

    /// The companion start takes minutes and needs no slot, so the next boot must not wait for it.
    func testTheCapacityLockIsFreeOnceTheDeviceHasBooted() async throws {
        let scratch = try makeScratchDirectory()
        let locks = scratch.url.appending(path: "locks")
        var dependencies = dependencies(limit: 1, locks: locks, up: { [] }, resolve: booting("SIM"))
        dependencies.start = { _, runtime, _ in
            try await self.assertCapacityLockIsFree(locks)
            return runtime
        }
        let result = await runEnvUp(
            EnvUpOptions(platform: .ios, json: true),
            store: DeviceRuntimeStore(directory: scratch.url.appending(path: "store")),
            dependencies: dependencies
        )
        XCTAssertEqual(result.exitCode, 0, result.output)
    }

    func testAFailedBootFreesTheCapacityLock() async throws {
        let scratch = try makeScratchDirectory()
        let locks = scratch.url.appending(path: "locks")
        let result = await runEnvUp(
            EnvUpOptions(platform: .ios, json: true),
            store: DeviceRuntimeStore(directory: scratch.url.appending(path: "store")),
            dependencies: dependencies(limit: 1, locks: locks, up: { [] }, resolve: { _, _, gate in
                try await gate.admit(1)
                throw EnvError.noDevice("did not boot")
            })
        )
        XCTAssertEqual(result.exitCode, 1, result.output)
        try await assertCapacityLockIsFree(locks)
    }

    /// Init reports several devices, so it keeps its own exit code and carries the refusal in the entry.
    func testInitKeepsTheRefusalInTheDevicesEntry() async throws {
        let up = [HostDevice(platform: "ios", id: "SIM-A", state: "Booted")]
        let scratch = try makeScratchDirectory()
        let store = DeviceRuntimeStore(directory: scratch.url.appending(path: "store"))
        let refusing = dependencies(limit: 1, locks: scratch.url, up: { up }, resolve: booting("SIM"))
        let result = await runInit(
            InitOptions(environment: EnvUpOptions(platform: .ios, json: true), devices: ["SIM"]),
            setup: { await runEnvUp($0, store: store, dependencies: refusing) }
        )
        XCTAssertEqual(result.exitCode, 1, result.output)
        let manifest = try JSONDecoder().decode(InitManifest.self, from: Data(result.output.utf8))
        XCTAssertEqual(manifest.results.first?.capacity?.devices, up)
        XCTAssertTrue(manifest.results.first?.error?.contains("AMOO_MAX_DEVICES") == true, result.output)
    }

    // MARK: - Fixtures

    private func simulator(_ udid: String, _ state: Simulator.State) -> Simulator {
        Simulator(
            udid: udid,
            name: "iPhone 17e",
            state: state,
            isAvailable: true,
            deviceTypeIdentifier: nil,
            runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
        )
    }

    func registration(_ serial: String) -> AndroidEmulatorRegistration {
        AndroidEmulatorRegistration(
            pid: 1,
            serial: serial,
            avdID: "Example_API_35",
            directory: URL(fileURLWithPath: "/example/Example_API_35.avd")
        )
    }

    private func dependencies(
        limit: Int?,
        locks: URL,
        up: @escaping () async -> [HostDevice],
        resolve: @escaping (EnvUpOptions, DeviceRuntimeStore, HostCapacityGate) async throws -> EnvDeviceReport
    ) -> EnvUpDependencies {
        var dependencies = EnvUpDependencies()
        dependencies.hostLimit = { limit }
        dependencies.hostDevices = { _ in await up() }
        dependencies.capacityLockDirectory = locks
        dependencies.resolve = resolve
        dependencies.start = { _, runtime, _ in runtime }
        dependencies.prepare = { _, _, _ in }
        return dependencies
    }

    /// A `resolve` that has to boot `deviceID`.
    private func booting(
        _ deviceID: String
    ) -> (EnvUpOptions, DeviceRuntimeStore, HostCapacityGate) async throws -> EnvDeviceReport {
        { _, _, gate in
            try await gate.admit(1)
            return EnvDeviceReport(id: deviceID, bootedByEnv: true)
        }
    }

    func assertCapacityLockIsFree(_ directory: URL) async throws {
        try await RuntimeAllocationLock.acquire("capacity", in: directory, timeout: .milliseconds(1)).release()
    }
}

/// The devices up on a pretend host, shared by concurrent `env up` calls.
private final class FakeHost: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int

    init(up: Int) {
        count = up
    }

    var devices: [HostDevice] {
        lock.withLock { (0 ..< count).map { HostDevice(platform: "ios", id: "SIM-\($0)", state: "Booted") } }
    }

    func boot() {
        lock.withLock { count += 1 }
    }
}
