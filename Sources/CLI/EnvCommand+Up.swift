import AmooCore
import Foundation
import IOSDriver
import MobileCore
import MobileDevices
import ProcessRunner
import SwiftyShell
import XcrunKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - env up

/// Injectable lifecycle boundaries; init and env share the same runtime orchestration.
struct EnvUpDependencies {
    var stop: (DeviceRuntime) async -> Bool = { runtime in
        guard stopRuntimeCompanion(runtime) else { return false }
        if runtime.platform == .android {
            return await forceStopAndroidCompanion(serial: runtime.deviceID)
        }
        return true
    }

    var health = DeviceRuntimeHealth()
    /// Chooses the device, booting one through the gate when it must.
    var resolve: (EnvUpOptions, DeviceRuntimeStore, HostCapacityGate) async throws -> EnvDeviceReport = {
        switch $0.platform {
        case .android: try await resolveEnvAndroidDevice($0, store: $1, gate: $2)
        case .ios: try await resolveEnvIOSDevice($0, store: $1, gate: $2)
        case .macos: throw EnvError.macNotLeased
        }
    }

    var hostLimit: () throws -> Int? = { try hostDeviceLimit() }
    var hostDevices: (DeviceRuntimeStore) async -> [HostDevice] = { await listHostDevices(store: $0) }
    var capacityLockDirectory = HostCapacityGate.hostLockDirectory

    var start: (EnvUpOptions, DeviceRuntime, DeviceRuntimeStore) async throws -> DeviceRuntime = {
        try await startRuntimeCompanion($0, runtime: $1, store: $2)
    }

    var prepare: (EnvUpOptions, DeviceRuntime, inout EnvAppReport?) async throws -> Void = {
        try await prepareEnvApp($0, runtime: $1, app: &$2)
    }
}

// swiftlint:disable:next function_body_length - one linear lifecycle: resolve, lease, start, prepare, report.
func runEnvUp(
    _ options: EnvUpOptions,
    store: DeviceRuntimeStore = DeviceRuntimeStore(),
    dependencies: EnvUpDependencies = EnvUpDependencies()
) async -> CLIResult {
    var report = EnvUpReport(ok: false, platform: options.platform.rawValue)
    let started = ContinuousClock.now
    var timings = EnvUpTimings(total: 0)
    let finish: (Int32) -> CLIResult = { code in
        timings.total = milliseconds(since: started)
        report.timings = timings
        return CLIResult(output: options.json ? renderJSON(report) : report.humanSummary, exitCode: code)
    }
    let store = options.ttlMinutes.map {
        DeviceRuntimeStore(
            directory: store.directory,
            legacyDirectory: store.legacyDirectory,
            ttl: Double($0) * 60,
            reaper: store.reaper
        )
    } ?? store
    let gate: HostCapacityGate
    do {
        gate = try HostCapacityGate(
            limit: dependencies.hostLimit(),
            lockDirectory: dependencies.capacityLockDirectory,
            count: { await dependencies.hostDevices(store) }
        )
    } catch {
        report.error = "\(error)"
        return finish(1)
    }
    defer { gate.release() }
    // `env up` takes devices, so it clears what expired runtimes left running; listing never does.
    if let reused = await reuseDeviceRuntime(options, store: store, dependencies: dependencies) {
        return CLIResult(output: options.json ? renderJSON(reused) : reused.humanSummary, exitCode: reused.ok ? 0 : 1)
    }
    store.reapExpired()
    pruneRunScreenshots(store: store)

    let device: EnvDeviceReport
    var phaseStart = ContinuousClock.now
    // Choosing the device and recording the runtime happen under one lock per platform, so a second
    // `env up` sees this one's device as taken, and an AVD it boots meanwhile is not mistaken for ours.
    let allocation: RuntimeAllocationLock
    do {
        allocation = try await RuntimeAllocationLock.acquire(
            "\(options.platform.rawValue)-device",
            in: store.directory,
            timeout: gate.deviceLockTimeout
        )
        device = try await dependencies.resolve(options, store, gate)
        timings.device = milliseconds(since: phaseStart)
    } catch let EnvError.hostFull(capacity) {
        report.capacity = capacity
        report.error = capacity.refusal
        return finish(EnvError.hostFullExitCode)
    } catch {
        report.error = "\(error)"
        return finish(1)
    }
    defer { allocation.release() }
    report.device = device
    report.prepareApp(options)

    var runtime: DeviceRuntime
    do {
        runtime = try store.start(
            platform: options.platform,
            deviceID: device.id,
            deviceName: device.avd ?? device.name,
            owner: options.owner ?? ProcessInfo.processInfo.environment["AMOO_RUNTIME_OWNER"]
        )
    } catch {
        report.error = "\(error)"
        return finish(3)
    }
    allocation.release()
    gate.release()
    runtime.bootedByRuntime = device.bootedByEnv
    runtime.appID = options.appID
    runtime.screenshotCapture = options.screenshots
    report.runtimeID = runtime.id
    report.noteRun(runtime)

    do {
        phaseStart = .now
        defer { report.companion = readCompanionPhases(store: store, runtimeID: runtime.id) }
        runtime = try await dependencies.start(options, runtime, store)
        timings.companion = milliseconds(since: phaseStart)
        report.port = runtime.port
        report.companionPID = runtime.companionPID
        report.log = store.logURL(runtimeID: runtime.id).path
        phaseStart = .now
        try await dependencies.prepare(options, runtime, &report.app)
        if report.app != nil {
            timings.app = milliseconds(since: phaseStart)
        }
    } catch {
        report.error = "\(error)"
        report.log = store.logURL(runtimeID: runtime.id).path
        let storedRuntime = store.runtime(id: runtime.id) ?? runtime
        report.port = storedRuntime.port
        report.companionPID = storedRuntime.companionPID
        if stopRuntimeCompanion(storedRuntime) {
            store.stop(runtime)
        }
        return finish(1)
    }
    report.ok = true
    report.state = .running
    return finish(0)
}

