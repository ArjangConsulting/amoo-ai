import AmooCore
import Foundation
import IOSDriver
import ProcessRunner
import TestSession

/// `device_hint` / `include_offline` device selection and the `companion warm` / `companion status`
/// lifecycle, kept out of `DefaultSessionBootstrapper.swift` so that file stays under the
/// type-body length limit.
extension DefaultSessionBootstrapper {
    func prepareAndroidBuild(_ request: SessionBootstrapRequest) async throws -> Bool {
        guard request.platform == .android else { return false }
        var config = AndroidCompanionConfig(serial: nil)
        config.buildMode = request.buildMode
        return try await androidCompanionManager.prepareBuild(config: config)
    }

    func listDevices(platform: Platform?, includeOffline: Bool) async throws -> [DeviceInfo] {
        var result = try await listDevices(platform: platform)
        guard includeOffline else { return result }
        let known = Set(result.map(\.id))

        if platform == nil || platform == .ios {
            let sims = await DeviceSelector(processRunner: processRunner).listAvailableSimulators()
            result += sims.filter { !known.contains($0.udid) }.map { sim in
                DeviceInfo(
                    id: sim.udid,
                    name: sim.name,
                    platform: .ios,
                    osVersion: sim.osVersion,
                    state: .shutdown
                )
            }
        }
        if platform == nil || platform == .android {
            let avds = await AndroidDeviceSelector(processRunner: processRunner).listAvailableVirtualDevices()
            result += avds.filter { !known.contains($0.name) }.map { avd in
                DeviceInfo(id: avd.name, name: avd.name, platform: .android, osVersion: "", state: .shutdown)
            }
        }
        return result
    }

    func bootDevice(hint: String, platform: Platform) async throws -> DeviceInfo {
        switch platform {
        case .ios:
            return try await bootIOSDevice(hint: hint)
        case .android:
            return try await bootAndroidDevice(hint: hint)
        case .macos:
            // Nothing to boot; this only checks that the hint names this Mac.
            _ = try PlatformDeviceSelector.macDevice(hint: hint)
            return MacHostBackend.currentDeviceInfo()
        }
    }

    private func bootAndroidDevice(hint: String) async throws -> DeviceInfo {
        let selector = AndroidDeviceSelector(processRunner: processRunner)
        let lowered = hint.lowercased()
        let wantsClass = ["device", "simulator", "emulator"].contains(lowered)

        guard wantsClass else {
            switch await selector.resolve(hint: hint) {
            case let .running(serial, name):
                return DeviceInfo(id: serial, name: name, platform: .android, osVersion: "", state: .booted)
            case let .bootAVD(avd):
                return try await launchAndroidEmulator(avdName: avd)
            case .unmatched:
                throw BootstrapError.launchFailed("No Android emulator/device or AVD matches '\(hint)'.")
            }
        }

        let online = await selector.listOnlineDevices()
        if let runningMatch = online.first(where: { $0.serial.hasPrefix("emulator-") == (lowered != "device") }) {
            return DeviceInfo(
                id: runningMatch.serial, name: runningMatch.name, platform: .android, osVersion: "", state: .booted
            )
        }
        if lowered == "device" {
            throw BootstrapError.launchFailed("No connected physical Android device found to boot into.")
        }

        // Nothing already running matches — boot an AVD, mirroring bootIOSDevice's
        // shut-down-simulator path instead of refusing outright.
        guard let avdName = await selector.listAvailableVirtualDevices().first?.name else {
            throw BootstrapError.launchFailed("No Android emulator/device or AVD matches '\(hint)'.")
        }
        return try await launchAndroidEmulator(avdName: avdName)
    }

    private func launchAndroidEmulator(avdName: String) async throws -> DeviceInfo {
        try await AndroidDeviceSelector(processRunner: processRunner).bootVirtualDevice(name: avdName)
    }

