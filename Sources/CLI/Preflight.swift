import AdbKit
import AmooCore
import Foundation
import GradleKit
import IOSDriver
import MobileDeviceHub
import ProcessRunner
import SwiftyShell
import SwiftyTerminal

public enum PreflightPlatform: String, Sendable {
    case iOS = "ios"
    case android
    /// This Mac's desktop. Opt-in, so `all` does not include it.
    case macOS = "macos"
    case all
}

public enum PreflightStatus: String, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    /// Something optional is missing. Reported, but does not fail preflight — used for
    /// tooling only some workflows need, like physical-device support.
    case warn = "WARN"
}

public struct PreflightCheck: Sendable, Equatable {
    public var id: String
    public var status: PreflightStatus
    public var message: String
    public var remediation: String

    public init(id: String, status: PreflightStatus, message: String, remediation: String) {
        self.id = id
        self.status = status
        self.message = message
        self.remediation = remediation
    }
}

public struct PreflightReport: Sendable, Equatable {
    public var platform: PreflightPlatform
    public var checks: [PreflightCheck]

    public init(platform: PreflightPlatform, checks: [PreflightCheck]) {
        self.platform = platform
        self.checks = checks
    }

    public var hasFailures: Bool {
        checks.contains(where: { $0.status == .fail })
    }
}

public protocol PreflightChecking: Sendable {
    func run(platform: PreflightPlatform) async -> PreflightReport
}

public struct DefaultPreflightChecker: PreflightChecking {
    private let shellContext: ShellContext
    private let deviceHubAvailability: @Sendable () async -> DeviceHubAvailability

    public init(processRunner: any ProcessRunner = SystemProcessRunner()) {
        self.init(processRunner: processRunner) { await DeviceHubSupport.controller().availability() }
    }

    init(
        processRunner: any ProcessRunner,
        deviceHubAvailability: @escaping @Sendable () async -> DeviceHubAvailability
    ) {
        self.deviceHubAvailability = deviceHubAvailability
        shellContext = ShellContext(
            executor: ProcessRunnerCommandExecutor(processRunner: processRunner)
        )
    }

    public func run(platform: PreflightPlatform) async -> PreflightReport {
        var checks: [PreflightCheck] = []

        if platform == .all || platform == .iOS {
            // Do not hold an exclusive mutable access to `checks` across the async probe.
            // Evaluating `iOSChecks()` inside append's argument can trigger Swift's runtime
            // exclusivity check (and crash preflight on machines without Xcode tools).
            let iosChecks = await iOSChecks()
            checks.append(contentsOf: iosChecks)
        }

        if platform == .all || platform == .android {
            let adbCheck = await check(
                id: "android.adb",
                commandDescription: "adb version",
                remediation: "Install Android platform-tools and add `adb` to PATH."
            ) {
                try await Adb(context: shellContext).rawArguments(["version"]).run().processResult
            }
            checks.append(adbCheck)
            checks.append(androidJDKCheck())
        }

        if platform == .macOS {
            let macChecks = await macOSChecks()
            checks.append(contentsOf: macChecks)
        }

        return PreflightReport(platform: platform, checks: checks)
    }

    /// The companion's Gradle build needs a JDK in AGP's supported range. Reported here because
    /// a too-new JDK fails deep inside Gradle with an error that mentions neither.
    private func androidJDKCheck() -> PreflightCheck {
        let remediation = """
        Install a JDK between \(AndroidJDK.minimumMajorVersion) and \
        \(AndroidJDK.maximumMajorVersion) — `brew install --cask temurin@21` — or point \
        JAVA_HOME at one you already have. Homebrew's `openjdk` is too new for AGP.
        """
        guard let javaHome = AndroidJDK.resolveJavaHome() else {
            return PreflightCheck(
                id: "android.jdk",
                status: .fail,
                message: "No JDK \(AndroidJDK.minimumMajorVersion)–\(AndroidJDK.maximumMajorVersion) found."
                    + " The Android companion build will fail.",
                remediation: remediation
            )
        }
        let version = AndroidJDK.majorVersion(ofJavaHome: javaHome).map(String.init) ?? "unknown"
        return PreflightCheck(
            id: "android.jdk",
            status: .pass,
            message: "JDK \(version) at \(javaHome)",
            remediation: remediation
        )
    }