/// Whole milliseconds since `start`.
func milliseconds(since start: ContinuousClock.Instant) -> Int {
    let elapsed = ContinuousClock.now - start
    return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
}

/// What the spawned companion start recorded, consumed once: the report carries it from here.
private func readCompanionPhases(store: DeviceRuntimeStore, runtimeID: String) -> EnvCompanionReport? {
    let path = store.companionPhasesURL(runtimeID: runtimeID).path
    defer { try? FileManager.default.removeItem(atPath: path) }
    defer { try? FileManager.default.removeItem(atPath: CompanionStartPhases.identityPath(phasesPath: path)) }
    return CompanionStartPhases.read(path: path).map {
        EnvCompanionReport(phases: $0, buildIdentity: CompanionStartPhases.readIdentity(phasesPath: path))
    }
}

// MARK: - Device resolution

private func resolveEnvAndroidDevice(
    _ options: EnvUpOptions,
    store: DeviceRuntimeStore,
    gate: HostCapacityGate
) async throws -> EnvDeviceReport {
    let selector = AndroidDeviceSelector()
    let online = await selector.listOnlineDevices()
    if let serial = options.deviceID {
        guard serial.hasPrefix("emulator-") else { throw EnvError.physicalDevice(serial) }
        guard online.contains(where: { $0.serial == serial }) else {
            throw EnvError.noDevice("Emulator \(serial) is not online (`adb devices`).")
        }
        return await EnvDeviceReport(
            id: serial,
            name: nil,
            os: nil,
            avd: selector.runningAVDName(serial: serial),
            bootedByEnv: false
        )
    }
    if let avd = options.avd {
        if options.coldBoot, let refusal = await coldBootRefusal(
            avd: avd,
            registrations: runningEmulatorRegistrations(),
            states: adbConnectionStates()
        ) {
            throw EnvError.noDevice(refusal)
        }
        switch await selector.resolve(hint: avd) {
        case let .running(serial, _) where serial.hasPrefix("emulator-"):
            guard !options.coldBoot else {
                throw EnvError.noDevice(
                    "AVD '\(avd)' is already running as \(serial). --cold-boot does not stop a running emulator."
                        + " Stop it with `\(emulatorStopCommand(serial: serial))`, then retry."
                )
            }
            return EnvDeviceReport(id: serial, name: nil, os: nil, avd: avd, bootedByEnv: false)
        case .bootAVD:
            try await admitEmulatorBoot(avd: avd, gate: gate)
            let booted = try await selector.bootVirtualDevice(name: avd, coldBoot: options.coldBoot)
            return EnvDeviceReport(id: booted.id, name: nil, os: nil, avd: avd, bootedByEnv: true)
        case .running, .unmatched:
            throw await EnvError.noDevice(
                "No AVD named '\(avd)'. Installed: "
                    + (selector.listAvailableVirtualDevices().map(\.name).joined(separator: ", "))
            )
        }
    }
    // Nothing named: the first running emulator nobody has controlled.
    for device in online where device.serial.hasPrefix("emulator-") && store.runtime(forDevice: device.serial) == nil {
        let avd = await selector.runningAVDName(serial: device.serial)
        return EnvDeviceReport(id: device.serial, name: nil, os: nil, avd: avd, bootedByEnv: false)
    }
    throw await EnvError.noDevice(
        "No available Android emulator is running. Pass --avd <name> to boot one: "
            + (selector.listAvailableVirtualDevices().map(\.name).joined(separator: ", "))
    )
}

