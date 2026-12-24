import AmooCore
import Foundation
import ProcessRunner

actor MockADBRunner: ADBRunning {
    private var startServerCalls = 0
    private var killCalls: [String?] = []
    private var _appCalls: [String] = []
    private var _permissionCalls: [String] = []
    private var _startedRecordings: [String] = []
    private var _stoppedRecordings = 0
    private var _pulledFiles: [(remotePath: String, localPath: String)] = []
    private var _rawCommands: [[String]] = []
    private var rawResponses: [[String]: [ProcessResult]] = [:]
    private var rawFailureCounts: [[String]: Int] = [:]
    private var _openURLCalls: [String] = []
    private var _packageList = "package:com.example.app\n"
    private var _failingRawCommandSuffix: [String]?
    private var _rawCommandError: (any Error)?
    private var _listDevicesCallCount = 0
    private var _deviceOutputs = ["List of devices attached\nemulator-5554\tdevice product:sdk_gphone\n"]
    /// Backs `settings put/get system <key>` like the real store, so a read-back sees the write.
    private var _systemSettings: [String: String] = [:]
    /// `ro.boot.qemu.avd_name` per emulator serial.
    private var _avdNames: [String: String] = [:]
    private var _dumpsysOutputs: [String: String] = [
        "power": "mWakefulness=Awake",
        "window": "isStatusBarKeyguard=false"
    ]

    /// The time limit each command, without its `-s <serial>`, last ran under.
    private(set) var timeouts: [[String]: TimeInterval] = [:]
    /// Commands that never answer, after how many answers.
    private var hangingCommands: [[String]: Int] = [:]

    /// Makes `command` answer `answers` times, then never again.
    func hangRawCommand(_ command: [String], afterAnswers answers: Int = 0) {
        hangingCommands[command] = answers
    }

    func run(_ arguments: [String], timeoutSeconds: TimeInterval) async throws -> ProcessResult {
        timeouts[arguments.first == "-s" ? Array(arguments.dropFirst(2)) : arguments] = timeoutSeconds
        return try await run(arguments)
    }

    func launch(serial: String?, appID: String, arguments: [String], environment _: [String: String]) async throws {
        try await launch(serial: serial, appID: appID, arguments: arguments)
    }

    func run(_ arguments: [String]) async throws -> ProcessResult {
        _rawCommands.append(arguments)
        let command = arguments.first == "-s" ? Array(arguments.dropFirst(2)) : arguments
        if let scripted = try await scriptedAnswer(to: command) {
            return scripted
        }
        if let result = settingsCommand(arguments) {
            return result
        }
        if let failing = _failingRawCommandSuffix, Array(arguments.suffix(failing.count)) == failing {
            throw _rawCommandError
                ?? AmooError.commandFailed(command: arguments.joined(separator: " "), output: "exit 1")
        }
        if arguments.count >= 3, arguments[arguments.count - 3] == "pull" {
            _pulledFiles.append((arguments[arguments.count - 2], arguments[arguments.count - 1]))
        }
        if Array(arguments.suffix(3)) == ["shell", "getprop", "ro.boot.qemu.avd_name"] {
            let serial = arguments.firstIndex(of: "-s").map { arguments[$0 + 1] } ?? ""
            return ProcessResult(exitCode: 0, stdout: (_avdNames[serial] ?? "") + "\n", stderr: "")
        }
        if arguments.last == "get-state" {
            return ProcessResult(exitCode: 0, stdout: "device\n", stderr: "")
        }
        if Array(arguments.suffix(3)) == ["shell", "echo", "amoo-health"] {
            return ProcessResult(exitCode: 0, stdout: "amoo-health\n", stderr: "")
        }
        let isBootProperty = Array(arguments.suffix(3)) == ["shell", "getprop", "sys.boot_completed"]
        if let subject = arguments.last, arguments.dropLast().last == "dumpsys", let output = _dumpsysOutputs[subject] {
            return ProcessResult(exitCode: 0, stdout: output, stderr: "")
        }
        let stdout = isBootProperty ? "1\n" : arguments.joined(separator: " ")
        return ProcessResult(exitCode: 0, stdout: stdout, stderr: "")
    }

    private var prefixOutputs: [(prefix: [String], output: String)] = []

    /// Answers every command that starts with `prefix`, whatever follows it, with `output`.
    func stubDefault(prefix: [String], output: String) {
        prefixOutputs.append((prefix, output))
    }

    /// What a test arranged for `command`: no answer, a failure or an output.
    private func scriptedAnswer(to command: [String]) async throws -> ProcessResult? {
        if let answers = hangingCommands[command] {
            guard answers > 0 else {
                try await Task.sleep(for: .seconds(60))
                throw AmooError.timeout(operation: "mock adb read", duration: Duration(milliseconds: 60000))
            }
            hangingCommands[command] = answers - 1
        }
        if let remaining = rawFailureCounts[command], remaining > 0 {
            rawFailureCounts[command] = remaining - 1
            throw AmooError.timeout(operation: "mock adb read", duration: Duration(milliseconds: 2000))
        }
        if var responses = rawResponses[command], let response = responses.first {
            if responses.count > 1 {
                responses.removeFirst()
            }
            rawResponses[command] = responses
            return response
        }
        return prefixOutputs.first { command.starts(with: $0.prefix) }
            .map { ProcessResult(exitCode: 0, stdout: $0.output, stderr: "") }
    }

    private func settingsCommand(_ arguments: [String]) -> ProcessResult? {
        guard let shell = arguments.firstIndex(of: "shell") else { return nil }
        let command = Array(arguments[(shell + 1)...])
        switch command.count {
        case 5 where command[0 ... 2] == ["settings", "put", "system"]:
            _systemSettings[command[3]] = command[4]
            return ProcessResult(exitCode: 0, stdout: "", stderr: "")
        case 4 where command[0 ... 2] == ["settings", "get", "system"]:
            return ProcessResult(exitCode: 0, stdout: (_systemSettings[command[3]] ?? "null") + "\n", stderr: "")
        default:
            return nil
        }
    }

    func systemSetting(_ key: String) -> String? {
        _systemSettings[key]
    }

    func startServer() async throws {
        startServerCalls += 1
    }

    func killEmulator(serial: String?) async throws {
        killCalls.append(serial)
    }

    func listDevices() async throws -> String {
        _listDevicesCallCount += 1
        if _deviceOutputs.count > 1 {
            return _deviceOutputs.removeFirst()
        }
        return _deviceOutputs[0]
    }

    func install(serial _: String?, apkPath: String) async throws {
        _appCalls.append("install:com.example.app:\(apkPath)")
    }

    func launch(serial _: String?, appID: String, arguments _: [String]) async throws {
        _appCalls.append("launch:\(appID)")
    }

    func launchResetting(serial _: String?, appID: String) async throws {
        _appCalls.append("launchResetting:\(appID)")
    }

    func terminate(serial _: String?, appID: String) async throws {
        _appCalls.append("terminate:\(appID)")
    }

    func uninstall(serial _: String?, appID: String) async throws {
        _appCalls.append("uninstall:\(appID)")
    }

    func clearAppData(serial _: String?, appID: String) async throws {
        _appCalls.append("clearAppData:\(appID)")
    }

    func listPackages(serial _: String?) async throws -> String {
        _packageList
    }

    func screenshot(serial _: String?) async throws -> Data {
        Data([0xAB])
    }

    func startRecording(serial _: String?, outputPath: String) async throws {
        _startedRecordings.append(outputPath)
    }

    func stopRecording(serial _: String?) async throws {
        _stoppedRecordings += 1
    }

    func grantPermission(serial _: String?, appID: String, permission: String) async throws {
        _permissionCalls.append("grant:\(appID):\(permission)")
    }

    func revokePermission(serial _: String?, appID: String, permission: String) async throws {
        _permissionCalls.append("revoke:\(appID):\(permission)")
    }

    func openURL(serial _: String?, url: String) async throws {
        _openURLCalls.append(url)
    }

    func forwardPort(serial _: String?, localPort _: Int, remotePort _: Int) async throws {}
    func removeForward(serial _: String?, localPort _: Int) async throws {}

    func calls() -> (startServerCalls: Int, killCalls: [String?]) {
        (startServerCalls, killCalls)
    }

    func appCalls() -> [String] {
        _appCalls
    }

    func permissionCalls() -> [String] {
        _permissionCalls
    }

    // swiftlint:disable:next large_tuple
    func recordingCalls() -> (started: [String], stopped: Int, pulls: [(remotePath: String, localPath: String)]) {
        (_startedRecordings, _stoppedRecordings, _pulledFiles)
    }

    func rawCommands() -> [[String]] {
        _rawCommands
    }

    func stubRawCommand(_ command: [String], outputs: [String], exitCode: Int32 = 0) {
        rawResponses[command] = outputs.map { ProcessResult(exitCode: exitCode, stdout: $0, stderr: "") }
    }

    func failRawCommand(_ command: [String], times: Int) {
        rawFailureCounts[command] = times
    }

    func openURLCalls() -> [String] {
        _openURLCalls
    }

    func setPackageList(_ output: String) {
        _packageList = output
    }

    func setFailingRawCommandSuffix(_ suffix: [String]?, error: (any Error)? = nil) {
        _failingRawCommandSuffix = suffix
        _rawCommandError = error
    }

    func setAVDName(_ name: String, serial: String) {
        _avdNames[serial] = name
    }

    func setDeviceOutputs(_ outputs: [String]) {
        _deviceOutputs = outputs
    }

    func setDumpsysOutput(_ subject: String, output: String) {
        _dumpsysOutputs[subject] = output
    }

    func listDevicesCallCount() -> Int {
        _listDevicesCallCount
    }
}
