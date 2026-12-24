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

    /// Folds a simulator by pressing Device Hub's fold buttons and verifies it from the hinge state. A
    /// physical device cannot be folded from the host.
    func setPosture(_ posture: DevicePosture, timeout: Duration?) async throws -> PostureChange {
        let logger = AmooLogger.forType(IOSDriver.self)
        let context = "action=setPosture device=\(deviceID) state=\(posture.rawValue)"
        logger.info("Changing device posture", context: context)
        do {
            let change = try await backend.setPosture(device: deviceID, posture: posture, timeout: timeout)
            logger.info(
                "Device posture verified",
                context: context + " changed=\(change.changed.map(String.init) ?? "unknown")"
                    + " method=\(change.method ?? "none") recovery=\(change.diagnostics.deviceHub?.recovery ?? "n/a")"
            )
            Self.notePostureWarnings(change)
            return change
        } catch let failure as PostureChangeFailure {
            Self.noteUnrestoredSelection(failure.diagnostics.deviceHub)
            logger.error(
                "Device posture change failed",
                error: failure,
                context: context + " kind=\(failure.kind.rawValue) acted=\(failure.acted)"
            )
            throw failure
        } catch {
            logger.error("Device posture change failed", error: error, context: context)
            throw error
        }
    }

    private static func notePostureWarnings(_ change: PostureChange) {
        if change.posture == .closed, change.observation.activeDisplayStale == true {
            DriverNotes.add(
                "The device is closed, but iOS has not switched its reported display, so screenshots may show the"
                    + " dark inner display until an app comes to the front. Launch the app under test next."
            )
        }
        noteUnrestoredSelection(change.diagnostics.deviceHub)
    }

    /// A failed change can leave Device Hub's selection behind as well as a successful one.
    private static func noteUnrestoredSelection(_ activity: DeviceHubActivity?) {
        guard activity?.selectionRestoreFailed == true else { return }
        DriverNotes.add(
            "Device Hub's earlier selected device could not be put back, so Device Hub may still show this"
                + " simulator. The next fold through Device Hub tries again."
        )
    }
}
