/// Hinge postures of a foldable device.
public enum DevicePosture: String, Sendable, CaseIterable {
    case closed
    case halfOpened = "half_opened"
    case opened
}

/// What a posture read established about a foldable device.
///
/// A read never guesses: when the source cannot settle on one posture, every posture it could not
/// rule out stays a candidate and ``indeterminacy`` says why.
public struct PostureObservation: Sendable, Equatable {
    /// Every posture the device may be in, never empty. One element: known. Several: the read
    /// cannot tell them apart.
    public let candidates: Set<DevicePosture>
    /// Why more than one candidate remains; nil when the posture is known.
    public let indeterminacy: PostureIndeterminacy?
    /// Where the read came from, such as `devicectl_displays` or `android_device_state`.
    public let source: String
    /// What was read: display activity or the committed device state's name. Never app content.
    public let evidence: [String: String]
    /// Whether the host can change this device's posture now: an Android emulator, or an iOS
    /// simulator where Device Hub can be used.
    public let settable: Bool
    /// Whether a supporting display read disagreed with the deciding source, such as an iOS
    /// simulator whose hinge reports closed while `devicectl` still names the inner display active.
    /// `nil` when no supporting read was compared.
    public let activeDisplayStale: Bool?

    /// Creates an observation. An empty `candidates` set means nothing was learned, so it becomes
    /// every posture.
    public init(
        candidates: Set<DevicePosture>,
        indeterminacy: PostureIndeterminacy?,
        source: String,
        evidence: [String: String] = [:],
        settable: Bool = false,
        activeDisplayStale: Bool? = nil
    ) {
        self.candidates = candidates.isEmpty ? Set(DevicePosture.allCases) : candidates
        self.indeterminacy = self.candidates.count == 1 ? nil : indeterminacy ?? .readFailed
        self.source = source
        self.evidence = evidence
        self.settable = settable
        self.activeDisplayStale = activeDisplayStale
    }

    /// An observation that settled on one posture.
    public static func determined(
        _ posture: DevicePosture,
        source: String,
        evidence: [String: String] = [:],
        settable: Bool = false
    ) -> Self {
        Self(candidates: [posture], indeterminacy: nil, source: source, evidence: evidence, settable: settable)
    }

    /// An observation that could not rule out any posture.
    public static func undetermined(
        _ reason: PostureIndeterminacy,
        source: String,
        evidence: [String: String] = [:],
        settable: Bool = false
    ) -> Self {
        Self(
            candidates: Set(DevicePosture.allCases),
            indeterminacy: reason,
            source: source,
            evidence: evidence,
            settable: settable
        )
    }

    /// The posture, when the read settled on exactly one.
    public var known: DevicePosture? {
        candidates.count == 1 ? candidates.first : nil
    }

    /// ``candidates`` in the vocabulary's order, for stable output.
    public var orderedCandidates: [DevicePosture] {
        DevicePosture.allCases.filter(candidates.contains)
    }
}

/// Why a posture read left more than one candidate.
public enum PostureIndeterminacy: String, Sendable, CaseIterable {
    /// The source cannot separate the candidates; reading again changes nothing.
    case indistinguishable
    /// The device was mid-fold when read: both displays or neither active, or two hinge reports
    /// inside the settle window that disagree. Worth one more read.
    case transitional
    /// The host tool failed, timed out, or answered in a shape this build does not know.
    case readFailed = "read_failed"
    /// Android committed a device state outside the three postures.
    case unrecognizedState = "unrecognized_state"
    /// No device identifier was given and the host could not pick exactly one device.
    case deviceNotResolved = "device_not_resolved"

    /// Whether a second read a moment later may settle the posture.
    public var isTransient: Bool {
        self == .transitional || self == .readFailed
    }
}

/// Display presets supported by Android's resizable emulator.
public enum DisplayPreset: String, Sendable, CaseIterable {
    case phone
    case unfolded
    case tablet
}

/// Display dimensions and density observed after changing an emulator preset.
public struct DeviceDisplayConfiguration: Sendable, Equatable {
    public let widthPixels: Int
    public let heightPixels: Int
    public let densityDPI: Int

    public init(widthPixels: Int, heightPixels: Int, densityDPI: Int) {
        self.widthPixels = widthPixels
        self.heightPixels = heightPixels
        self.densityDPI = densityDPI
    }
}
