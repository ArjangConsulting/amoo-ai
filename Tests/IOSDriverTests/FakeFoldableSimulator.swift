import Foundation
@testable import IOSDriver
import MobileCore
import MobileDeviceHub
import MobileDevices
import SwiftyShell
import Synchronization

// swiftlint:disable multiline_arguments

/// A foldable simulator as `simctl` and `devicectl` report it, folded by presses in a fake Device Hub.
final class FakeFoldableSimulator: Sendable {
    struct State {
        /// SpringBoard's `hingeState:`; `nil` logs no hinge line.
        var hinge: String?
        var displayCount = 2
        /// The displays keep naming the inner one active while closed.
        var stale = false
        /// Whether a close leaves the displays stale, one entry per close; absent means fresh.
        var staleAfterClose: [Bool] = []
        /// The simulators `simctl list` reports, as UDID, name and state.
        var simulators = [("SIM-A", "Example Fold", "Booted")]
        var availability = DeviceHubAvailability.running(DeviceHubApp(path: "/Example/DeviceHub.app"))
        /// Thrown when a session starts, before any press.
        var sessionError: DeviceHubError?
        /// Thrown when a session's presses are done.
        var errorAfterPress: DeviceHubError?
        var selectionRestored = true
        var selectionRestoreFailed = false
        /// Presses are taken and the hinge stays where it is.
        var ignoresPresses = false
        /// A command naming one of these subcommands (`log`, `displays` or `list`) answers only when cancelled.
        var hungSubcommands: Set<String> = []
        /// Subcommands that hang from the first press on.
        var hungAfterPress: Set<String> = []
        /// How far the code under test has slept, which takes no real time.
        var elapsed = Swift.Duration.zero
        var presses: [DeviceHubPose] = []
        var commands: [[String]] = []
    }

    private let state: Mutex<State>
    private let started = ContinuousClock.now
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init(hinge: String?, _ change: (inout State) -> Void = { _ in }) {
        var initial = State(hinge: hinge)
        change(&initial)
        state = Mutex(initial)
    }

    var presses: [DeviceHubPose] {
        state.withLock { $0.presses }
    }

    var elapsed: Swift.Duration {
        state.withLock { $0.elapsed }
    }

    /// The devices commands named, by subcommand (`log` or `displays`).
    func devicesRead(by subcommand: String) -> [String] {
        state.withLock { $0.commands }.filter { $0.contains(subcommand) }.compactMap { arguments in
            arguments.lazy.map { $0.replacing("--device=", with: "") }
                .first { $0.hasPrefix("SIM-") || $0.hasPrefix("DEVICE-") }
        }
    }

    var shell: ShellContext {
        ShellContext(executor: MockExecutor { command, _ in
            let hung = self.state.withLock { $0.hungSubcommands }
            if !hung.isDisjoint(with: command.arguments) {
                try await Task.sleep(for: .seconds(60))
            }
            return self.answer(command.arguments)
        })
    }

    /// Real time plus every sleep, and sleeping returns at once.
    var clock: AutomationClock {
        AutomationClock(
            now: { self.now.addingTimeInterval((self.elapsed + self.started.duration(to: .now)) / .seconds(1)) },
            sleep: { duration in
                try Task.checkCancellation()
                self.state.withLock { $0.elapsed += duration }
            },
            timeZone: .gmt
        )
    }

    var reader: SimulatorPostureReader {
        .amoo(shell: shell, clock: clock)
    }

    var backend: SimulatorHostBackend {
        SimulatorHostBackend(
            simctl: MockSimctlRunner(),
            postureReader: reader,
            deviceHub: self,
            simulators: SimulatorManager(shell: shell),
            clock: clock
        )
    }

