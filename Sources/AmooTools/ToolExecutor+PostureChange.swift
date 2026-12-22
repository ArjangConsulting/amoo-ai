import AmooCore
import AmooLogging

/// `set_posture`: a change the driver verified is a success, one that ended or stayed elsewhere fails
/// as a precondition, and one no read could confirm is the unknown verdict.
extension DriverToolExecutor {
    func executeSetPosture(arguments: [String: String], driver: any PlatformDriver) async throws -> ToolResult {
        guard let raw = arguments["posture"], let posture = DevicePosture(rawValue: raw) else {
            throw ToolExecutionError(
                code: "invalid_argument",
                message: "posture must be closed, half_opened, or opened"
            )
        }
        let timeout = arguments["timeout_ms"].flatMap(Int.init).map { Duration(milliseconds: $0) }
        let change: PostureChange
        do {
            change = try await driver.setPosture(posture, timeout: timeout)
        } catch let failure as PostureChangeFailure {
            return Self.postureChangeFailed(failure, requested: posture)
        } catch let AmooError.unsupportedCapability(key, reason) where key == "device.posture" {
            throw Self.postureUnsupported(key: key, reason: reason)
        } catch let AmooError.unsupportedCapability(key, reason) where key == "device.posture.set" {
            // Only iOS reads instead: Android and the Mac keep reporting that the change is unsupported.
            guard await knownPlatform(driver: driver, arguments: arguments) == .ios else {
                throw AmooError.unsupportedCapability(key: key, reason: reason)
            }
            return try await uncontrollablePosture(requested: posture, driver: driver)
        }
        guard change.posture == posture else {
            throw ToolExecutionError(
                code: "postcondition_failed", message: "Requested \(raw) but device reports \(change.posture.rawValue)"
            )
        }
        if let observation = change.observation {
            return Self.postureChanged(change, observation: observation)
        }
        var fields = await deviceObservation(driver: driver)
        fields["posture"] = .string(raw)
        fields["verified"] = .bool(true)
        fields["postcondition_verified"] = .bool(false)
        fields["outcome_status"] = .string("inconclusive")
        return ToolResult(
            content: "Posture verified: \(raw). Screen: \(fields["screen_state"] ?? .null);"
                + " foreground: \(fields["foreground_app_id"] ?? .null). App state remains unverified;"
                + " re-query after the display transition.",
            structuredContent: .object(fields)
        )
    }

    private static func postureChanged(_ change: PostureChange, observation: PostureObservation) -> ToolResult {
        let raw = change.posture.rawValue
        var fields = postureFields(observation)
        fields["requested"] = .string(raw)
        fields["observed"] = .string(raw)
        fields["verified"] = .bool(true)
        if let changed = change.changed {
            fields["changed"] = .bool(changed)
        }
        if let method = change.method {
            fields["method"] = .string(method)
        }
        if let deviceHub = change.deviceHub {
            fields["device_hub"] = .object(deviceHubFields(deviceHub))
        }
        let headline = change.changed == false
            ? "Posture is already \(raw); nothing to change. "
            : "Posture set to \(raw); re-query elements, since the display changed. "
        return .success(headline + postureSummary(observation), structuredContent: .object(fields))
    }

    /// Maps a failed change to a verdict. A device in another posture is a failed precondition. When
    /// no read can tell, the verdict is unknown even if nothing was pressed, because the device may
    /// already be in the posture; `blocker` then names what stopped the press.
    private static func postureChangeFailed(_ failure: PostureChangeFailure, requested: DevicePosture) -> ToolResult {
        let kind = failure.kind.rawValue
        AmooLogger.forType(Self.self).info(
            "Posture not set",
            context: "action=set_posture state=\(requested.rawValue) kind=\(kind) acted=\(failure.acted)"
        )
        var fields = postureFields(failure.observation)
        fields["requested"] = .string(requested.rawValue)
        fields["observed"] = .string(failure.observation.known?.rawValue ?? "unknown")
        fields["acted"] = .bool(failure.acted)
        var deviceHub = failure.deviceHub.map(deviceHubFields) ?? [:]
        if !failure.candidates.isEmpty {
            deviceHub["candidates"] = .array(failure.candidates.map(candidateFields))
        }
        if !deviceHub.isEmpty {
            fields["device_hub"] = .object(deviceHub)
        }
        let recovery = failure.recovery.map(Value.string)
        guard failure.observation.known != nil, failure.kind != .postureUnknown else {
            if failure.kind != .postureUnknown {
                fields["blocker"] = .string(kind)
            }
            return postureUnknown(
                "set_posture could not tell whether the device is \(requested.rawValue). \(failure.message)",
                observation: failure.observation,
                fields: fields,
                recovery: recovery
            )
        }
        fields["code"] = .string(failure.acted ? "postcondition_failed" : "posture_not_controllable")
        fields["failure_kind"] = .string(kind)
        fields["failure_class"] = .string(ToolFailureClass.precondition)
        fields["recovery"] = .array(recovery)
        return ToolResult(
            content: "set_posture failed (\(kind)): \(failure.message) \(postureSummary(failure.observation)) "
                + failure.recovery.joined(separator: " "),
            isError: true,
            structuredContent: .object(fields)
        )
    }

    private static func deviceHubFields(_ activity: DeviceHubActivity) -> [String: Value] {
        let fields: [String: Value?] = [
            "window": activity.window.map(Value.string),
            "launched": activity.launched.map(Value.bool),
            "window_reopened": activity.windowReopened.map(Value.bool),
            "selection_changed": activity.selectionChanged.map(Value.bool),
            "selection_restored": activity.selectionRestored.map(Value.bool),
            "selection_restore_failed": activity.selectionRestoreFailed.map(Value.bool),
            "press_attempts": activity.pressAttempts.map(Value.int),
            "accessibility_retries": activity.accessibilityRetries.map(Value.int),
            "lock_wait_ms": activity.lockWaitMilliseconds.map(Value.int),
            "recovery": activity.recovery.map(Value.string),
            "app_version": activity.appVersion.map(Value.string)
        ]
        return fields.compactMapValues(\.self)
    }

    private static func candidateFields(_ candidate: DeviceHubCandidate) -> Value {
        var fields: [String: Value] = ["path": .string(candidate.path)]
        if let version = candidate.version {
            fields["version"] = .string(version)
        }
        if let processID = candidate.processID {
            fields["pid"] = .int(Int(processID))
        }
        return .object(fields)
    }
}
