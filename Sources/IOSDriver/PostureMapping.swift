import AmooCore
import Foundation
import MobileDeviceHub
import MobileDevices

extension DevicePosture {
    init(_ posture: FoldPosture) {
        switch posture {
        case .closed: self = .closed
        case .halfOpened: self = .halfOpened
        case .opened: self = .opened
        }
    }

    var foldPosture: FoldPosture {
        switch self {
        case .closed: .closed
        case .halfOpened: .halfOpened
        case .opened: .opened
        }
    }
}

extension PostureObservation {
    init(_ read: FoldPostureObservation, settable: Bool) {
        let reason: PostureIndeterminacy? = switch read.indeterminacy {
        case nil: nil
        case .indistinguishable: .indistinguishable
        case .transitional: .transitional
        case .readFailed: .readFailed
        case .unrecognizedState: .unrecognizedState
        }
        self.init(
            candidates: Set(read.candidates.map(DevicePosture.init)),
            indeterminacy: reason,
            source: read.source,
            evidence: read.evidence,
            settable: settable,
            activeDisplayStale: read.activeDisplayStale
        )
    }
}

extension DeviceHubActivity {
    init(session: DeviceHubSessionReport, recovery: StaleDisplayRecovery?) {
        self.init()
        self.recovery = recovery?.rawValue
        window = session.window?.rawValue
        launched = session.launched
        windowReopened = session.windowReopened
        selectionChanged = session.selectionChanged
        selectionRestored = session.selectionRestored
        selectionRestoreFailed = session.selectionRestoreFailed
        pressAttempts = session.pressAttempts
        accessibilityRetries = session.accessibilityRetries
        lockWaitMilliseconds = Int((session.lockWaitSeconds * 1000).rounded())
        appVersion = session.appVersion
    }
}

extension PostureChange {
    static let deviceHubMethod = "device_hub"

    init(_ change: SimulatorPostureChange, settable: Bool) {
        let pressed = (change.session?.pressAttempts ?? 0) > 0
        self.init(
            posture: DevicePosture(change.posture),
            changed: change.changed,
            observation: PostureObservation(change.observation, settable: settable),
            method: pressed ? Self.deviceHubMethod : nil,
            diagnostics: .init(deviceHub: change.session.map {
                DeviceHubActivity(session: $0, recovery: change.recovery)
            })
        )
    }
}

extension PostureChangeFailure.Kind {
    init(_ kind: SimulatorPostureFailureKind) {
        switch kind {
        case .postureNotReached: self = .postureNotReached
        case .postureUnknown: self = .postureUnknown
        case let .deviceHub(kind): self.init(kind)
        }
    }

    // A one-to-one table of names, not branching logic.
    // swiftlint:disable:next cyclomatic_complexity
    init(_ kind: DeviceHubFailureKind) {
        self = switch kind {
        case .unsupportedHost: .unsupportedHost
        case .desktopSessionMissing: .desktopSessionMissing
        case .accessibilityNotGranted: .accessibilityNotGranted
        case .notRunning: .deviceHubNotRunning
        case .invalidCopy: .deviceHubInvalidCopy
        case .multipleCopies: .deviceHubMultipleCopies
        case .busy: .deviceHubBusy
        case .deviceNotShown: .deviceHubDeviceNotShown
        case .nameAmbiguous: .deviceHubNameAmbiguous
        case .controlsMissing: .deviceHubControlsMissing
        case .selectionChanged: .deviceHubSelectionChanged
        case .timeout: .deviceHubTimeout
        case .accessibilityError: .deviceHubAccessibilityError
        }
    }
}

extension PostureChangeFailure {
    init(_ failure: SimulatorPostureChangeFailure, udid: String, settable: Bool) {
        var message = failure.errorDescription ?? "The posture could not be changed."
        if !message.hasSuffix(".") {
            message += "."
        }
        if !failure.acted {
            message += " Nothing was changed on the device."
        } else if let error = failure.deviceHubError?.errorDescription {
            message += " \(error)"
        }
        self.init(
            kind: Kind(failure.kind),
            message: message,
            acted: failure.acted,
            observation: PostureObservation(failure.observation ?? failure.before, settable: settable),
            recovery: [Self.recovery(for: failure, udid: udid)],
            diagnostics: .init(
                deviceHub: failure.session.map { DeviceHubActivity(session: $0, recovery: nil) },
                candidates: failure.deviceHubCandidates.map {
                    DeviceHubCandidate(
                        path: $0.path,
                        version: $0.version,
                        processID: $0.processIdentifier
                    )
                }
            )
        )
    }

    private static func recovery(for failure: SimulatorPostureChangeFailure, udid: String) -> String {
        switch failure.kind {
        case .deviceHub:
            failure.deviceHubError.map { DeviceHubSupport.recovery(for: $0, udid: udid) } ?? "Run this step again."
        case .postureNotReached:
            "Read the posture with get_posture and run this step again; if it repeats, fold the device by hand in"
                + " Device Hub."
        case .postureUnknown:
            "Read the posture with get_posture; a fold in progress settles within a second. Do not assume the"
                + " device moved."
        }
    }
}
