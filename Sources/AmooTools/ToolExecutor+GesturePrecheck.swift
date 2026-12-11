import AmooCore
import AmooLogging

private let logger = AmooLogger.forType(GesturePrecheck.self)

/// Logging category for answering a system dialog before a gesture that names no element.
private enum GesturePrecheck {}

/// A gesture that names no element, such as a pull to refresh or a coordinate tap, lands wherever
/// it is sent. While "Save Password?" covers the app it lands on the sheet, reports success, and
/// nothing after it answers the sheet, so the next check fails with the sheet still in front. With
/// `dismiss_system_dialogs` on, the same look `tap_element` makes before its tap runs before these.
extension DriverToolExecutor {
    /// Gestures sent to a point or a direction rather than to a matched element.
    static let blindGestureTools: Set<String> = [
        "tap", "double_tap", "long_press", "swipe", "swipe_in_direction", "scroll", "drag", "pinch"
    ]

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
        let platform = await knownPlatform(driver: driver, arguments: arguments)
        let hierarchy: ViewNode? = platform == .android ? nil : await Self.withinBudget(milliseconds: 3000) {
            try? await driver.getViewHierarchy(appID: nil)
        }
        let foreground = platform == .android ? try? await driver.currentApp().bundleID : nil
        let look = await lookForSystemDialogBeforeTap(
            hierarchy: hierarchy, foreground: foreground, arguments: arguments, driver: driver
        )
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
                + " not sent; it would land on the dialog. Answer it with tap_element after a wait_for idle=true.",
            extra: ["dispatch_status": .string("not_dispatched"), "blocking_dialog": dialog.value]
        ).result)
    }

    /// Whether `tool` starts at a point inside `dialog`'s frame, as a tap on one of its buttons does.
    static func startsInside(_ dialog: BlockingSystemDialog, tool: String, arguments: [String: String]) -> Bool {
        let keys = ["tap", "double_tap", "long_press"].contains(tool) ? ("x", "y") : ("from_x", "from_y")
        guard let frame = dialog.frame, let x = arguments[keys.0].flatMap(Double.init),
              let y = arguments[keys.1].flatMap(Double.init)
        else { return false }
        return (frame.x ... frame.x + frame.width).contains(x) && (frame.y ... frame.y + frame.height).contains(y)
    }
}
