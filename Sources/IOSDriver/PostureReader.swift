import AmooCore
import MobileCore
import MobileDeviceHub
import MobileDevices
import ProcessRunner
import SwiftyShell
import XcrunKit

/// Reads displays with a shorter process bound than the shared reader's, because a wedged
/// `devicectl` must not hold a posture read for a minute.
struct BoundedDisplayReader: DeviceDisplayReading {
    let displays: any DeviceDisplayReading
    var limitSeconds = 15

    func displays(on udid: String) async throws -> CoreDeviceDisplays {
        do {
            return try await OperationDeadline.read(until: .now + .seconds(limitSeconds)) {
                try await displays.displays(on: udid)
            }
        } catch is OperationDeadline.DeadlineExceeded where !callerIsOutOfTime {
            throw ProcessRunnerError.deviceUnresponsive(
                operation: "devicectl device info displays", seconds: limitSeconds
            )
        }
    }

    private var callerIsOutOfTime: Bool {
        OperationDeadline.current.map { $0 <= .now } ?? false
    }
}

/// Ends a hinge log read at the caller's deadline. The shared reader bounds each read on its own, for
/// up to 40 seconds together, whatever time the caller has left.
struct DeadlineLogReader: SimulatorLogReading {
    let logs: any SimulatorLogReading

    func readLog(
        of udid: String,
        options: SimctlLogShowOptions,
        timeout: Swift.Duration
    ) async throws -> SimctlLogResult {
        try await OperationDeadline.read { try await logs.readLog(of: udid, options: options, timeout: timeout) }
    }
}

/// Ends a simulator listing at the caller's deadline.
struct DeadlineSimulatorList: SimulatorListing {
    let simulators: any SimulatorListing

    func list(availableOnly: Bool) async throws -> [Simulator] {
        try await OperationDeadline.read { try await simulators.list(availableOnly: availableOnly) }
    }
}

extension AutomationClock {
    /// This clock with every sleep cut short at the caller's deadline, where the next read then fails.
    var endingSleepsAtDeadline: AutomationClock {
        AutomationClock(
            now: now,
            sleep: { try await sleep(OperationDeadline.remaining(cappedAt: $0)) },
            timeZone: timeZone
        )
    }
}

extension SimulatorPostureReader {
    /// The reader both iOS backends use, running `simctl` and `devicectl` in `shell`. Its reads and waits
    /// end at the caller's `OperationDeadline`, if there is one.
    static func amoo(shell: ShellContext = .init(), clock: AutomationClock = .system) -> SimulatorPostureReader {
        SimulatorPostureReader(
            logs: DeadlineLogReader(logs: SimulatorManager(shell: shell)),
            displays: BoundedDisplayReader(displays: PhysicalIOSDeviceManager(shell: shell)),
            clock: clock.endingSleepsAtDeadline
        )
    }
}