private func resolveEnvIOSDevice(
    _ options: EnvUpOptions,
    store: DeviceRuntimeStore,
    gate: HostCapacityGate
) async throws -> EnvDeviceReport {
    let selector = DeviceSelector()
    let available = await selector.listAvailableSimulators()
    let booted = await Set(selector.listBootedDevices().filter { !$0.isPhysicalDevice }.map(\.udid))

    let simulator: IOSSimulatorDevice
    if let udid = options.deviceID {
        if let existing = store.runtime(forDevice: udid) {
            throw DeviceAccessError.controlledByOther(existing)
        }
        guard let match = available.first(where: { $0.udid == udid }) else {
            if await selector.isPhysicalDevice(deviceID: udid) {
                throw EnvError.physicalDevice(udid)
            }
            throw EnvError.noDevice("No simulator with UDID \(udid).")
        }
        simulator = match
    } else {
        guard let picked = pickIOSSimulator(
            runtime: options.runtime,
            model: options.model,
            available: available,
            bootedUDIDs: booted,
            isControlled: { store.runtime(forDevice: $0) != nil }
        ) else {
            throw EnvError.noDevice(
                "No available simulator matches runtime=\(options.runtime ?? "any")"
                    + " model=\(options.model ?? "any"). `xcrun simctl list devices available` shows the options."
            )
        }
        simulator = picked
    }

    let needsBoot = !booted.contains(simulator.udid)
    // Before AutoFill, which boots a never-booted simulator once on its own.
    if needsBoot {
        try await gate.admit(1) { $0.id == simulator.udid }
    }
    let autoFill = options.disablePasswordAutoFill
        ? try await SimulatorPasswordAutoFill.turnOffBeforeBoot(udid: simulator.udid, running: !needsBoot) {
            try await bootSimulator(udid: simulator.udid, readyTimeoutSeconds: options.readyTimeoutSeconds)
            let context = ShellContext(executor: ProcessRunnerCommandExecutor(processRunner: SystemProcessRunner()))
            try await SimulatorManager(shell: context).shutdown(simulator.udid, timeout: .seconds(60))
        }
        : nil
    if needsBoot {
        try await bootSimulator(udid: simulator.udid, readyTimeoutSeconds: options.readyTimeoutSeconds)
    }
    var report = EnvDeviceReport(
        id: simulator.udid,
        name: simulator.name,
        os: "iOS \(simulator.osVersion)",
        avd: nil,
        bootedByEnv: needsBoot
    )
    report.passwordAutoFill = autoFill
    return report
}

// MARK: - Companion process

