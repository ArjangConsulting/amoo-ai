import AmooCore
import AmooLogging

private let logger = AmooLogger.forType(GesturePrecheck.self)

/// Logging category for answering a system dialog before a gesture that names no element.
private enum GesturePrecheck {}

/// A gesture that names no element, such as a pull to refresh or a coordinate tap, lands wherever
/// it is sent. While "Save Password?" covers the app it lands on the sheet, reports success, and
/// nothing after it answers the sheet, so the next check fails with the sheet still in front. With
/// `dismiss_system_dialogs` on, the same look `tap_element` makes before its tap runs before these.
///
/// A sheet just answered still takes the touches while it animates away, and the companion skips
/// XCTest's wait for the app to go idle before a gesture, so the gesture waits for the sheet's host
/// to leave the foreground and the screen to stop moving first. A sheet can also arrive after the
/// look, so the look runs again after the gesture: one found then is answered, and the step fails,
/// since the gesture may have landed on it and is never sent twice.
extension DriverToolExecutor {
    /// Gestures sent to a point or a direction rather than to a matched element.
    static let blindGestureTools: Set<String> = [
        "tap", "double_tap", "long_press", "swipe", "swipe_in_direction", "scroll", "drag", "pinch"
    ]

    /// Blind gestures that press a point rather than move across the screen.
    static let tapTools: Set<String> = ["tap", "double_tap", "long_press"]

    /// What the look before a blind gesture decided: the refusal when a dialog stayed in front, else
    /// nil (send the gesture), and its `system_dialog_precheck` report when it looked.
    struct GesturePrecheckOutcome {
        var refusal: ToolResult?
        var report: [String: Value]?
    }

    /// `result` carrying the look's report, as every tap the check runs for does.
    static func reportingPrecheck(_ result: ToolResult, _ outcome: GesturePrecheckOutcome) -> ToolResult {
        guard let report = outcome.report else { return result }
        var reported = result
        var fields = reported.structuredContent?.objectValue ?? [:]
        fields["system_dialog_precheck"] = .object(report)
        reported.structuredContent = .object(fields)
        return reported
    }

    /// With `dismiss_system_dialogs` on, answers a system dialog in front before a blind gesture. A
    /// gesture that starts inside the dialog is aimed at it and left alone.
    func answeringSystemDialogBeforeGesture(tool: String, arguments: [String: String]) async -> GesturePrecheckOutcome {
        guard Self.blindGestureTools.contains(tool),
              boolArgument(arguments["dismiss_system_dialogs"]) ?? dismissSystemDialogsByDefault,
              SystemDialogActivity.current?.actedBeforeGesture != true,
              let driver = try? await resolveDriver(arguments: arguments)
        else { return GesturePrecheckOutcome() }
        let started = ContinuousClock.now
        let look = await lookForSystemDialogNow(arguments: arguments, driver: driver)
        var report = look.report
        func outcome(_ result: String, refusal: ToolResult? = nil) -> GesturePrecheckOutcome {
            report["result"] = .string(result)
            report["ms"] = .int(Self.milliseconds(started.duration(to: .now)))
            return GesturePrecheckOutcome(refusal: refusal, report: report)
        }
        guard let dialog = look.dialog else { return outcome(look.report["result"]?.stringValue ?? "none_found") }
        guard dialog.isSystemPrompt, let button = dialog.harmlessButton,
              !Self.startsInside(dialog, tool: tool, arguments: arguments)
        else { return outcome("left_alone") }
        let activity = SystemDialogActivity.current
        let (pressesBefore, failuresBefore) = (activity?.pressed.count ?? 0, activity?.failed.count ?? 0)
        if let answered = await dismissSystemDialog(arguments: arguments, found: dialog) {
            activity?.recordAnsweredBeforeGesture(answered)
            logger.info("Answered a system dialog before a gesture", context: "tool=\(tool) button=\(button.label)")
            let settled = await settlingAfterAnswer(driver: driver, arguments: arguments)
            report["settle_ms"] = .int(Self.milliseconds(settled))
            return outcome("answered")
        }
        let pressed = (activity?.pressed.count ?? 0) > pressesBefore
        guard pressed || (activity?.failed.count ?? 0) > failuresBefore else { return outcome("left_alone") }
        activity?.recordActedBeforeGesture()
        logger.info("A system dialog stayed in front before a gesture", context: "tool=\(tool) pressed=\(pressed)")
        let why = pressed ? "stayed in front after amoo pressed \(button.label)"
            : "is in front, and amoo could not press \(button.label)"
        return outcome("refused", refusal: ToolExecutionError(
            code: "system_dialog_in_front",
            message: "\(tool) refused: the system dialog \(dialog.shortDescription) \(why), so the gesture was"
                + " not sent; it would land on the dialog. Answer it with tap_element on \(button.label).",
            extra: ["dispatch_status": .string("not_dispatched"), "blocking_dialog": dialog.value]
        ).result)
    }

