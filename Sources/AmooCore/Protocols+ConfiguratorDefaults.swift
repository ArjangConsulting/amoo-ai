/// What a ``DeviceConfigurator`` reports for an operation its device cannot perform. Kept apart from
/// `Protocols.swift` so that file stays under the length limit.
public extension DeviceConfigurator {
    func setPosture(_: DevicePosture, timeout _: Duration?) async throws -> PostureChange {
        throw AmooError.unsupportedCapability(
            key: "device.posture.set", reason: "This device's posture cannot be changed from the host."
        )
    }

    func posture() async throws -> PostureObservation {
        throw AmooError.unsupportedCapability(key: "device.posture", reason: "This device has no hinge posture.")
    }

    func setDisplayPreset(_: DisplayPreset) async throws -> DeviceDisplayConfiguration {
        throw AmooError.unsupportedCapability(
            key: "device.displayPreset", reason: "Requires an Android resizable emulator."
        )
    }

    func setPermission(_: PermissionChange) async throws {
        throw AmooError.notImplemented("setPermission")
    }

    func setLocation(latitude _: Double, longitude _: Double) async throws {
        throw AmooError.notImplemented("setLocation")
    }

    func clearLocation() async throws {
        throw AmooError.notImplemented("clearLocation")
    }

    func setAppearance(_: Appearance) async throws {
        throw AmooError.notImplemented("setAppearance")
    }

    func setOrientation(_: DeviceOrientation) async throws -> DeviceOrientation {
        throw AmooError.notImplemented("setOrientation")
    }
}
