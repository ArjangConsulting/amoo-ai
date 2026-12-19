import AmooCore
import AmooLogging

public extension IOSDriver {
    /// Host-side and without the companion. A simulator's posture comes from the hinge state
    /// SpringBoard logs (`simulator_hinge_log`), with `devicectl`'s display read as evidence; a
    /// physical foldable's from which display `devicectl` reports active (`devicectl_displays`).
    func posture() async throws -> PostureObservation {
        let logger = AmooLogger.forType(IOSDriver.self)
        let context = "action=posture device=\(deviceID)"
        logger.info("Reading device posture", context: context)
        do {
            let observation = try await backend.posture(device: deviceID)
            logger.info(
                "Device posture read",
                context: context + " source=\(observation.source)"
                    + " candidates=\(observation.orderedCandidates.map(\.rawValue).joined(separator: ","))"
                    + " reason=\(observation.indeterminacy?.rawValue ?? "none")"
                    + " active_display_stale=\(observation.activeDisplayStale.map(String.init) ?? "n/a")"
            )
            return observation
        } catch {
            logger.error("Device posture read failed", error: error, context: context)
            throw error
        }
    }

    /// iOS exposes no host command that moves a hinge, so a posture can be read here but not set.
    func setPosture(_ posture: DevicePosture) async throws -> DevicePosture {
        let reason = backend is SimulatorHostBackend
            ? "An iOS simulator's fold can only be changed in Device Hub (Closed / Partially Open / Open)."
            : "This device's posture cannot be changed from the host."
        let error = AmooError.unsupportedCapability(key: "device.posture.set", reason: reason)
        let context = "action=setPosture device=\(deviceID) state=\(posture.rawValue)"
        AmooLogger.forType(IOSDriver.self).error("Device posture change refused", error: error, context: context)
        throw error
    }
}