    /// Looks for a system dialog in front now: on iOS in a fresh hierarchy read and the sheet's host,
    /// on Android in the app in front.
    func lookForSystemDialogNow(arguments: [String: String], driver: any PlatformDriver) async -> DialogLook {
        let platform = await knownPlatform(driver: driver, arguments: arguments)
        let hierarchy: ViewNode? = platform == .android ? nil : await Self.withinBudget(milliseconds: 3000) {
            try? await driver.getViewHierarchy(appID: nil)
        }
        let foreground = platform == .android ? try? await driver.currentApp().bundleID : nil
        return await lookForSystemDialogBeforeTap(
            hierarchy: hierarchy, foreground: foreground, arguments: arguments, driver: driver
        )
    }

    /// How long the wait for an answered sheet's host to leave the foreground lasts at most.
    static let sheetDepartureMilliseconds = 2000

    /// Waits, after a dialog was answered, until no sheet host is in the foreground and the screen has
    /// stopped moving, so the gesture is not sent into a sheet still animating away. Returns how long.
    func settlingAfterAnswer(driver: any PlatformDriver, arguments: [String: String]) async -> Swift.Duration {
        let started = ContinuousClock.now
        if await knownPlatform(driver: driver, arguments: arguments) != .android {
            let deadline = started + .milliseconds(Self.sheetDepartureMilliseconds)
            for host in BlockingSystemDialog.iosSheetHosts {
                while ContinuousClock.now < deadline, await (try? driver.appState(appID: host)) == .running {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        _ = await settledScreenLayout(driver: driver, appID: nil)
        let waited = started.duration(to: .now)
        logger.info("Settled after answering a system dialog", context: "ms=\(Self.milliseconds(waited))")
        return waited
    }

    /// `result` after a blind gesture that the look before it cleared: a system dialog in front now
    /// arrived during or just after the gesture. It is answered, so the next step is not blocked. A
    /// swipe, scroll, drag or pinch may have landed on it, so that step fails rather than passing a
    /// gesture that did nothing. A tap passes: it is what raises "Save Password?" when it presses a
    /// sign-in button, so a sheet after it says the tap landed.
    func checkingForSystemDialogAfterGesture(
        _ result: ToolResult,
        tool: String,
        arguments: [String: String],
        precheck: GesturePrecheckOutcome
    ) async -> ToolResult {
        guard precheck.report != nil, !result.isError, let driver = try? await resolveDriver(arguments: arguments)
        else { return result }
        let started = ContinuousClock.now
        let look = await lookForSystemDialogNow(arguments: arguments, driver: driver)
        var after = look.report
        defer { logger.debug("Looked for a system dialog after a gesture", context: "tool=\(tool)") }
        guard let dialog = look.dialog, dialog.isSystemPrompt, dialog.harmlessButton != nil else {
            after["ms"] = .int(Self.milliseconds(started.duration(to: .now)))
            return Self.reportingAfterGesture(result, after)
        }
        let answered = await dismissSystemDialog(arguments: arguments, found: dialog)
        after["result"] = .string(answered != nil ? "answered" : "found")
        after["ms"] = .int(Self.milliseconds(started.duration(to: .now)))
        logger.info("A system dialog arrived during a gesture", context: "tool=\(tool) answered=\(answered != nil)")
        var fields = result.structuredContent?.objectValue ?? [:]
        if Self.tapTools.contains(tool) {
            if let answered, fields["dismissed_dialog"] == nil {
                fields["dismissed_dialog"] = answered.value
                fields["dismissed_dialog_when"] = .string("after_gesture")
            }
            var noted = result
            noted.structuredContent = .object(fields)
            return Self.reportingAfterGesture(noted, after)
        }
        fields["code"] = .string("system_dialog_after_gesture")
        fields["failure_kind"] = .string("system_dialog_after_gesture")
        fields["dispatch_status"] = .string("dispatched")
        fields["blocking_dialog"] = dialog.value
        if let answered {
            fields["dismissed_dialog"] = answered.value
            fields["dismissed_dialog_when"] = .string("after_gesture")
        }
        let failed = ToolResult(
            content: "\(tool) may not have taken effect: the system dialog \(dialog.shortDescription) was in front"
                + " right after it, so the gesture may have landed on the dialog. It was not sent again"
                + (answered != nil ? "; the dialog was answered, so running the step again reaches the app." : "."),
            isError: true,
            structuredContent: .object(fields)
        )
        return Self.reportingAfterGesture(failed, after)
    }

    /// `result` with the look after the gesture under `system_dialog_precheck.after_gesture`.
    static func reportingAfterGesture(_ result: ToolResult, _ after: [String: Value]) -> ToolResult {
        var reported = result
        var fields = reported.structuredContent?.objectValue ?? [:]
        var precheck = fields["system_dialog_precheck"]?.objectValue ?? [:]
        precheck["after_gesture"] = .object(after)
        fields["system_dialog_precheck"] = .object(precheck)
        reported.structuredContent = .object(fields)
        return reported
    }

    /// Whether `tool` starts at a point inside `dialog`'s frame, as a tap on one of its buttons does.
    static func startsInside(_ dialog: BlockingSystemDialog, tool: String, arguments: [String: String]) -> Bool {
        let keys = tapTools.contains(tool) ? ("x", "y") : ("from_x", "from_y")
        guard let frame = dialog.frame, let x = arguments[keys.0].flatMap(Double.init),
              let y = arguments[keys.1].flatMap(Double.init)
        else { return false }
        return (frame.x ... frame.x + frame.width).contains(x) && (frame.y ... frame.y + frame.height).contains(y)
    }
}
