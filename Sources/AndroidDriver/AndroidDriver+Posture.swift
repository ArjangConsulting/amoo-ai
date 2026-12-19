import AmooCore
import AmooLogging
import Foundation
import ProcessRunner

public extension AndroidDriver {
    /// Reads the committed state of Android's `device_state` service, which answers on a physical
    /// foldable as well as on the foldable emulator.
    func posture() async throws -> PostureObservation {
        let logger = AmooLogger.forType(Self.self)
        logger.info("Reading device posture", context: "action=posture source=\(Self.postureSource)")
        do {
            let observation = try await readPosture()
            let candidates = observation.orderedCandidates.map(\.rawValue).joined(separator: ",")
            let reason = observation.indeterminacy?.rawValue ?? "none"
            let context = "action=posture device=\(activeSerial ?? "unresolved") candidates=\(candidates)"
            logger.info("Device posture read", context: context + " reason=\(reason)")
            return observation
        } catch {
            let context = "action=posture device=\(activeSerial ?? "unresolved")"
            logger.error("Device posture read failed", error: error, context: context)
            throw error
        }
    }
}

extension AndroidDriver {
    static let postureSource = "android_device_state"

    /// Bound on each `cmd device_state` call, as the posture change's read-back uses.
    private static let postureReadSeconds: TimeInterval = 2

    /// Longest error text kept as evidence.
    private static let maxPostureErrorLength = 200

    private func readPosture() async throws -> PostureObservation {
        if activeSerial == nil {
            let devices: [(serial: String, state: String)]
            do {
                devices = try await connectedDevices().filter { $0.state == "device" }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return Self.postureReadFailed(error, settable: false)
            }
            guard devices.count == 1, let device = devices.first else {
                let evidence = ["connected_devices": String(devices.count)]
                return Self.undeterminedPosture(.deviceNotResolved, evidence: evidence, settable: false)
            }
            resolvedSerial = device.serial
        }
        let settable = activeSerial?.hasPrefix("emulator-") == true
        let output: String
        do {
            output = try await deviceStateOutput(["state"])
        } catch is CancellationError {
            throw CancellationError()
        } catch let AmooError.unsupportedCapability(key, reason) {
            throw AmooError.unsupportedCapability(key: key, reason: reason)
        } catch {
            return Self.postureReadFailed(error, settable: settable)
        }
        let name = Self.committedStateName(output)
        if let posture = Self.committedPosture(output) {
            let evidence = ["committed_state": name ?? posture.rawValue.uppercased()]
            return .determined(posture, source: Self.postureSource, evidence: evidence, settable: settable)
        }
        guard let name else {
            let evidence = ["error": "device_state reported no committed state"]
            return Self.undeterminedPosture(.readFailed, evidence: evidence, settable: settable)
        }
        return try await unrecognizedPosture(committed: name, settable: settable)
    }

    /// A committed state outside the three postures: a device that offers none of them has no
    /// hinge posture; one that does is between them, or in a mode such as a rear-display state.
    private func unrecognizedPosture(committed name: String, settable: Bool) async throws -> PostureObservation {
        let evidence = ["committed_state": name]
        let states: String
        do {
            states = try await deviceStateOutput(["print-states"])
        } catch is CancellationError {
            throw CancellationError()
        } catch let AmooError.unsupportedCapability(key, reason) {
            throw AmooError.unsupportedCapability(key: key, reason: reason)
        } catch {
            return Self.undeterminedPosture(.unrecognizedState, evidence: evidence, settable: settable)
        }
        guard Self.offersFoldStates(states) else {
            throw AmooError.unsupportedCapability(key: "device.posture", reason: "This device offers no fold states.")
        }
        return Self.undeterminedPosture(.unrecognizedState, evidence: evidence, settable: settable)
    }

    /// `adb shell cmd device_state <command>`. A device without the service (before Android 12)
    /// throws `unsupportedCapability`, whether adb reports it as output or as a failed exit.
    private func deviceStateOutput(_ command: [String]) async throws -> String {
        let arguments = adbArgs() + ["shell", "cmd", "device_state"] + command
        let result: ProcessResult
        do {
            result = try await adb.run(arguments, timeoutSeconds: Self.postureReadSeconds)
        } catch let ProcessRunnerError.nonZeroExit(_, _, stderr) where Self.lacksDeviceStateService(stderr) {
            throw Self.noDeviceStateService
        }
        let output = result.stdout + result.stderr
        if Self.lacksDeviceStateService(output) {
            throw Self.noDeviceStateService
        }
        return output
    }

    private static let noDeviceStateService = AmooError.unsupportedCapability(
        key: "device.posture",
        reason: "This device has no device_state service, so it reports no fold posture."
    )

    static func lacksDeviceStateService(_ output: String) -> Bool {
        output.contains("Can't find service: device_state")
    }

    /// The `name` of the `Committed state:` line, such as `REAR_DISPLAY_MODE`.
    static func committedStateName(_ output: String) -> String? {
        guard let line = output.split(whereSeparator: \.isNewline).first(where: {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("Committed state:")
        }), let start = line.range(of: "name='") else { return nil }
        let name = line[start.upperBound...].prefix { $0 != "'" }
        return name.isEmpty ? nil : String(name)
    }

    /// Whether `print-states` offers any of the three fold postures.
    static func offersFoldStates(_ output: String) -> Bool {
        ["name='CLOSED'", "name='HALF_OPENED'", "name='OPENED'"].contains { output.contains($0) }
    }

    private static func undeterminedPosture(
        _ reason: PostureIndeterminacy,
        evidence: [String: String],
        settable: Bool
    ) -> PostureObservation {
        .undetermined(reason, source: postureSource, evidence: evidence, settable: settable)
    }

    private static func postureReadFailed(_ error: any Error, settable: Bool) -> PostureObservation {
        let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        let flat = message.split(whereSeparator: \.isNewline).joined(separator: " ")
        let shown = flat.count > maxPostureErrorLength ? String(flat.prefix(maxPostureErrorLength - 1)) + "…" : flat
        return undeterminedPosture(.readFailed, evidence: ["error": shown], settable: settable)
    }
}