/// Starts `amoo companion start` detached (own session, survives this process), records it in
/// the runtime, and waits until the companion answers gRPC.
private func startRuntimeCompanion(
    _ options: EnvUpOptions,
    runtime: DeviceRuntime,
    store: DeviceRuntimeStore
) async throws -> DeviceRuntime {
    var runtime = try await reservingCompanionPort(options, runtime: runtime, store: store)
    guard let port = runtime.port else {
        throw EnvError.companionFailed("No free companion port in 22093-22199.")
    }
    guard let executable = AmooBuildInfo.current.executablePath else {
        throw EnvError.companionFailed("Cannot locate the amoo executable to start the companion.")
    }

    let readyTimeout = options.readyTimeoutSeconds
        ??
        (options.platform == .ios ? CompanionConfig.defaultReadyTimeoutSeconds : AndroidCompanionConfig
            .defaultReadyTimeoutSeconds)
    var arguments = [
        executable, "companion", "start",
        "--platform", options.platform.rawValue,
        "--device", runtime.deviceID,
        "--port", String(port),
        "--ready-timeout", String(readyTimeout)
    ]
    if let appID = options.appID {
        arguments += ["--app", appID]
    }
    let log = store.logURL(runtimeID: runtime.id).path
    try Data().write(to: URL(fileURLWithPath: log), options: .atomic)
    let phases = store.companionPhasesURL(runtimeID: runtime.id).path
    try? FileManager.default.removeItem(atPath: phases)
    let pid = try await DetachedProcess.spawn(
        arguments,
        logPath: log,
        environment: ["AMOO_RUNTIME_ID": runtime.id, CompanionStartPhases.environmentKey: phases]
    )

    runtime.port = port
    runtime.companionPID = pid
    do {
        runtime = try store.refresh(runtime)
    } catch {
        stopProcess(pid: pid)
        throw error
    }

    // The process builds (iOS: minutes on a cold cache) and then waits `readyTimeout` itself; give
    // it that plus build slack, and stop early if it dies.
    let deadline = Date().addingTimeInterval(Double(readyTimeout + 600))
    while Date() < deadline {
        if await isCompanionReady(host: "127.0.0.1", port: port) {
            try await verifyCompanionOwner(platform: options.platform, port: port, deviceID: runtime.deviceID)
            runtime.state = .running
            return try store.refresh(runtime)
        }
        guard kill(pid, 0) == 0 else {
            throw EnvError.companionFailed("The companion process exited before becoming ready:\n" + logTail(log))
        }
        try await Task.sleep(for: .seconds(2))
    }
    throw EnvError.companionFailed("The companion did not become ready on port \(port):\n" + logTail(log))
}

/// iOS only: the listener on `port` must be the runner inside *this* simulator.
private func verifyCompanionOwner(platform: Platform, port: Int, deviceID: String) async throws {
    guard platform == .ios,
          let owner = await companionSimulatorUDID(port: port, processRunner: SystemProcessRunner())
    else { return }
    guard owner.caseInsensitiveCompare(deviceID) == .orderedSame else {
        throw EnvError.companionFailed("Port \(port) is served by simulator \(owner), not \(deviceID).")
    }
}

/// SIGTERM the process's process group (it tears its runner down), SIGKILL if it lingers.
func stopProcess(pid: Int32?, graceSeconds: Double = 20) {
    guard let pid, pid > 0, kill(pid, 0) == 0 else { return }
    kill(-pid, SIGTERM)
    guard !waitForProcessExit(pid, seconds: graceSeconds) else { return }
    kill(-pid, SIGKILL)
    // Returning straight after SIGKILL let the caller's `kill(pid, 0)` still see the dying process,
    // so `env down` reported "Could not stop the companion process" and an immediate retry worked.
    _ = waitForProcessExit(pid, seconds: 5)
}

/// Whether `pid` exits within `seconds`. A child of this process is reaped as it goes, because
/// an unreaped zombie still answers `kill(pid, 0)`.
func waitForProcessExit(_ pid: Int32, seconds: Double) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid || kill(pid, 0) != 0 {
            return true
        }
        Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    return false
}

func logTail(_ path: String, characters: Int = 2000) -> String {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return "(no log at \(path))" }
    return String(text.suffix(characters))
}

// MARK: - App
