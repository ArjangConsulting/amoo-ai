import AmooCore
import MobileCore
import MobileDevices
import ProcessRunner
import SwiftyShell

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
        } catch is OperationDeadline.DeadlineExceeded {
            throw ProcessRunnerError.deviceUnresponsive(
                operation: "devicectl device info displays", seconds: limitSeconds
            )
        }
    }
}

extension SimulatorPostureReader {
    /// The reader both iOS backends use, running `simctl` and `devicectl` in `shell`.
    static func amoo(shell: ShellContext = .init(), clock: AutomationClock = .system) -> SimulatorPostureReader {
        SimulatorPostureReader(
            logs: SimulatorManager(shell: shell),
            displays: BoundedDisplayReader(displays: PhysicalIOSDeviceManager(shell: shell)),
            clock: clock
        )
    }
}
