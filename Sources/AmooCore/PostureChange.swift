/// What a posture change did and how it was verified.
public struct PostureChange: Sendable, Equatable {
    /// The posture the device is in now.
    public let posture: DevicePosture
    /// Whether the device was in another posture before; `nil` when that was not established.
    public let changed: Bool?
    /// The read that verified ``posture``; `nil` when the driver verified it without a posture read.
    public let observation: PostureObservation?
    /// What moved the hinge, such as `device_hub` when one of its buttons was pressed; `nil` when nothing
    /// was, or it is not reported.
    public let method: String?
    /// What was done in Device Hub, when a session ran, also one that ended before a press.
    public let deviceHub: DeviceHubActivity?

    /// Creates a result.
    public init(
        posture: DevicePosture,
        changed: Bool? = nil,
        observation: PostureObservation? = nil,
        method: String? = nil,
        deviceHub: DeviceHubActivity? = nil
    ) {
        self.posture = posture
        self.changed = changed
        self.observation = observation
        self.method = method
        self.deviceHub = deviceHub
    }
}

/// What a posture change did in Xcode's Device Hub. A field is `nil` when the session ended before
/// it could be reported.
public struct DeviceHubActivity: Sendable, Equatable {
    /// `main` or `compact`: the window whose fold buttons were pressed.
    public var window: String?
    /// Whether amoo started Device Hub.
    public var launched: Bool?
    /// Whether amoo opened a main window because Device Hub was running without one.
    public var windowReopened: Bool?
    /// Whether Device Hub's selected device was changed.
    public var selectionChanged: Bool?
    /// Whether the earlier selection was put back; `nil` when it was not changed, and `false` also when
    /// nothing was selected before or someone picked another device meanwhile.
    public var selectionRestored: Bool?
    /// Whether putting the earlier selection back was needed and failed, so Device Hub may still show
    /// this device.
    public var selectionRestoreFailed: Bool?
    public var pressAttempts: Int?
    public var accessibilityRetries: Int?
    /// How long another process's Device Hub session was waited for.
    public var lockWaitMilliseconds: Int?
    /// What was done about a closed device that still reported its inner display active: `none`,
    /// `reclosed`, or `failed`.
    public var recovery: String?
    public var appVersion: String?

    /// Creates an activity with nothing reported.
    public init() {}
}

/// One copy of Device Hub a person can choose.
public struct DeviceHubCandidate: Sendable, Equatable {
    public let path: String
    public let version: String?
    /// The running process, or `nil` for a copy that is not running.
    public let processID: Int32?

    /// Creates a candidate.
    public init(path: String, version: String? = nil, processID: Int32? = nil) {
        self.path = path
        self.version = version
        self.processID = processID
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
        /// The hinge settled on another posture.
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
    /// What was done in Device Hub, when a session ran, also one that failed.
    public let deviceHub: DeviceHubActivity?
    /// The Device Hub copies to choose between, when the failure is about which one to use.
    public let candidates: [DeviceHubCandidate]

    /// Creates a failure.
    public init(
        kind: Kind,
        message: String,
        acted: Bool,
        observation: PostureObservation,
        recovery: [String],
        deviceHub: DeviceHubActivity? = nil,
        candidates: [DeviceHubCandidate] = []
    ) {
        self.kind = kind
        self.message = message
        self.acted = acted
        self.observation = observation
        self.recovery = recovery
        self.deviceHub = deviceHub
        self.candidates = candidates
    }
}