    /// Simulator tooling is required; physical-device tooling is opt-in and only warns,
    /// since most workflows never touch real hardware.
    private func iOSChecks() async -> [PreflightCheck] {
        var checks: [PreflightCheck] = []

        let xcodeCheck = await check(
            id: "ios.xcode-select",
            commandDescription: "xcode-select -p",
            remediation: "Install Xcode Command Line Tools and select an active developer directory."
        ) {
            // A plain `Command` rather than XcodeBuildKit's `XcodeSelect` (macOS-only type):
            // on Linux `xcode-select` genuinely isn't installed, so this fails the same way
            // any other missing-tool check does, through the same process-runner path.
            try await Command("xcode-select").args(["-p"]).run(in: shellContext).processResult
        }
        checks.append(xcodeCheck)
        let simctlCheck = await check(
            id: "ios.simctl",
            commandDescription: "xcrun simctl list devices available --json",
            remediation: "Install Xcode simulator runtimes and ensure `xcrun simctl` is available."
        ) {
            let output = try await SimctlRunner(context: shellContext).listDevices()
            return ProcessResult(exitCode: 0, stdout: output, stderr: "")
        }
        checks.append(simctlCheck)
        let deviceCheck = await check(
            id: "ios.devicectl",
            commandDescription: "xcrun devicectl list devices --json-output -",
            remediation: """
            Needed only for physical iOS devices. Requires Xcode 15 or later; \
            simulators do not use it.
            """,
            failureStatus: .warn
        ) {
            let output = try await DeviceCtlRunner(context: shellContext).listDevices()
            return ProcessResult(exitCode: 0, stdout: output, stderr: "")
        }
        checks.append(deviceCheck)
        let proxyCheck = await check(
            id: "ios.iproxy",
            commandDescription: "which iproxy",
            remediation: """
            Needed only for physical iOS devices, to tunnel to the companion over \
            USB — `devicectl` has no port forwarding of its own.
            Install with: brew install libimobiledevice
            (`iproxy` ships in libusbmuxd, which that formula pulls in and links.)
            """,
            failureStatus: .warn
        ) {
            try await Command("which").args(["iproxy"]).run(in: shellContext).processResult
        }
        checks.append(proxyCheck)
        let deviceHub = await deviceHubAvailability()
        checks.append(Self.deviceHubPostureCheck(deviceHub))

        return checks
    }

    /// `set_posture` folds an iOS simulator by pressing Device Hub's buttons. Only foldable simulators
    /// need it, so anything missing is a warning.
    static func deviceHubPostureCheck(_ availability: DeviceHubAvailability) -> PreflightCheck {
        let error = DeviceHubError.unavailable(availability)
        let message = switch availability {
        case .running:
            "set_posture can fold a foldable simulator through Device Hub."
        case .launchable:
            "set_posture can fold a foldable simulator through Device Hub, which it starts when needed."
        default:
            "Needed only to fold a foldable simulator with set_posture. "
                + (error.errorDescription ?? "Device Hub cannot be used.")
        }
        return PreflightCheck(
            id: "ios.device-hub-posture",
            status: availability.canControl ? .pass : .warn,
            message: message,
            remediation: DeviceHubSupport.recovery(for: error)
        )
    }

