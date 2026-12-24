import AmooCore
import Foundation
import StudioProtocol
import TestSession

extension SessionPlanCompiler {
    // swiftlint:disable function_body_length - one ordered pass; each step depends on the one before.
    /// Throws when the recorded session names a platform that is neither iOS nor Android. A session
    /// is written by our own recorder, so that means a corrupt or hand-edited report — guessing a
    /// platform there would generate a test for the wrong OS.
    /// Runs `process` over the actions the retry pass kept, giving each one its retry context.
    ///
    /// `next` deliberately skips suppressed actions: the pre-transition inspection heuristic asks
    /// "what happens after this?", and a suppressed duplicate tap is not a distinct next step.
    static func processActions(
        _ actions: [SessionAction],
        retries: RetryAnalysis,
        interval: TimeInterval,
        appID: String,
        platform: Platform,
        session: SessionLaunch = SessionLaunch(),
        optionalActions: Set<Int> = []
    ) -> [ProcessedAction] {
        let gapsByIndex = Dictionary(
            uniqueKeysWithValues: retries.observations.map { ($0.actionIndex, $0.gaps) }
        )
        func nextAction(after offset: Int) -> SessionAction? {
            var cursor = offset + 1
            while cursor < actions.count {
                if !retries.suppressed.contains(cursor) {
                    return actions[cursor]
                }
                cursor += 1
            }
            return nil
        }

        var pairedLaunch: Int?
        var processed: [ProcessedAction] = []
        var recentElements: [RecordedElement] = []
        processed.reserveCapacity(actions.count)
        for (offset, action) in actions.enumerated() where !retries.suppressed.contains(offset) {
            if pairedLaunch == offset {
                continue
            }
            if action.observedElements.isEmpty == false {
                recentElements = action.observedElements
            } else if action.toolName == "find_elements" {
                recentElements = legacyRecordedElements(from: action.result)
            }
            // A raw `swipe` is a touch swipe on a phone but a mouse drag on a Mac, and a drag is not
            // a scroll. Turning it into `swipe_in_direction` would replay as a wheel scroll, so on a
            // Mac it stays a coordinate gesture and is reported as excluded.
            let swipeResolved = platform == .macos
                ? action
                : semanticCoordinateSwipe(action, recentElements: recentElements)
            var effectiveAction = attachObservedLabel(
                attachGestureTargetLabel(attachRecordedTargetType(swipeResolved), recentElements: recentElements),
                recentElements: recentElements
            )
            if let launchOffset = launchFollowingTerminate(at: offset, in: actions), launchOffset > offset + 1,
               safeRelaunch(action, actions[launchOffset], appID: appID, session: session) != nil {
                processed.append(
                    splitTerminate(index: offset, launchIndex: launchOffset, action: action, platform: platform)
                )
                recentElements = []
                continue
            }
            if let excluded = activationOfAnotherApp(at: offset, in: actions, appID: appID) {
                processed.append(excluded)
                recentElements = []
                continue
            }
            effectiveAction = withoutActivationArguments(effectiveAction)
            if let relaunch = relaunchAction(
                at: offset,
                in: actions,
                appID: appID,
                platform: platform,
                session: session
            ) {
                pairedLaunch = action.toolName == "device_terminate_app" ? offset + 1 : pairedLaunch
                effectiveAction = relaunch
                recentElements = []
            } else if platform == .android,
                      let excluded = androidLaunchAlone(index: offset, action: action, appID: appID, session: session) {
                processed.append(excluded)
                recentElements = []
                continue
            }
            processed.append(process(
                index: offset,
                action: effectiveAction,
                next: nextAction(after: offset),
                retry: RetryContext(
                    count: retries.counts[offset] ?? 1,
                    interval: interval,
                    gaps: gapsByIndex[offset] ?? []
                )
            ))
            if let postcondition = tapPostcondition(effectiveAction) {
                let next = nextAction(after: offset)
                processed.append(process(index: offset, action: postcondition, next: next, retry: .single(interval)))
            }
            if invalidatesRecordedGeometry(action.toolName) {
                recentElements = []
            }
        }
        return optionalActions.isEmpty
            ? processed
            : processed
            .map { markingOptional($0, optionalActions: optionalActions, actions: actions, platform: platform) }
    }

    // swiftlint:enable function_body_length

