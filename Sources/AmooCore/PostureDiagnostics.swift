/// Backend diagnostics kept separate from the verified posture and failure verdict.
public struct PostureDiagnostics: Sendable, Equatable {
    /// Device Hub session activity, if the driver opened a session.
    public let deviceHub: DeviceHubActivity?
    /// Available applications when the driver needs a choice.
    public let candidates: [DeviceHubCandidate]

    /// Creates diagnostics for an operation, empty on drivers with no extra evidence.
    public init(deviceHub: DeviceHubActivity? = nil, candidates: [DeviceHubCandidate] = []) {
        self.deviceHub = deviceHub
        self.candidates = candidates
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
