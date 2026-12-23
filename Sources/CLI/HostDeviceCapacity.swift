import AmooCore
import AmooLogging
import Foundation
import MobileDevices
import ProcessRunner
import SwiftyShell
#if os(macOS)
import XcrunKit
#endif

private let logger = AmooLogger.forType(HostCapacityGate.self)

// MARK: - Report

/// A simulator or emulator running on this host, whoever started it.
struct HostDevice: Codable, Equatable {
    var platform: String
    /// Simulator UDID or emulator serial.
    var id: String
    /// Simulator name, or the emulator's AVD when its process is known.
    var name: String?
    /// The simulator's state, or adb's for an emulator: `unlisted` when only its process is running.
    var state: String
    /// `testing` for a simulator in xcodebuild's own device set; absent in the default one.
    var set: String?
    /// The unexpired runtime on the device, in the store the report was made from.
    var runtimeID: String?
    var owner: String?

    enum CodingKeys: String, CodingKey {
        case platform, id, name, state, set, owner
        case runtimeID = "runtime_id"
    }

    /// The device's line in a refusal.
    var row: String {
        let running = [AndroidDevice.State.device.rawValue, Simulator.State.booted.rawValue].contains(state)
        let runtime = runtimeID.map { $0 + (owner.map { " by \($0)" } ?? "") } ?? "no runtime"
        return [platform, id, name, running ? nil : state, set.map { "set=\($0)" }, runtime]
            .compactMap(\.self).joined(separator: "  ")
    }
}

/// How many devices are up against `AMOO_MAX_DEVICES`.
struct HostCapacityReport: Codable, Equatable {
    /// Absent when no limit is set.
    var limit: Int?
    var up: Int
    /// How many more devices the refused call would have booted; absent outside a refusal.
    var requested: Int?
    var devices: [HostDevice]

    /// Why the boot was refused, what is up, and the commands that free a slot.
    var refusal: String {
        ([summary + "; this call would boot \(requested ?? 1) more."] + devices.map { "  " + $0.row } + [freeOne])
            .joined(separator: "\n")
    }

    /// The commands that free a slot.
    var freeOne: String {
        let commands = "Free one: `amoo env down --runtime-id <id> --shutdown` for a runtime you own, or"
            + " `amoo env down --device <id> --shutdown --force` for a device no runtime booted and nobody is using."
        guard devices.contains(where: { $0.set != nil }) else { return commands }
        return commands + " `env down` cannot stop a simulator in the `testing` set: an `xcodebuild test` run owns it."
    }

    var summary: String {
        "\(up) \(up == 1 ? "simulator/emulator is" : "simulators/emulators are") up and the host limit is "
            + (limit.map(String.init) ?? "not set") + " (AMOO_MAX_DEVICES)"
    }
}

// MARK: - Limit