    /// The `relaunch_application` that the action at `offset` (with the next one, for a
    /// terminate/launch pair) amounts to, or `nil` when it is not a relaunch of the session's app.
    /// A launch alone counts only where launching replaces a running process (simctl's
    /// `--terminate-running-process`, devicectl's `--terminate-existing`) and the test can do the same.
    /// Android's launch force-stops the app too, but an instrumentation test runs inside that process,
    /// so there a launch alone is left out for review (``androidLaunchAlone(index:action:appID:session:)``).
    static func relaunchAction(
        at offset: Int,
        in actions: [SessionAction],
        appID: String,
        platform: Platform,
        session: SessionLaunch
    ) -> SessionAction? {
        let action = actions[offset]
        let arguments: [String: String]? = if offset + 1 < actions.count, action.toolName == "device_terminate_app" {
            safeRelaunch(action, actions[offset + 1], appID: appID, session: session)
        } else if let terminate = terminatePrecedingLaunch(at: offset, in: actions) {
            safeRelaunch(actions[terminate], action, appID: appID, session: session)
        } else if platform != .android {
            relaunchingLaunch(action, appID: appID, session: session)
        } else {
            nil
        }
        guard let arguments else { return nil }
        return SessionAction(
            timestamp: action.timestamp,
            toolName: StudioTool.relaunchApplication.rawValue,
            arguments: arguments,
            result: action.result,
            isError: false
        )
    }

    /// The launch a terminate at `offset` pairs with: the next action that is not an extension step.
    /// An extension step (a mock-server mark, say) never touches the app, so a terminate, extension
    /// steps, then a launch is still one relaunch.
    static func launchFollowingTerminate(at offset: Int, in actions: [SessionAction]) -> Int? {
        guard actions[offset].toolName == "device_terminate_app" else { return nil }
        var cursor = offset + 1
        while cursor < actions.count, StudioExtensionCode.isExtensionTool(actions[cursor].toolName) {
            cursor += 1
        }
        return cursor < actions.count ? cursor : nil
    }

    /// The terminate a launch at `offset` pairs with across one or more extension steps, or `nil`
    /// when the previous action that is not an extension step is not a terminate. An adjacent pair is
    /// compiled at the terminate instead.
    static func terminatePrecedingLaunch(at offset: Int, in actions: [SessionAction]) -> Int? {
        guard actions[offset].toolName == "device_launch_app" else { return nil }
        var cursor = offset - 1
        while cursor >= 0, StudioExtensionCode.isExtensionTool(actions[cursor].toolName) {
            cursor -= 1
        }
        guard cursor >= 0, cursor < offset - 1, actions[cursor].toolName == "device_terminate_app" else {
            return nil
        }
        return cursor
    }

    /// A terminate whose relaunch is compiled at its launch, after the extension steps between them.
    ///
    /// On iOS and macOS it stays where it ran, as `terminate_application`, so those steps run while
    /// the app is down, in the flow's order: a mock-server mark then counts only the new process's
    /// requests. An Android instrumentation test runs inside the app's process and cannot stop it, so
    /// there the terminate is folded into the relaunch, and the steps run before it.
    static func splitTerminate(
        index: Int,
        launchIndex: Int,
        action: SessionAction,
        platform: Platform
    ) -> ProcessedAction {
        guard platform == .android else {
            return process(
                index: index,
                action: SessionAction(
                    timestamp: action.timestamp,
                    toolName: StudioTool.terminateApplication.rawValue,
                    arguments: [:],
                    result: action.result,
                    isError: false
                ),
                next: nil,
                retry: .single(0)
            )
        }
        return ProcessedAction(
            operation: nil,
            step: nil,
            warnings: [SessionPlanWarning(
                kind: .notApplicable,
                actionIndex: index,
                toolName: "device_terminate_app",
                reason: "part of the relaunch compiled at action \(launchIndex), after the extension steps"
                    + " between them; an Android instrumentation test cannot stop the app's process"
            )]
        )
    }

    /// An Android launch of the session app with no terminate before it, left out of the plan with the
    /// reason, or `nil` for any other action.
    static func androidLaunchAlone(
        index: Int,
        action: SessionAction,
        appID: String,
        session: SessionLaunch
    ) -> ProcessedAction? {
        guard relaunchingLaunch(action, appID: appID, session: session) != nil else { return nil }
        return ProcessedAction(
            operation: nil,
            step: nil,
            warnings: [SessionPlanWarning(
                kind: .excluded,
                actionIndex: index,
                toolName: action.toolName,
                reason: "device_launch_app restarts the app, which an Android instrumentation test, running inside"
                    + " the app's process, cannot do; put device_terminate_app before it to compile the pair as"
                    + " relaunch_application",
                category: .actionExcluded
            )]
        )
    }

    /// The test context the recording's codegen intent carries, or `nil`.
    static func recordedContext(of report: SessionReport) throws -> StudioTestContext? {
        try report.codegenIntent?.contextJSON
            .map { try JSONDecoder().decode(StudioTestContext.self, from: Data($0.utf8)) }
    }

    /// The plan's advisory warnings: visible copy in the compiled operations, then the recording's checks.
    static func qualityWarnings(
        _ actions: [SessionAction],
        _ operations: [StudioToolOperation],
        context: StudioTestContext?,
        optionalActions: Set<Int>
    ) -> [SessionPlanWarning] {
        SessionPlanQualityReview.warnings(
            for: actions,
            operations: operations,
            labelExpressions: context?.labelExpressions ?? [:],
            optionalActions: optionalActions
        )
    }

    /// The launch configuration the session started with, which a later launch is compared against.
    struct SessionLaunch {
        var arguments: [String] = []
        var environment: [String: String] = [:]
    }

