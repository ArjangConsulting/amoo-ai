import AmooCore
import MobileCore
import MobileDeviceHub
import MobileDevices

public extension SimulatorHostBackend {
    /// The hinge state SpringBoard logs decides; `devicectl device info displays` tells a one-display
    /// simulator (no posture) apart and is kept as evidence, never overriding the hinge line.
    ///
    /// devicectl does not accept `booted`, so that alias resolves to the one booted simulator. With
    /// none or several booted it reads nothing rather than pick one.
    func posture(device: String) async throws -> PostureObservation {
        switch try await postureTarget(device) {
        case let .unresolved(observation):
            return observation
        case let .simulator(udid):
            let read = try await throwingPostureErrors { try await postureReader.posture(of: udid) }
            return await PostureObservation(read, settable: deviceHub.availability().canControl)
        }
    }

    /// Presses Device Hub's fold button for the simulator and reads the hinge back. A simulator
    /// already in `posture` is not touched. Without `timeout` the whole change may take 180 seconds.
    ///
    /// The budget covers every host read and wait. Only putting Device Hub's selection back runs after it.
    func setPosture(device: String, posture: DevicePosture, timeout: AmooCore.Duration?) async throws -> PostureChange {
        let duration = timeout.map { Swift.Duration.milliseconds(max(1, $0.milliseconds)) }
            ?? SimulatorPostureSetter.defaultTimeout
        let budget = OperationBudget(duration)
        do {
            let target = try await foldTarget(device, budget: budget)
            return try await OperationDeadline.$current.withValue(budget.deadline) {
                try await fold(target, into: posture)
            }
        } catch is OperationDeadline.DeadlineExceeded {
            throw PostureChangeFailure.expiredBeforeChange(
                observation: .undetermined(.readFailed, source: SimulatorHingeLog.source)
            )
        }
    }
}

private extension SimulatorHostBackend {
    enum PostureTarget {
        case simulator(String)
        /// `booted` did not name exactly one simulator; the observation says why.
        case unresolved(PostureObservation)
    }

    /// The simulator to fold, and the time left to fold it.
    struct FoldTarget {
        var udid: String
        var settable: Bool
        var remaining: Swift.Duration
    }

    /// Throws `DeadlineExceeded` only before Device Hub is reached: later expired reads name no posture instead.
    func fold(_ target: FoldTarget, into posture: DevicePosture) async throws -> PostureChange {
        let setter = SimulatorPostureSetter(
            reader: postureReader,
            deviceHub: deviceHub,
            simulators: DeadlineSimulatorList(simulators: simulators),
            clock: clock.endingSleepsAtDeadline
        )
        do {
            let change = try await throwingPostureErrors {
                try await setter.setPosture(posture.foldPosture, of: target.udid, timeout: target.remaining)
            }
            return PostureChange(change, settable: target.settable)
        } catch let failure as SimulatorPostureChangeFailure {
            // No session means the time ran out before any window of Device Hub was used.
            if failure.kind == .deviceHub(.timeout), failure.session == nil {
                let expired = PostureChangeFailure.expiredBeforeChange(
                    observation: PostureObservation(failure.before, settable: target.settable)
                )
                throw PostureChangeFailure(
                    kind: expired.kind,
                    message: expired.message,
                    acted: false,
                    observation: expired.observation,
                    recovery: expired.recovery + [
                        "If a longer timeout_ms fails the same way, bring Device Hub to the front once so it loads."
                    ]
                )
            }
            throw PostureChangeFailure(failure, udid: target.udid, settable: target.settable)
        }
    }

    func foldTarget(_ device: String, budget: OperationBudget) async throws -> FoldTarget {
        let target = try await OperationDeadline.read(until: budget.deadline) { try await postureTarget(device) }
        let udid: String
        switch target {
        case let .simulator(resolved):
            udid = resolved
        case let .unresolved(observation):
            throw PostureChangeFailure(
                kind: .postureUnknown,
                message: "No single booted simulator could be picked, so nothing was read or changed.",
                acted: false,
                observation: observation,
                recovery: ["Name the device with --runtime-id or --device."]
            )
        }
        let settable = try await OperationDeadline.read(until: budget.deadline) {
            await deviceHub.availability().canControl
        }
        return try FoldTarget(udid: udid, settable: settable, remaining: budget.remaining())
    }

    func postureTarget(_ device: String) async throws -> PostureTarget {
        guard device == "booted" else { return .simulator(device) }
        let booted: [String]
        do {
            let list = try await simctl.listDevices()
            booted = try Self.bootedSimulatorIDs(json: list)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let evidence = FoldDisplayPosture.observation(readError: error).evidence
            return .unresolved(.undetermined(.readFailed, source: SimulatorHingeLog.source, evidence: evidence))
        }
        guard booted.count == 1, let udid = booted.first else {
            let evidence = ["booted_simulators": String(booted.count)]
            return .unresolved(.undetermined(.deviceNotResolved, source: SimulatorHingeLog.source, evidence: evidence))
        }
        return .simulator(udid)
    }
}

/// Runs a posture read or change, translating the shared kit's errors into amoo's.
func throwingPostureErrors<Result>(_ body: () async throws -> Result) async throws -> Result {
    do {
        return try await body()
    } catch let error as FoldPostureReadError {
        throw AmooError.unsupportedCapability(key: "device.posture", reason: error.localizedDescription)
    } catch let MobileKitError.notFound(message) {
        throw AmooError.deviceNotFound(message)
    } catch let MobileKitError.invalidRequest(message) {
        throw AmooError.deviceNotFound(message)
    }
}