    private func answer(_ arguments: [String]) -> ShellOutput {
        let text = state.withLock { state -> String in
            state.commands.append(arguments)
            if arguments.contains("log") {
                return log(state.hinge)
            }
            if arguments.contains("displays") {
                return Self.displays(count: state.displayCount, inner: state.hinge != "Closed" || state.stale)
            }
            let devices = state.simulators.map { #"{"udid": "\#($0.0)", "name": "\#($0.1)", "state": "\#($0.2)"}"# }
            return #"{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-3": ["#
                + devices.joined(separator: ", ") + "]}}"
        }
        return ShellOutput(stdout: text, stderr: "", exitCode: 0)
    }

    private func log(_ hinge: String?) -> String {
        let header = "Timestamp               Ty Process[PID:TID]\n"
        guard let hinge else { return header }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return header + formatter.string(from: now.addingTimeInterval(-5))
            + " Df SpringBoard[100:2a] Sending MagicPose event to client: CMMagicPoseEvent"
            + " hingeState:\(hinge) tabletopPose:Ambiguous\n"
    }

    private static func displays(count: Int, inner: Bool) -> String {
        let entries = [("LCD", 1398, 2034, !inner), ("LCD-1", 2007, 2853, inner)].prefix(count).map { display in
            #"{"uniqueId": "\#(display.0)-id", "name": "\#(display.0)", "active": \#(display.3),"#
                + #" "backlightState": "activeOn", "nativeSize": [\#(display.1), \#(display.2)],"#
                + #" "type": {"integrated": {}}}"#
        }
        return #"{"info": {"outcome": "success"}, "result": {"displays": ["#
            + entries.joined(separator: ", ") + "]}}"
    }
}

extension FakeFoldableSimulator: DeviceHubControlling, DeviceHubPoseControls {
    func availability() async -> DeviceHubAvailability {
        state.withLock { $0.availability }
    }

    func choosing(application _: String?) -> any DeviceHubControlling {
        self
    }

    func withPoseControls<T: Sendable>(
        for target: DeviceHubTarget,
        deadline: Date,
        _ body: @Sendable (any DeviceHubPoseControls) async throws -> T
    ) async throws -> (value: T, report: DeviceHubSessionReport) {
        try await withPoseControls(for: target, deadline: deadline, sessionEnded: { _ in }, body)
    }

    func withPoseControls<T: Sendable>(
        for _: DeviceHubTarget,
        deadline: Date,
        sessionEnded: @Sendable (DeviceHubSessionReport) -> Void,
        _ body: @Sendable (any DeviceHubPoseControls) async throws -> T
    ) async throws -> (value: T, report: DeviceHubSessionReport) {
        guard clock.now() < deadline else {
            throw DeviceHubError.timedOut(phase: "start", accessibilityTimeouts: 0)
        }
        defer { sessionEnded(report) }
        if let error = state.withLock({ $0.sessionError }) {
            throw error
        }
        let value = try await body(self)
        if let error = state.withLock({ $0.errorAfterPress }) {
            throw error
        }
        return (value, report)
    }

    private var report: DeviceHubSessionReport {
        state.withLock { state in
            DeviceHubSessionReport(
                window: .main, selectionChanged: true, selectionRestored: state.selectionRestored,
                lockWaitSeconds: 0.25, pressAttempts: state.presses.count, appVersion: "27.3",
                windowReopened: true, selectionRestoreFailed: state.selectionRestoreFailed
            )
        }
    }

    func press(_ pose: DeviceHubPose) async throws -> DeviceHubPressReport {
        state.withLock { state in
            state.presses.append(pose)
            state.hungSubcommands.formUnion(state.hungAfterPress)
            guard !state.ignoresPresses else { return }
            state.hinge = switch pose {
            case .closed: "Closed"
            case .partiallyOpen: "PartiallyOpen"
            case .open: "OpenFlat"
            }
            state.stale = pose == .closed && !state.staleAfterClose.isEmpty ? state.staleAfterClose
                .removeFirst() : false
        }
        return DeviceHubPressReport(attempts: 1, confirmedByAccessibility: true)
    }
}

// swiftlint:enable multiline_arguments