/// `AMOO_MAX_DEVICES`: the most simulators and emulators `env up` lets run on this host, nil when unset or empty.
func hostDeviceLimit(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Int? {
    guard let raw = environment["AMOO_MAX_DEVICES"], !raw.isEmpty else { return nil }
    guard let limit = Int(raw), limit > 0 else { throw EnvError.invalidHostLimit(raw) }
    return limit
}

// MARK: - Count

/// Every running simulator and emulator in the listings, once each. An emulator counts when its process
/// runs or adb lists it in any state, since an offline one still holds its memory. Physical devices never count.
func mergeHostDevices(
    simulators: [Simulator],
    testingSimulators: [Simulator],
    registrations: [AndroidEmulatorRegistration],
    adbStates: [String: AndroidDevice.State],
    runtimes: [DeviceRuntime]
) -> [HostDevice] {
    let runtimeByDevice = Dictionary(runtimes.map { ($0.deviceID, $0) }, uniquingKeysWith: { first, _ in first })
    let avdBySerial = Dictionary(registrations.map { ($0.serial, $0.avdID) }, uniquingKeysWith: { first, _ in first })
    let serials = Set(avdBySerial.keys).union(adbStates.keys.filter { $0.hasPrefix("emulator-") })
    let emulators = serials.sorted().map { serial in
        HostDevice(
            platform: Platform.android.rawValue,
            id: serial,
            name: avdBySerial[serial],
            state: adbStates[serial]?.rawValue ?? "unlisted",
            runtimeID: runtimeByDevice[serial]?.id,
            owner: runtimeByDevice[serial]?.owner
        )
    }
    let running = simulators.map { ($0, nil as String?) } + testingSimulators.map { ($0, "testing") }
    return emulators + running.filter { [.booted, .booting].contains($0.0.state) }.map { simulator, set in
        HostDevice(
            platform: Platform.ios.rawValue,
            id: simulator.udid,
            name: simulator.name,
            state: simulator.state.rawValue,
            set: set,
            runtimeID: runtimeByDevice[simulator.udid]?.id,
            owner: runtimeByDevice[simulator.udid]?.owner
        )
    }
}

/// Where `simctl --set testing` keeps xcodebuild's parallel-testing simulators. Listing that set creates
/// the folder, so it is listed only when the folder is already there.
let testingSimulatorSetDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appending(path: "Library/Developer/XCTestDevices", directoryHint: .isDirectory)

/// How long each listing may take. The count runs under a host-wide lock, so one that hangs would block
/// every other limited `env up`.
private let hostListingTimeout: Swift.Duration = .seconds(30)

/// The simulators and emulators running on this host now. A listing that fails or times out counts as empty.
func listHostDevices(
    store: DeviceRuntimeStore,
    processRunner: any ProcessRunner = SystemProcessRunner(),
    testingSet: URL = testingSimulatorSetDirectory
) async -> [HostDevice] {
    logger.debug("Counting the devices up on this host")
    let context = ShellContext(
        executor: ProcessRunnerCommandExecutor(processRunner: processRunner),
        defaultTimeout: hostListingTimeout
    )
    async let simulators = hostSimulators(context: context)
    async let testing = testingSimulators(context: context, directory: testingSet)
    async let registrations = hostListing("emulator processes") {
        try await EmulatorRunner(context: context).runningEmulators()
    }
    async let connected = hostListing("adb devices") {
        try await AndroidDeviceManager.parseDevices(ADBRunner(context: context).listDevices())
    }
    let adbStates = await Dictionary(connected.map { ($0.serial, $0.state) }, uniquingKeysWith: { first, _ in first })
    let devices = await mergeHostDevices(
        simulators: simulators,
        testingSimulators: testing,
        registrations: registrations,
        adbStates: adbStates,
        runtimes: store.all()
    )
    logger.debug("Counted the devices up on this host", context: "up=\(devices.count)")
    return devices
}

private func hostSimulators(context: ShellContext) async -> [Simulator] {
    #if os(macOS)
    await hostListing("simulators") {
        try await SimulatorManager.parseDevices(SimctlRunner(context: context).listDevices())
    }
    #else
    []
    #endif
}

private func testingSimulators(context: ShellContext, directory: URL) async -> [Simulator] {
    #if os(macOS)
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return await hostListing("testing simulators") {
        try await SimulatorManager.parseDevices(
            Simctl(context: context).deviceSet("testing").list(.devices, json: true).run().stdout
        )
    }
    #else
    return []
    #endif
}

private func hostListing<Item>(_ source: String, _ list: () async throws -> [Item]) async -> [Item] {
    do { return try await list() } catch {
        logger.error("Could not list host devices; counting none", error: error, context: "source=\(source)")
        return []
    }
}

// MARK: - Gate

/// Admits the boots of one `env up` against the host limit.
///
/// Boots under a limit are serial across platforms and runtime stores: the gate keeps a host-wide lock from
/// the count until ``release()``, when the booted device is in the next caller's count. Without a
/// limit it neither counts nor locks.
final class HostCapacityGate {
    /// One holder can boot a never-booted simulator twice, each boot allowed a second attempt (about 21 minutes).
    /// A `--ready-timeout` above the default lengthens that hold, not this wait.
    static let lockTimeout: Swift.Duration = .seconds(1800)

    let limit: Int?
    private let lockDirectory: URL
    private let timeout: Swift.Duration
    private let count: () async -> [HostDevice]
    private var lock: RuntimeAllocationLock?

    init(
        limit: Int?,
        lockDirectory: URL,
        timeout: Swift.Duration = HostCapacityGate.lockTimeout,
        count: @escaping () async -> [HostDevice]
    ) {
        self.limit = limit
        self.lockDirectory = lockDirectory
        self.timeout = timeout
        self.count = count
    }

    /// The host's lock directory, whatever `AMOO_RUNTIME_DIR` says: the count covers the whole host, so
    /// stores isolated from each other must still wait for each other.
    static var hostLockDirectory: URL {
        DeviceRuntimeStore.sharedDirectory(environment: [:])
    }

    /// How long to wait for the per-platform device lock, whose holder may itself be waiting for this gate.
    var deviceLockTimeout: Swift.Duration {
        limit == nil ? RuntimeAllocationLock.defaultTimeout : timeout
    }

    /// Waits for other limited boots to finish, then returns if `requested` more devices fit under the limit.
    ///
    /// - Parameter isTarget: Matches the device about to be booted. One that is already up, such as a
    ///   simulator still booting from an interrupted call, takes no further slot and is admitted.
    /// - Throws: ``EnvError/hostFull(_:)``, with the lock released.
    func admit(_ requested: Int, isTarget: (HostDevice) -> Bool = { _ in false }) async throws {
        guard let limit else { return }
        if lock == nil {
            logger.info("Waiting for the host capacity lock", context: "limit=\(limit) requested=\(requested)")
            let started = ContinuousClock.now
            do {
                lock = try await RuntimeAllocationLock.acquire(
                    "capacity",
                    in: lockDirectory,
                    timeout: timeout,
                    timeoutMessage: "Timed out after \(timeout.components.seconds) s waiting for another `env up` to"
                        + " finish booting its device.",
                    waitingNotice: "Waiting for another `env up` to finish booting its device (AMOO_MAX_DEVICES)."
                )
            } catch {
                logger.error("Did not get the host capacity lock", error: error, context: "action=admit limit=\(limit)")
                throw error
            }
            logger.info("Took the host capacity lock", context: "waited_ms=\(milliseconds(since: started))")
        }
        let devices = await count()
        let context = "limit=\(limit) up=\(devices.count) requested=\(requested)"
        guard devices.count + requested <= limit || devices.contains(where: isTarget) else {
            release()
            logger.error("Refused a boot past the host device limit", context: context)
            throw EnvError.hostFull(
                HostCapacityReport(limit: limit, up: devices.count, requested: requested, devices: devices)
            )
        }
        logger.info("Admitted a boot under the host device limit", context: context)
    }

    func release() {
        lock?.release()
        lock = nil
    }

    deinit { release() }
}

/// Admits booting `avd`. An emulator of it that is already running takes no further slot, since booting it
/// only waits for that one or replaces it as it exits.
func admitEmulatorBoot(avd: String, gate: HostCapacityGate) async throws {
    try await gate.admit(1) { $0.platform == Platform.android.rawValue && $0.name == avd }
}
