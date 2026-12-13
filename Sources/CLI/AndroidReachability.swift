import Foundation
import MobileDevices
import ProcessRunner
import SwiftyShell

/// adb's connection state for every device it lists, keyed by serial; empty when adb cannot run.
func adbConnectionStates(processRunner: any ProcessRunner = SystemProcessRunner()) async
    -> [String: AndroidDevice.State] {
    let context = ShellContext(executor: ProcessRunnerCommandExecutor(processRunner: processRunner))
    guard let output = try? await ADBRunner(context: context).listDevices() else { return [:] }
    return Dictionary(
        AndroidDeviceManager.parseDevices(output).map { ($0.serial, $0.state) },
        uniquingKeysWith: { first, _ in first }
    )
}

/// adb's connection state for `serial`, nil when adb does not list it.
func adbConnectionState(serial: String) async -> AndroidDevice.State? {
    await adbConnectionStates()[serial]
}

/// Emulators whose process is running, from their discovery files and the process table. These
/// stay visible while adb reports the guest offline or does not list it at all.
func runningEmulatorRegistrations() async -> [AndroidEmulatorRegistration] {
    let context = ShellContext(executor: ProcessRunnerCommandExecutor(processRunner: SystemProcessRunner()))
    return await (try? EmulatorRunner(context: context).runningEmulators()) ?? []
}

/// The command that stops an emulator whether or not adb can reach it.
func emulatorStopCommand(serial: String) -> String {
    "amoo env down --device \(serial) --shutdown --force"
}

/// How adb sees `serial`, as a clause: "adb reports emulator-5554 as offline".
func adbStateClause(serial: String, state: AndroidDevice.State?) -> String {
    state.map { "adb reports \(serial) as \($0.rawValue)" } ?? "adb does not list \(serial)"
}

/// Why `env up --cold-boot` must not boot `avd`, nil when no emulator of it is running. A cold boot
/// never stops a running emulator itself: one that amoo did not boot may belong to another session.
func coldBootRefusal(
    avd: String,
    registrations: [AndroidEmulatorRegistration],
    states: [String: AndroidDevice.State]
) -> String? {
    guard let running = registrations.first(where: { $0.avdID == avd }) else { return nil }
    return "AVD '\(avd)' is still running as \(running.serial) (pid \(running.pid)); "
        + adbStateClause(serial: running.serial, state: states[running.serial])
        + ". --cold-boot does not stop a running emulator. Stop it with `"
        + emulatorStopCommand(serial: running.serial) + "`, then retry."
}