    func warmCompanion(platform: Platform, deviceHint: String?, appID: String?) async throws -> String {
        let runner = processRunner
        switch platform {
        case .ios:
            let udid = await resolveIOSWarmDevice(hint: deviceHint)
            let config = await iosCompanionConfig(udid: udid, appID: appID)
            let store = CompanionStatusStore(companionDir: config.companionDir)
            let port = config.port
            store.write(warmRecord(.building, platform: "ios", device: udid, port: port, detail: "build"))
            Task.detached {
                let manager = CompanionManager(processRunner: runner)
                do {
                    try await manager.install(config: config)
                    store.write(warmRecord(.built, platform: "ios", device: udid, port: port, detail: nil))
                } catch {
                    let why = "\(error)"
                    store.write(warmRecord(.failed, platform: "ios", device: udid, port: port, detail: why))
                }
            }
            return "companion warm started (ios, port \(port)); "
                + "poll companion_status until built, then call start_session to launch."
        case .android:
            let config = AndroidCompanionConfig(serial: deviceHint)
            let store = CompanionStatusStore(companionDir: config.companionDir)
            let dev = deviceHint ?? ""
            let port = config.port
            store.write(warmRecord(.building, platform: "android", device: dev, port: port, detail: "build"))
            Task.detached {
                let manager = AndroidCompanionManager(processRunner: runner)
                do {
                    try await manager.install(config: config)
                    store.write(warmRecord(.built, platform: "android", device: dev, port: port, detail: nil))
                } catch {
                    let why = "\(error)"
                    store.write(warmRecord(.failed, platform: "android", device: dev, port: port, detail: why))
                }
            }
            return "companion warm started (android, port \(port)); "
                + "poll companion_status until built, then call start_session to launch."
        case .macos:
            let config = macCompanionConfig(appID: appID)
            let store = CompanionStatusStore(companionDir: config.companionDir)
            let device = config.deviceUDID
            let port = config.port
            store.write(warmRecord(.building, platform: "macos", device: device, port: port, detail: "build"))
            Task.detached {
                do {
                    try await CompanionManager(processRunner: runner).install(config: config)
                    store.write(warmRecord(.built, platform: "macos", device: device, port: port, detail: nil))
                } catch {
                    store.write(warmRecord(.failed, platform: "macos", device: device, port: port, detail: "\(error)"))
                }
            }
            return "companion warm started (macos, port \(port)); "
                + "poll companion_status until built, then call start_session to launch."
        }
    }

    func stopCompanion(platform: Platform, deviceID: String) async {
        if platform == .macos {
            await iOSCompanionManager.stopCompanion(config: macCompanionConfig(appID: nil))
            return
        }
        guard platform == .ios, UUID(uuidString: deviceID) != nil else { return }
        await iOSCompanionManager.stopCompanion(config: iosCompanionConfig(udid: deviceID, appID: nil))
    }

    func resetCompanion(platform: Platform, deviceHint: String?) async throws -> String {
        switch platform {
        case .ios:
            let udid = await resolveIOSWarmDevice(hint: deviceHint)
            guard UUID(uuidString: udid) != nil else {
                return "reset_companion needs a simulator; pass its UDID as device_hint"
            }
            return await iOSCompanionManager.resetCompanion(config: iosCompanionConfig(udid: udid, appID: nil))
        case .android:
            await androidCompanionManager.shutdown()
            return "android companions started by this server were stopped"
        case .macos:
            return await iOSCompanionManager.resetCompanion(config: macCompanionConfig(appID: nil))
        }
    }

