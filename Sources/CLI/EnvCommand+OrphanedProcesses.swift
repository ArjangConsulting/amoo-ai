import AdbKit
import Foundation
import MobileDevices
import ProcessRunner
import SwiftyShell
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - Orphaned processes

/// Command line of `pid` (`ps -o command=`), nil when it is gone.
func processCommandLine(pid: Int32) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-p", String(pid), "-o", "command="]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(bytes: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    return text?.isEmpty == false ? text : nil
}

/// Whether `command` is an `amoo companion start` process for `deviceID`. Guards against PID reuse:
/// a runtime can outlive its process by an hour, and the pid may by then belong to anything.
func isCompanionProcessCommand(_ command: String, deviceID: String) -> Bool {
    let words = command.split(whereSeparator: \.isWhitespace).map(String.init)
    // `ps` does not quote, so an executable path containing spaces splits into several words;
    // the word before `companion` still ends with the executable's name.
    guard let start = words.firstIndex(of: "companion"), start > 0,
          URL(fileURLWithPath: words[start - 1]).lastPathComponent == "amoo",
          words.dropFirst(start + 1).first == "start",
          let device = words.firstIndex(of: "--device"), words.indices.contains(device + 1)
    else { return false }
    return words[device + 1] == deviceID
}

/// `amoo companion start … --device <id>` processes in `ps -axo pid=,args=` output.
func parseCompanionProcessPIDs(_ psOutput: String, deviceID: String) -> [Int32] {
    psOutput.split(whereSeparator: \.isNewline).compactMap { line in
        let trimmed = line.drop(while: { $0 == " " })
        guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]) else { return nil }
        return isCompanionProcessCommand(String(trimmed[space...]), deviceID: deviceID) ? pid : nil
    }
}

func orphanedCompanionProcesses(deviceID: String) async -> [Int32] {
    guard let ps = try? await SystemProcessRunner().run(["/bin/ps", "-axo", "pid=,args="]) else { return [] }
    return parseCompanionProcessPIDs(ps.stdout, deviceID: deviceID).filter { $0 != getpid() }
}

/// Packages the Android companion runs as; `am instrument` alone only force-stops the `.test` one.
let androidCompanionPackages = ["com.amoo.companion.test", "com.amoo.companion"]

@discardableResult
func forceStopAndroidCompanion(serial: String) async -> Bool {
    let context = ShellContext(executor: ProcessRunnerCommandExecutor(processRunner: SystemProcessRunner()))
    var stopped = true
    for package in androidCompanionPackages {
        do { try await AndroidDeviceManager(shell: context).terminate(package: package, on: serial) } catch {
            stopped = false
        }
    }
    return stopped
}

/// Default `DeviceRuntimeStore.reaper`: stop the process of an expired runtime, and for Android
/// force-stop the on-device runner too (killing the host side does not reliably end it).
@Sendable
func reapExpiredRuntime(_ runtime: DeviceRuntime) -> Bool {
    guard stopRuntimeCompanion(runtime) else { return false }
    if runtime.platform == .android, runtime.deviceID.hasPrefix("emulator-") {
        return reapAndroidRemainder(runtime)
    }
    return true
}

private func reapAndroidRemainder(_ runtime: DeviceRuntime) -> Bool {
    var stopped = true
    for package in androidCompanionPackages {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let command = Adb().device(runtime.deviceID).amForceStop(package: package).command()
        process.arguments = [command.executableName] + command.arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil {
            process.waitUntilExit()
            stopped = stopped && process.terminationStatus == 0
        } else {
            stopped = false
        }
    }
    return stopped
}
