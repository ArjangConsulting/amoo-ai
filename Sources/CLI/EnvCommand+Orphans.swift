import AmooCore
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `env down --device` with no runtime record: stops leftover companion processes on the host and
/// inside the device, and with `--shutdown --force` shuts the device down. Cleanup inside an
/// Android device adb cannot reach is skipped and reported, and does not block the shutdown.
func stopOrphanedRuntime(
    _ options: EnvDownOptions,
    store: DeviceRuntimeStore,
    dependencies: EnvDownDependencies
) async -> (report: EnvDownReport, exitCode: Int32) {
    var report = EnvDownReport(ok: false, companionStopped: false, shutdown: false)
    guard options.runtimeID == nil, let deviceID = options.deviceID else {
        report.error = options.runtimeID.map { DeviceAccessError.unknownRuntime($0).description }
        return (report, 1)
    }
    report.device = deviceID
    do {
        let access = try DeviceAccessLock(deviceID: deviceID, store: store)
        defer { access.release() }
        let orphans = await orphanedCompanionProcesses(deviceID: deviceID)
        for pid in orphans {
            if let command = processCommandLine(pid: pid), isCompanionProcessCommand(command, deviceID: deviceID) {
                stopProcess(pid: pid)
            }
        }
        report.orphansStopped = orphans
        var unreachable: String?
        var onDeviceStopped = true
        if deviceID.hasPrefix("emulator-") {
            unreachable = await unreachableAndroidDevice(deviceID, dependencies: dependencies)
            if let unreachable {
                report.skip(EnvDownSkippedStep.onDeviceCleanup, because: unreachable)
                onDeviceStopped = false
            } else {
                onDeviceStopped = await dependencies.stopAndroid(deviceID)
            }
        }
        let shutdownFailed = await shutDownOrphanDevice(
            deviceID,
            options: options,
            dependencies: dependencies,
            report: &report
        )
        report.companionStopped = orphans.allSatisfy { kill($0, 0) != 0 } && (onDeviceStopped || report.shutdown)
        report.ok = report.companionStopped && !shutdownFailed
        report.state = report.ok ? .stopped : .unresponsive
        report.error = if shutdownFailed {
            "Could not shut down \(deviceID)."
        } else if !report.ok, let unreachable {
            unreachable + " " + androidRecoveryHint(deviceID)
        } else if !report.ok {
            "Could not stop orphaned companion processes."
        } else {
            nil
        }
    } catch {
        report.error = "Device is being controlled by another session: \(deviceID)."
        return (report, 3)
    }
    return (report, report.ok ? 0 : 1)
}

/// Shuts down a device no runtime booted, which `--force` must allow. Returns whether a shutdown
/// that was attempted failed; a refused or unsupported one is reported as skipped.
private func shutDownOrphanDevice(
    _ deviceID: String,
    options: EnvDownOptions,
    dependencies: EnvDownDependencies,
    report: inout EnvDownReport
) async -> Bool {
    guard options.shutdown else { return false }
    guard options.force else {
        report.skip(
            EnvDownSkippedStep.shutdown,
            because: "amoo did not boot \(deviceID); pass --force to shut it down."
        )
        return false
    }
    let platform: Platform? = if deviceID.hasPrefix("emulator-") {
        .android
    } else if UUID(uuidString: deviceID) != nil {
        .ios
    } else {
        nil
    }
    guard let platform else {
        report.skip(
            EnvDownSkippedStep.shutdown,
            because: "\(deviceID) is not a simulator or emulator; amoo shuts down only those."
        )
        return false
    }
    report.shutdown = await dependencies.shutdown(platform, deviceID)
    return !report.shutdown
}
