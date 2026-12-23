/// What a posture change did and how it was verified.
public struct PostureChange: Sendable, Equatable {
    /// The posture the device is in now.
    public let posture: DevicePosture
    /// Whether the device was in another posture before; `nil` when that was not established.
    public let changed: Bool?
    /// The read that verified ``posture``.
    public let observation: PostureObservation
    /// What moved the hinge, such as `device_hub` when one of its buttons was pressed; `nil` when nothing
    /// was, or it is not reported.
    public let method: String?
    /// Evidence specific to the backend.
    public let diagnostics: PostureDiagnostics

    /// Creates a result.
    public init(
        posture: DevicePosture,
        changed: Bool? = nil,
        observation: PostureObservation,
        method: String? = nil,
        diagnostics: PostureDiagnostics = .init()
    ) {
        self.posture = posture
        self.changed = changed
        self.observation = observation
        self.method = method
        self.diagnostics = diagnostics
    }
}

/// A posture change that did not end in the requested posture.
public struct PostureChangeFailure: Error, Sendable, Equatable {
    /// Why it failed. The raw values are the `failure_kind` of tool results.
    public enum Kind: String, Sendable, CaseIterable {
        case unsupportedHost = "unsupported_host"
        case desktopSessionMissing = "desktop_session_missing"
        case accessibilityNotGranted = "accessibility_not_granted"
        case deviceHubNotRunning = "device_hub_not_running"
        case deviceHubInvalidCopy = "device_hub_invalid_copy"
        case deviceHubMultipleCopies = "device_hub_multiple_copies"
        case deviceHubBusy = "device_hub_busy"
        case deviceHubDeviceNotShown = "device_hub_device_not_shown"
        case deviceHubNameAmbiguous = "device_hub_name_ambiguous"
        case deviceHubControlsMissing = "device_hub_controls_missing"
        case deviceHubSelectionChanged = "device_hub_selection_changed"
        case deviceHubTimeout = "device_hub_timeout"
        case deviceHubAccessibilityError = "device_hub_accessibility_error"
        /// The device's control answered that it will not make the change.
        case changeRefused = "change_refused"
        /// The device is in another posture: the hinge settled there, or the time ran out before a change.
        case postureNotReached = "posture_not_reached"
        /// No read could tell which posture the device is in.
        case postureUnknown = "posture_unknown"
    }

    public let kind: Kind
    /// What happened, for people.
    public let message: String
    /// Whether a change was attempted, so the device may have moved.
    public let acted: Bool
    /// The last posture read.
    public let observation: PostureObservation
    /// What to do about it, one step per element.
    public let recovery: [String]
    /// Evidence specific to the backend.
    public let diagnostics: PostureDiagnostics

    /// Creates a failure.
    public init(
        kind: Kind,
        message: String,
        acted: Bool,
        observation: PostureObservation,
        recovery: [String],
        diagnostics: PostureDiagnostics = .init()
    ) {
        self.kind = kind
        self.message = message
        self.acted = acted
        self.observation = observation
        self.recovery = recovery
        self.diagnostics = diagnostics
    }

    /// The budget ran out before anything was sent to the device. `observation` is the last posture read.
    public static func expiredBeforeChange(observation: PostureObservation) -> Self {
        Self(
            kind: observation.known == nil ? .postureUnknown : .postureNotReached,
            message: "The time budget ran out before a change could be made. Nothing was changed on the device.",
            acted: false,
            observation: observation,
            recovery: ["Run this step again with a longer timeout_ms."]
        )
    }
}
