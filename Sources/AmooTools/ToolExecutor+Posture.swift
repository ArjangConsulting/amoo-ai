import AmooCore
import AmooLogging

extension DriverToolExecutor {
    /// How long a transient posture read waits before its one re-read.
    static let postureRereadDelay: Swift.Duration = .seconds(1)

    func executePosture(
        tool: String,
        arguments: [String: String],
        driver: any PlatformDriver
    ) async throws -> ToolResult {
        if tool == "get_posture" {
            return try await executeGetPosture(driver: driver)
        }
        guard let raw = arguments["posture"], let posture = DevicePosture(rawValue: raw) else {
            throw ToolExecutionError(
                code: "invalid_argument",
                message: "posture must be closed, half_opened, or opened"
            )
        }
        let observed = try await driver.setPosture(posture)
        guard observed == posture else {
            throw ToolExecutionError(
                code: "postcondition_failed", message: "Requested \(raw) but device reports \(observed.rawValue)"
            )
        }
        var fields = await deviceObservation(driver: driver)
        fields["posture"] = .string(observed.rawValue)
        fields["verified"] = .bool(true)
        fields["postcondition_verified"] = .bool(false)
        fields["outcome_status"] = .string("inconclusive")
        return ToolResult(
            content: "Posture verified: \(observed.rawValue). Screen: \(fields["screen_state"] ?? .null);"
                + " foreground: \(fields["foreground_app_id"] ?? .null). App state remains unverified;"
                + " re-query after the display transition.",
            structuredContent: .object(fields)
        )
    }

    /// An observation, so an indeterminate read still succeeds with `posture: "unknown"`; only a
    /// device with no posture at all fails. A transient answer is read once more after a second.
    private func executeGetPosture(driver: any PlatformDriver) async throws -> ToolResult {
        let logger = AmooLogger.forType(Self.self)
        do {
            var observation = try await driver.posture()
            var attempts = 1
            if let reason = observation.indeterminacy, reason.isTransient {
                logger.debug("Posture read again", context: "action=get_posture reason=\(reason.rawValue)")
                try await Task.sleep(for: Self.postureRereadDelay)
                observation = try await driver.posture()
                attempts = 2
            }
            return Self.postureResult(observation, readAttempts: attempts)
        } catch let AmooError.unsupportedCapability(key, reason) {
            logger.info("Posture unsupported", context: "action=get_posture capability=\(key)")
            throw ToolExecutionError(
                code: "unsupported_capability", message: reason, extra: ["capability": .string(key)]
            )
        }
    }

    static func postureResult(_ observation: PostureObservation, readAttempts: Int) -> ToolResult {
        var fields: [String: Value] = [
            "posture": .string(observation.known?.rawValue ?? "unknown"),
            "posture_status": .string(observation.known == nil ? "indeterminate" : "known"),
            "candidates": .array(observation.orderedCandidates.map { .string($0.rawValue) }),
            "source": .string(observation.source),
            "evidence": .object(observation.evidence.mapValues { .string($0) }),
            "settable": .bool(observation.settable),
            "read_attempts": .int(readAttempts)
        ]
        if let reason = observation.indeterminacy {
            fields["reason"] = .string(reason.rawValue)
        }
        if let stale = observation.activeDisplayStale {
            fields["active_display_stale"] = .bool(stale)
        }
        return ToolResult(content: postureSummary(observation), structuredContent: .object(fields))
    }

    private static func postureSummary(_ observation: PostureObservation) -> String {
        let evidence = observation.evidence
        if let posture = observation.known {
            let basis = if observation.source == "devicectl_displays", posture == .closed {
                "cover display active, inner display off; devicectl"
            } else if let state = evidence["hinge_state"] {
                "simulator hinge state \(state)"
            } else if let state = evidence["committed_state"] {
                "committed device state \(state)"
            } else {
                observation.source
            }
            let stale = observation.activeDisplayStale == true
                ? " devicectl still names the other display active; that display read is stale."
                : ""
            return "Posture: \(posture.rawValue) (\(basis)).\(stale)"
        }
        let names = observation.orderedCandidates.map(\.rawValue).joined(separator: " or ")
        let detail = switch observation.indeterminacy ?? .readFailed {
        case .indistinguishable:
            "The inner display is active, which a closed device can also report, so the device is \(names);"
                + " this host cannot tell which."
        case .transitional:
            "The device was mid-fold or asleep when read (\(transitionalBasis(evidence))). Read again once it settles."
        case .readFailed:
            "The posture read failed: \(evidence["error"] ?? evidence["layout"] ?? "no usable answer")."
        case .unrecognizedState:
            if let hinge = evidence["hinge_state"], evidence["committed_state"] == nil {
                "The simulator reported hinge state \(hinge), which is none of closed, half_opened or opened."
            } else {
                "The device committed state \(evidence["committed_state"] ?? "unknown"), which is none of"
                    + " closed, half_opened or opened."
            }
        case .deviceNotResolved:
            "No device was named and the host could not pick exactly one; pass --runtime-id or --device."
        }
        return "Posture: unknown. " + detail
    }

    private static func transitionalBasis(_ evidence: [String: String]) -> String {
        guard let after = evidence["hinge_state"] else { return "both displays active, or both off" }
        guard let before = evidence["hinge_state_before"] else { return "hinge state \(after)" }
        return "hinge state \(before), then \(after)"
    }
}
