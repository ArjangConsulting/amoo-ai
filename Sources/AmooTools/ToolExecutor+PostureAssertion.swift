import AmooCore
import AmooLogging

/// `assert_posture`, and `set_posture` on an iOS device amoo cannot fold. Both decide on
/// one settled posture read: a known posture passes or fails, and a read that cannot tell is the
/// unknown verdict, never a guess in either direction.
extension DriverToolExecutor {
    func executeAssertPosture(arguments: [String: String], driver: any PlatformDriver) async throws -> ToolResult {
        guard let raw = arguments["expected"], let expected = DevicePosture(rawValue: raw) else {
            throw ToolExecutionError(
                code: "invalid_argument",
                message: "expected must be one of closed, half_opened, or opened"
            )
        }
        let logger = AmooLogger.forType(Self.self)
        let (observation, attempts) = try await settledPosture(driver: driver, action: "assert_posture")
        var fields = Self.postureFields(observation, readAttempts: attempts)
        fields["expected"] = .string(expected.rawValue)
        fields["observed"] = .string(observation.known?.rawValue ?? "unknown")
        guard let observed = observation.known else {
            logger.info("Posture assertion could not tell", context: "action=assert_posture expected=\(raw)")
            return Self.postureUnknown(
                "assert_posture could not tell whether the device is \(raw).",
                observation: observation,
                fields: fields,
                recovery: Self.unknownRecovery(target: expected)
            )
        }
        fields["passed"] = .bool(observed == expected)
        guard observed == expected else {
            logger.info(
                "Posture assertion failed",
                context: "action=assert_posture expected=\(raw) observed=\(observed.rawValue)"
            )
            fields["code"] = .string("posture_mismatch")
            fields["failure_kind"] = .failureKind(.postureMismatch)
            fields["failure_class"] = .string(ToolFailureClass.precondition)
            fields["recovery"] = .array(Self.mismatchRecovery(target: expected, observation: observation))
            return ToolResult(
                content: "assert_posture failed: expected \(raw), but the device is \(observed.rawValue). "
                    + Self.postureSummary(observation),
                isError: true,
                structuredContent: .object(fields)
            )
        }
        logger.debug("Posture assertion passed", context: "action=assert_posture expected=\(raw)")
        return .success(
            "Posture is \(raw), as expected. " + Self.postureSummary(observation),
            structuredContent: .object(fields)
        )
    }

    /// `set_posture` where the driver cannot move the hinge (a physical iOS foldable): the posture is read instead.
    /// Already in the requested posture is a success with `changed: false`; definitely in another fails as
    /// `posture_not_controllable`; a read that cannot tell is unknown. `timeout` bounds the reading.
    func uncontrollablePosture(
        requested: DevicePosture,
        timeout: Duration?,
        driver: any PlatformDriver
    ) async throws -> ToolResult {
        let logger = AmooLogger.forType(Self.self)
        let raw = requested.rawValue
        let (observation, attempts): (PostureObservation, Int)
        do {
            (observation, attempts) = try await settledPosture(
                driver: driver,
                action: "set_posture",
                deadline: timeout.map { .now + .milliseconds(max(1, $0.milliseconds)) }
            )
        } catch is OperationDeadline.DeadlineExceeded {
            throw ToolExecutionError(
                code: "deadline_exceeded",
                message: "The posture could not be read within the time budget. Nothing was changed on the device.",
                extra: ["dispatch_status": .string("not_dispatched"), "acted": .bool(false)]
            )
        }
        var fields = Self.postureFields(observation, readAttempts: attempts)
        fields["requested"] = .string(raw)
        fields["observed"] = .string(observation.known?.rawValue ?? "unknown")
        guard let observed = observation.known else {
            fields["acted"] = .bool(false)
            logger.info("Posture change could not be checked", context: "action=set_posture state=\(raw)")
            return Self.postureUnknown(
                "set_posture could not tell whether the device is already \(raw), and amoo cannot fold a"
                    + " physical iOS foldable.",
                observation: observation,
                fields: fields,
                recovery: Self.unknownRecovery(target: requested)
            )
        }
        guard observed == requested else {
            logger.info(
                "Posture not controllable",
                context: "action=set_posture state=\(raw) observed=\(observed.rawValue)"
            )
            fields["acted"] = .bool(false)
            fields["code"] = .string("posture_not_controllable")
            fields["failure_kind"] = .failureKind(.postureNotControllable)
            fields["failure_class"] = .string(ToolFailureClass.precondition)
            fields["recovery"] = .array([
                .string(
                    "Fold the device to \(raw) by hand, then run this step again."
                )
            ])
            return ToolResult(
                content: "set_posture failed: amoo cannot fold a physical iOS foldable, and the device is"
                    + " \(observed.rawValue), not \(raw). " + Self.postureSummary(observation),
                isError: true,
                structuredContent: .object(fields)
            )
        }
        logger.info("Posture already as requested", context: "action=set_posture state=\(raw)")
        fields["changed"] = .bool(false)
        fields["verified"] = .bool(true)
        return .success(
            "Posture is already \(raw); nothing to change. " + Self.postureSummary(observation),
            structuredContent: .object(fields)
        )
    }

    static func postureUnknown(
        _ headline: String,
        observation: PostureObservation,
        fields: [String: Value],
        recovery: [Value]
    ) -> ToolResult {
        var fields = fields
        fields["passed"] = .bool(false)
        fields["code"] = .string("posture_unknown")
        fields["failure_kind"] = .failureKind(.postureUnknown)
        fields["recovery"] = .array(recovery)
        let steps = recovery.compactMap(\.stringValue).joined(separator: " ")
        return .unknown(headline + " " + postureSummary(observation) + " " + steps, structuredContent: fields)
    }

    private static func unknownRecovery(target: DevicePosture) -> [Value] {
        [
            .string("Read the posture again with get_posture; a fold in progress settles within a second."),
            .string(
                "Add a set_posture posture=\(target.rawValue) step before this one, so the run starts from a"
                    + " known posture."
            ),
            .string("Or fold the device to \(target.rawValue) by hand and run again.")
        ]
    }

    private static func mismatchRecovery(target: DevicePosture, observation: PostureObservation) -> [Value] {
        if observation.settable {
            return [.string("Add a set_posture posture=\(target.rawValue) step before this assertion.")]
        }
        let byHand = Value.string(
            "Fold the device to \(target.rawValue) by hand (Device Hub's Closed, Partially Open and"
                + " Open buttons on an iOS simulator), then run again."
        )
        guard observation.source == "simulator_hinge_log" else { return [byHand] }
        return [byHand, .string("`amoo preflight --platform ios` says what set_posture needs to fold a simulator.")]
    }
}
