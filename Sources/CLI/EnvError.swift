enum EnvError: Error, CustomStringConvertible {
    case physicalDevice(String)
    case macNotLeased
    case noDevice(String)
    case companionFailed(String)
    case appFailed(String)
    /// Booting would take the host past `AMOO_MAX_DEVICES`; nothing was booted.
    case hostFull(HostCapacityReport)
    case invalidHostLimit(String)

    /// What `env up` exits with for ``hostFull(_:)``, so a caller can tell "retry later" from a failure.
    static let hostFullExitCode: Int32 = 5

    var description: String {
        switch self {
        case let .physicalDevice(id):
            "\(id) is a physical device. `amoo env` only uses simulators and emulators."
        case .macNotLeased:
            "`amoo env` only leases simulators and emulators. Start a macOS session directly with platform macos;"
                + " only one session can drive the Mac at a time."
        case let .noDevice(message), let .companionFailed(message), let .appFailed(message):
            message
        case let .hostFull(capacity):
            capacity.refusal
        case let .invalidHostLimit(value):
            "AMOO_MAX_DEVICES must be a positive whole number, got '\(value)'."
        }
    }
}
