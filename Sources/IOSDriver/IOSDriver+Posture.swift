import AmooCore
import AmooLogging

public extension IOSDriver {
    /// Host-side: which of a foldable's displays is active, from `devicectl`. Needs no companion.
    func posture() async throws -> PostureObservation {
        let logger = AmooLogger.forType(IOSDriver.self)
        let context = "action=posture device=\(deviceID) source=\(IOSDisplayPosture.source)"
        logger.info("Reading device posture", context: context)
        do {
            let observation = try await backend.posture(device: deviceID)
            logger.info(
                "Device posture read",
                context: context + " candidates=\(observation.orderedCandidates.map(\.rawValue).joined(separator: ","))"
                    + " reason=\(observation.indeterminacy?.rawValue ?? "none")"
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