    func companionStatus(platform: Platform, deviceHint: String?) async throws -> String {
        let host: String
        let port: Int
        let dir: String
        let hasBuild: @Sendable () -> Bool
        let isBuildCurrent: @Sendable () -> Bool
        let builtAt: @Sendable () -> Date?
        let runner = processRunner
        switch platform {
        case .ios:
            let udid = await resolveIOSWarmDevice(hint: deviceHint)
            let config = await iosCompanionConfig(udid: udid, appID: nil)
            (host, port, dir) = (config.host, config.port, config.companionDir)
            hasBuild = { CompanionManager(processRunner: runner).hasBuild(config: config) }
            isBuildCurrent = { CompanionManager(processRunner: runner).isBuildCurrent(config: config) }
            builtAt = { CompanionManager(processRunner: runner).builtAt(config: config) }
        case .android:
            let resolvedPort = try await resolveAndroidCompanionPort(deviceID: deviceHint, processRunner: processRunner)
            let config = AndroidCompanionConfig(port: resolvedPort, serial: deviceHint)
            (host, port, dir) = (config.host, config.port, config.companionDir)
            hasBuild = { AndroidCompanionManager(processRunner: runner).hasBuild(config: config) }
            isBuildCurrent = { AndroidCompanionManager(processRunner: runner).isBuildCurrent(config: config) }
            builtAt = { AndroidCompanionManager(processRunner: runner).builtAt(config: config) }
        case .macos:
            let config = macCompanionConfig(appID: nil)
            (host, port, dir) = (config.host, config.port, config.companionDir)
            hasBuild = { CompanionManager(processRunner: runner).hasBuild(config: config) }
            isBuildCurrent = { CompanionManager(processRunner: runner).isBuildCurrent(config: config) }
            builtAt = { CompanionManager(processRunner: runner).builtAt(config: config) }
        }
        let store = CompanionStatusStore(companionDir: dir)
        let result = await companionStatusResult(
            platform: platform.rawValue,
            host: host,
            port: port,
            store: store,
            hasBuild: hasBuild,
            isBuildCurrent: isBuildCurrent,
            builtAt: builtAt
        )
        return result.output
    }

    /// The iOS companion config for `udid`, on the port a session for that simulator would use, so
    /// `companion_warm` / `companion_status` look where `start_session` will launch it.
    func iosCompanionConfig(udid: String, appID: String?) async -> CompanionConfig {
        var config = CompanionConfig(deviceUDID: udid, targetAppID: appID)
        guard UUID(uuidString: udid) != nil else { return config }
        let runner = processRunner
        config.port = await IOSCompanionPort.resolve(
            requested: nil,
            serverDefault: serverPort,
            udid: udid,
            isPhysicalDevice: false,
            legacyPortOwner: { await companionSimulatorUDID(port: CompanionConfig.defaultPort, processRunner: runner) }
        )
        return config
    }

    /// The macOS companion config: this Mac, on the Mac companion's port.
    func macCompanionConfig(appID: String?) -> CompanionConfig {
        CompanionConfig(port: CompanionConfig.defaultMacPort, deviceUDID: MacHostBackend.deviceID, targetAppID: appID)
    }

    private func resolveIOSWarmDevice(hint: String?) async -> String {
        if let hint, !hint.isEmpty, hint.lowercased() != "simulator" {
            return hint
        }
        let booted = await DeviceSelector(processRunner: processRunner).listBootedDevices()
        return booted.first { !$0.isPhysicalDevice }?.udid ?? "booted"
    }

    private func bootIOSDevice(hint: String) async throws -> DeviceInfo {
        let selector = DeviceSelector(processRunner: processRunner)
        let lowered = hint.lowercased()
        let wantsClass = lowered == "simulator" || lowered == "device"

        let booted = await selector.listBootedDevices()
        let runningMatch = booted.first { device in
            if wantsClass {
                return lowered == "device" ? device.isPhysicalDevice : !device.isPhysicalDevice
            }
            return device.udid == hint || device.name.lowercased() == lowered
        }
        if let runningMatch {
            return DeviceInfo(
                id: runningMatch.udid,
                name: runningMatch.name,
                platform: .ios,
                osVersion: runningMatch.osVersion,
                state: .booted
            )
        }
        if lowered == "device" {
            throw BootstrapError.launchFailed("No connected physical iOS device found to boot into.")
        }

        // A shut-down simulator: resolve a real UDID, then boot it.
        let available = await selector.listAvailableSimulators()
        let target = wantsClass
            ? available.first
            : available.first { $0.udid == hint || $0.name.lowercased() == lowered }
        let udid = target?.udid ?? hint
        let backend = SimulatorHostBackend(simctl: SimctlRunner())
        try await backend.boot(device: udid)
        return try await backend.deviceInfo(device: udid)
    }
}