    /// Xcode builds the macOS companion; Automation Mode is what macOS requires before UI tests may
    /// drive the desktop, and without it every companion launch stops at an authentication prompt.
    private func macOSChecks() async -> [PreflightCheck] {
        let xcodeCheck = await check(
            id: "macos.xcode-select",
            commandDescription: "xcode-select -p",
            remediation: "Install Xcode and select it with `sudo xcode-select -s /Applications/Xcode.app`."
        ) {
            try await Command("xcode-select").args(["-p"]).run(in: shellContext).processResult
        }
        let output = try? await Command("automationmodetool").run(in: shellContext).processResult
        return [
            xcodeCheck,
            Self.automationModeCheck(output: output.map { $0.stdout + $0.stderr }),
            Self.backgroundInputCheck(missing: SystemMacBackgroundInput().missingPermissions())
        ]
    }

    /// `--mac-input background` presses, types and captures from the host, which macOS allows only
    /// with Accessibility and Screen Recording for the app amoo runs in. Foreground input needs
    /// neither, so a missing permission is a warning.
    static func backgroundInputCheck(missing: [String]) -> PreflightCheck {
        PreflightCheck(
            id: "macos.background-input",
            status: missing.isEmpty ? .pass : .warn,
            message: missing.isEmpty
                ? "`--mac-input background` can drive apps without moving your cursor or taking focus."
                :
                "`--mac-input background` needs \(missing.joined(separator: " and ")); foreground input works without.",
            remediation: "Grant Accessibility and Screen Recording to the app amoo runs in (your terminal, or the app"
                + " hosting your agent) in System Settings > Privacy & Security, then restart that app."
        )
    }

    /// Reads `automationmodetool`'s status. Passing means UI tests can enable Automation Mode
    /// themselves; otherwise each companion launch would wait on a password prompt nobody answers.
    static func automationModeCheck(output: String?) -> PreflightCheck {
        let remediation = """
        Run in a terminal (it asks for your password once): \
        sudo automationmodetool enable-automationmode-without-authentication
        """
        guard let output else {
            return PreflightCheck(
                id: "macos.automation-mode",
                status: .fail,
                message: "`automationmodetool` is not available; macOS UI automation needs macOS 13 or later.",
                remediation: remediation
            )
        }
        let lowered = output.lowercased()
        let ready = lowered.contains("does not require") || lowered.contains("automation mode is enabled")
        let status = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return PreflightCheck(
            id: "macos.automation-mode",
            status: ready ? .pass : .fail,
            message: ready
                ? "UI automation can start without a password prompt."
                : "UI automation needs authentication to start: \(status)",
            remediation: remediation
        )
    }

    private func check(
        id: String,
        commandDescription: String,
        remediation: String,
        failureStatus: PreflightStatus = .fail,
        run: () async throws -> ProcessResult
    ) async -> PreflightCheck {
        do {
            let result = try await run()
            if result.exitCode == 0 {
                return PreflightCheck(
                    id: id,
                    status: .pass,
                    message: "Command succeeded: \(commandDescription)",
                    remediation: remediation
                )
            }

            let detail = result.stderr.isEmpty ? result.stdout : result.stderr
            return PreflightCheck(
                id: id,
                status: failureStatus,
                message: "Exit \(result.exitCode): \(detail.trimmingCharacters(in: .whitespacesAndNewlines))",
                remediation: remediation
            )
        } catch {
            return PreflightCheck(
                id: id,
                status: failureStatus,
                message: "Execution failed: \(error)",
                remediation: remediation
            )
        }
    }
}

public func renderPreflightReport(_ report: PreflightReport) -> String {
    var lines: [String] = []
    let statusText =
        report.hasFailures
            ? styled("FAIL", .bold, .red)
            : styled("PASS", .bold, .green)
    lines.append("preflight \(statusText) [\(report.platform.rawValue)]")

    for check in report.checks {
        let badge: String = switch check.status {
        case .pass: styled("[PASS]", .green)
        case .warn: styled("[WARN]", .yellow)
        case .fail: styled("[FAIL]", .red)
        }
        lines.append("\(badge) \(check.id) - \(check.message)")
        if check.status != .pass {
            lines.append("  \(styled("remediation:", .yellow)) \(check.remediation)")
        }
    }

    return lines.joined(separator: "\n")
}
