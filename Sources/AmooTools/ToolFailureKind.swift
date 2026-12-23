import AmooCore

/// Every `failure_kind` amoo writes in a tool or step result, apart from those of a posture change,
/// which are ``PostureChangeFailure/Kind``. ``allNames`` has both.
///
/// Results are written with ``Value/failureKind(_:)`` or ``Value/postureChangeFailureKind(_:)``, never from
/// a string literal, so `amoo capabilities` cannot miss one. A flow extension's own kinds are not amoo's and not
/// listed.
public enum ToolFailureKind: String, Sendable, CaseIterable {
    /// The condition was read and did not hold.
    case assertionMismatch = "assertion_mismatch"
    /// The device could not be read, so the condition was not judged.
    case observationFailed = "observation_failed"
    /// No element matched the selector.
    case selectorMiss = "selector_miss"
    /// The provider does not report the asserted property.
    case unsupportedProperty = "unsupported_property"
    /// `assert_checked` on an element whose checked flag reports selection.
    case checkedReportsSelection = "checked_reports_selection"
    /// Something covers the point a swipe would start from.
    case startCovered = "start_covered"
    /// A system dialog was in front once a gesture had been sent.
    case systemDialogAfterGesture = "system_dialog_after_gesture"
    /// The device is in another posture than the asserted one.
    case postureMismatch = "posture_mismatch"
    /// The device has no hinge amoo can control.
    case postureNotControllable = "posture_not_controllable"
    /// No read could tell the device's posture.
    case postureUnknown = "posture_unknown"
    /// The device does not support reading or changing its posture.
    case postureUnsupported = "posture_unsupported"
    /// A flow's tap was sent and its `expect_*` condition did not hold.
    case expectationNotMet = "expectation_not_met"
    /// A flow's tap was sent and its `expect_*` condition could not be checked.
    case expectationUnverified = "expectation_unverified"
    /// SIGINT or SIGTERM ended a flow run while the step was in flight, so whether it acted is unknown.
    case interrupted

    /// Every value amoo can write as `failure_kind`, sorted.
    public static let allNames = Set(allCases.map(\.rawValue) + PostureChangeFailure.Kind.allCases.map(\.rawValue))
        .sorted()
}

public extension Value {
    /// `kind` as a result's `failure_kind`.
    static func failureKind(_ kind: ToolFailureKind) -> Self {
        .string(kind.rawValue)
    }

    /// The `kind` of a failed posture change as a result's `failure_kind`.
    static func postureChangeFailureKind(_ kind: PostureChangeFailure.Kind) -> Self {
        .string(kind.rawValue)
    }
}