    /// The `relaunch_application` argument naming the environment keys a relaunch left out of the
    /// session's launch, comma-separated. Generation accepts it only when the context declares each
    /// key a state reset (`relaunchResetEnvironmentKeys`).
    static let relaunchDroppedEnvironmentArgument = "without_environment"

    /// The `relaunch_application` arguments for a successful terminate/launch pair of the session
    /// app (see ``relaunchingLaunch(_:appID:session:)``), or `nil` when the pair is not a relaunch of
    /// that app. Other lifecycle calls remain excluded for explicit review.
    static func safeRelaunch(
        _ terminate: SessionAction,
        _ launch: SessionAction,
        appID: String,
        session: SessionLaunch = SessionLaunch()
    ) -> [String: String]? {
        let allowed: Set = ["app_id", "session_id", "device_id", "timeout_ms"]
        guard !appID.isEmpty, terminate.toolName == "device_terminate_app", !terminate.isError,
              terminate.intent == .testStep, terminate.arguments["app_id"] == appID,
              Set(terminate.arguments.keys).isSubset(of: allowed)
        else { return nil }
        return relaunchingLaunch(launch, appID: appID, session: session)
    }

    /// The `relaunch_application` arguments for a successful launch of the session app, or `nil`
    /// when it is not one.
    ///
    /// A launch with the session's arguments and a subset of its environment relaunches with the
    /// session's configuration, naming the keys it left out in `without_environment`. Any other
    /// launch, with different arguments, a key with a different value or one the session never set,
    /// carries its whole configuration (``RelaunchConfiguration``), so the generated test launches
    /// the app as the flow did. Either way it keeps the author's `warm_relaunch_ok`.
    static func relaunchingLaunch(
        _ launch: SessionAction,
        appID: String,
        session: SessionLaunch
    ) -> [String: String]? {
        let allowed: Set = [
            "app_id", "session_id", "device_id", "timeout_ms", "launch_args", "environment",
            RelaunchConfiguration.warmRelaunchOKKey
        ]
        guard !appID.isEmpty, launch.toolName == "device_launch_app", !launch.isError,
              launch.intent == .testStep, launch.arguments["app_id"] == appID,
              Set(launch.arguments.keys).isSubset(of: allowed)
        else { return nil }
        let arguments = launch.arguments["launch_args"].map { $0.split(separator: ",").map(String.init) } ?? []
        let environment = AppLaunchEnvironment.parse(launch.arguments["environment"])
        let acknowledgement = launch.arguments.filter { $0.key == RelaunchConfiguration.warmRelaunchOKKey }
        guard arguments == session.arguments,
              environment.allSatisfy({ session.environment[$0.key] == $0.value })
        else {
            return RelaunchConfiguration(arguments: arguments, environment: environment).operationArguments
                .merging(acknowledgement) { $1 }
        }
        let dropped = session.environment.keys.filter { environment[$0] == nil }.sorted()
        guard !dropped.isEmpty else { return acknowledgement }
        return acknowledgement.merging([relaunchDroppedEnvironmentArgument: dropped.joined(separator: ",")]) { $1 }
    }

    /// The assertion a tap's `expect_id` / `expect_label` / `expect_contains_text` amounts to.
    ///
    /// A tap with an expectation waits on the device for that element, so it is the tap's
    /// postcondition. Compiling only the tap dropped it: a flow written the recommended way, with
    /// `expect_*` instead of a separate assertion, generated a test that tapped and checked nothing.
    ///
    /// The device accepts any matching element as the expectation met (or, for `expect_absent`, none
    /// left), so the assertion carries `first`: a generated lookup that needs exactly one match would
    /// fail where the flow passed, as when iOS reports each button of an alert twice. It only checks
    /// what appeared; which element a gesture acts on is never picked this way.
    static func tapPostcondition(_ action: SessionAction) -> SessionAction? {
        guard action.toolName == "tap_element", !action.isError else { return nil }
        let selectorKeys = ["id", "label", "contains_text"]
        var arguments: [String: String] = [:]
        for key in selectorKeys {
            if let value = action.arguments["expect_\(key)"], !value.isEmpty {
                arguments[key] = value
            }
        }
        guard !arguments.isEmpty else { return nil }
        arguments["first"] = "true"
        if let timeout = action.arguments["expect_timeout_ms"] {
            arguments["timeout_ms"] = timeout
        }
        let absent = ["true", "1", "yes"].contains(action.arguments["expect_absent"]?.lowercased() ?? "")
        return SessionAction(
            timestamp: action.timestamp,
            toolName: absent ? "assert_absent" : "assert_visible",
            arguments: arguments,
            result: "",
            isError: false,
            intent: .assertion
        )
    }
}

extension SessionPlanCompiler.RetryContext {
    /// The context of an action that was performed once.
    static func single(_ interval: TimeInterval) -> Self {
        Self(count: 1, interval: interval, gaps: [])
    }
}
