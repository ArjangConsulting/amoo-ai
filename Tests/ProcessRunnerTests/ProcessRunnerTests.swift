import AmooCore
import Foundation
import ProcessRunner
import SwiftyShell
import TestCommons
import XCTest

final class ProcessRunnerTests: XCTestCase {
    func testSystemRunnerExecutesCommand() async throws {
        let mock = MockShellExecutor(result: .init(exitCode: 0, stdout: "hello", stderr: ""))
        let runner = SystemProcessRunner(context: mock.context)
        let result = try await runner.run(["printf", "hello"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, "hello")

        let commands = await mock.recordedCommands()
        XCTAssertEqual(commands, [["printf", "hello"]])
    }

    func testSystemRunnerRejectsEmptyCommand() async throws {
        let runner = SystemProcessRunner()
        do {
            _ = try await runner.run([])
            XCTFail("Expected empty command to fail")
        } catch let error as ProcessRunnerError {
            XCTAssertEqual(error, .emptyCommand)
        }
    }

    // `SimctlRunner` shells out to ShipItKit's `Simctl`, which is `#if os(macOS)`-gated (it wraps
    // `xcrun simctl`, an Xcode-only tool) — on Linux `SimctlRunner` is a stub that always throws,
    // so these tests exercising its real command-building behavior only apply on macOS.
    #if os(macOS)
    func testSimctlRunnerPrefixesCommand() async throws {
        let mock = MockShellExecutor(result: .init(exitCode: 0, stdout: "{}", stderr: ""))
        let runner = SimctlRunner(context: mock.context)

        _ = try await runner.run(["list", "devices", "available", "-j"])

        let commands = await mock.recordedCommands()
        XCTAssertEqual(commands, [["xcrun", "simctl", "list", "devices", "available", "-j"]])
    }

    func testSimctlRunnerAppLifecycle() async throws {
        let mock = MockShellExecutor(result: .init(exitCode: 0, stdout: "", stderr: ""))
        let runner = SimctlRunner(context: mock.context)

        try await runner.install(device: "UDID-123", appPath: "/tmp/App.app")
        try await runner.launch(device: "UDID-123", appID: "com.example.app")
        try await runner.terminate(device: "UDID-123", appID: "com.example.app")
        try await runner.uninstall(device: "UDID-123", appID: "com.example.app")

        let commands = await mock.recordedCommands()
        XCTAssertEqual(commands[0], ["xcrun", "simctl", "install", "UDID-123", "/tmp/App.app"])
        XCTAssertEqual(
            commands[1],
            ["xcrun", "simctl", "launch", "--terminate-running-process", "UDID-123", "com.example.app"]
        )
        XCTAssertEqual(commands[2], ["xcrun", "simctl", "terminate", "UDID-123", "com.example.app"])
        XCTAssertEqual(commands[3], ["xcrun", "simctl", "uninstall", "UDID-123", "com.example.app"])
    }

    func testSimctlRunnerListAndInspectionHelpers() async throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>com.example.first</key>
            <dict/>
            <key>com.example.second</key>
            <dict/>
        </dict>
        </plist>
        """
        let mock = MockShellExecutor(results: [
            .init(exitCode: 0, stdout: "devices-json", stderr: ""),
            .init(exitCode: 0, stdout: "app-list", stderr: ""),
            .init(exitCode: 0, stdout: plist, stderr: "")
        ])
        let runner = SimctlRunner(context: mock.context)

        let devices = try await runner.listDevices()
        let apps = try await runner.listApps(device: "booted")
        let appIDs = try await runner.listInstalledAppIDs(device: "booted")

        XCTAssertEqual(devices, "devices-json")
        XCTAssertEqual(apps, "app-list")
        XCTAssertEqual(appIDs, ["com.example.first", "com.example.second"])

        let commands = await mock.recordedCommands()
        XCTAssertEqual(commands[0], ["xcrun", "simctl", "list", "devices", "available", "--json"])
        XCTAssertEqual(commands[1], ["xcrun", "simctl", "listapps", "booted"])
        XCTAssertEqual(commands[2], ["xcrun", "simctl", "listapps", "booted"])
    }

    func testSimctlRunnerReturnsEmptyInstalledAppIDsForInvalidPlist() async throws {
        let mock = MockShellExecutor(result: .init(exitCode: 0, stdout: "not-a-plist", stderr: ""))
        let runner = SimctlRunner(context: mock.context)

        let appIDs = try await runner.listInstalledAppIDs(device: "booted")

        XCTAssertEqual(appIDs, [])
    }

    func testSimctlRunnerConfiguration() async throws {
        let mock = MockShellExecutor(result: .init(exitCode: 0, stdout: "", stderr: ""))
        let runner = SimctlRunner(context: mock.context)

        try await runner.setPermission(
            device: "booted", action: "grant", permission: "camera", appID: "com.example"
        )
        try await runner.setLocation(device: "booted", latitude: 37.77, longitude: -122.42)
        try await runner.clearLocation(device: "booted")
        try await runner.setAppearance(device: "booted", appearance: .dark)
        try await runner.openURL(device: "booted", url: "myapp://test")

        let commands = await mock.recordedCommands()
        XCTAssertEqual(
            commands[0], ["xcrun", "simctl", "privacy", "booted", "grant", "camera", "com.example"]
        )
        XCTAssertEqual(
            commands[1], ["xcrun", "simctl", "location", "booted", "set", "37.77,-122.42"]
        )
        XCTAssertEqual(commands[2], ["xcrun", "simctl", "location", "booted", "clear"])
        XCTAssertEqual(commands[3], ["xcrun", "simctl", "ui", "booted", "appearance", "dark"])
        XCTAssertEqual(commands[4], ["xcrun", "simctl", "openurl", "booted", "myapp://test"])
    }
    #endif

    func testGradleProjectBuilderUsesShipItGradleKit() async throws {
        let mock = MockShellExecutor(result: .init(exitCode: 0, stdout: "BUILD SUCCESSFUL", stderr: ""))
        let builder = GradleProjectBuilder(context: mock.context)

        try await builder.assembleDebug(projectDirectory: "/tmp/project", module: "androidApp")

        let commands = await mock.recordedCommands()
        XCTAssertEqual(
            commands,
            [["gradle", "--no-daemon", ":androidApp:assembleDebug"]]
        )
    }

    #if os(macOS)
    func testSimctlRunnerPropagatesNonZeroExit() async throws {
        let mock = MockShellExecutor(result: .init(exitCode: 1, stdout: "", stderr: "failed"))
        let runner = SimctlRunner(context: mock.context)

        do {
            _ = try await runner.run(["list"])
            XCTFail("Expected non-zero exit to throw")
        } catch let error as ProcessRunnerError {
            switch error {
            case let .nonZeroExit(command, exitCode, stderr):
                XCTAssertEqual(command, "xcrun simctl list")
                XCTAssertEqual(exitCode, 1)
                XCTAssertEqual(stderr, "failed")
            default:
                XCTFail("Unexpected error: \(error)")
            }
        }
    }
    #endif
}

final class MockShellExecutor: @unchecked Sendable {
    private let recorder: ShellCommandRecorder
    let context: ShellContext

    /// No Android SDK variables, so `adb` is not replaced by the path of an SDK installed on this host.
    private static let environment = ProcessInfo.processInfo.environment
        .filter { !["ANDROID_HOME", "ANDROID_SDK_ROOT"].contains($0.key) }

    init(result: ProcessResult) {
        let recorder = ShellCommandRecorder(results: [result])
        self.recorder = recorder
        context = ShellContext(
            executor: MockExecutor { [recorder] command, _ in
                try await recorder.execute(command)
            },
            environment: Self.environment
        )
    }

    init(results: [ProcessResult]) {
        let recorder = ShellCommandRecorder(results: results)
        self.recorder = recorder
        context = ShellContext(
            executor: MockExecutor { [recorder] command, _ in
                try await recorder.execute(command)
            },
            environment: Self.environment
        )
    }

    func recordedCommands() async -> [[String]] {
        await recorder.recordedCommands()
    }
}

actor ShellCommandRecorder {
    private var commands: [[String]] = []
    private var results: ScriptedValues<ShellOutput>

    init(results: [ProcessResult]) {
        self.results = ScriptedValues(
            results.map {
                ShellOutput(stdout: $0.stdout, stderr: $0.stderr, exitCode: $0.exitCode)
            }, exhaustion: .repeatLast
        )
    }

    func execute(_ command: Command) async throws -> ShellOutput {
        commands.append([command.executableName] + command.arguments)
        if results.remainingCount == 0 {
            return (try? results.next()) ?? .init(stdout: "", stderr: "", exitCode: 0)
        }
        return try results.next()
    }

    func recordedCommands() -> [[String]] {
        commands
    }
}
