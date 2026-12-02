import AmooCore
import AmooLogging
import Synchronization
import Tracing

private let logger = AmooLogger.forType(SheetPrecheck.self)

/// Logging category for answering a system dialog before `tap_element`'s gesture.
private enum SheetPrecheck {}

/// What `dismiss_system_dialogs` did during one tool call: the harmless buttons it pressed, so a
/// failure says amoo pressed one only after it did, and whether it already looked and found no dialog,
/// so the failure's diagnosis does not read the screen for one again.
final class SystemDialogActivity: Sendable {
    @TaskLocal static var current: SystemDialogActivity?

    private struct State {
        var sent: [String] = []
        var failed: [String] = []
        var foundNone = false
        var answeredBeforeGesture: BlockingSystemDialog?
        var actedBeforeGesture = false
    }

    private let state = Mutex(State())

    /// Buttons pressed.
    var pressed: [String] {
        state.withLock { $0.sent }
    }

    /// Buttons whose press could not be sent.
    var failed: [String] {
        state.withLock { $0.failed }
    }

    /// Whether a look for a dialog to answer found none.
    var foundNone: Bool {
        state.withLock { $0.foundNone }
    }

    func record(_ label: String, sent: Bool) {
        state.withLock { sent ? $0.sent.append(label) : $0.failed.append(label) }
    }

    func recordFoundNone() {
        state.withLock { $0.foundNone = true }
    }

    /// The dialog `tap_element` answered before its gesture, once one was.
    var answeredBeforeGesture: BlockingSystemDialog? {
        state.withLock { $0.answeredBeforeGesture }
    }

    func recordAnsweredBeforeGesture(_ dialog: BlockingSystemDialog) {
        state.withLock {
            $0.answeredBeforeGesture = dialog
            $0.actedBeforeGesture = true
        }
    }

    /// Whether `tap_element` pressed, or tried to press, a dialog before its gesture; nothing in the call
    /// answers one again after that.
    var actedBeforeGesture: Bool {
        state.withLock { $0.actedBeforeGesture }
    }

    func recordActedBeforeGesture() {
        state.withLock { $0.actedBeforeGesture = true }
    }
}

extension DriverToolExecutor {
    /// Runs one call with its own record of what `dismiss_system_dialogs` did in it.
    func executeOrdered(toolName: String, arguments: [String: String]) async -> ToolResult {
        await SystemDialogActivity.$current.withValue(SystemDialogActivity()) {
            await executeOrderedCall(toolName: toolName, arguments: arguments)
        }
    }

    /// What `tap_element` does after looking for a system dialog in front before its gesture.
    enum DialogBeforeTap {
        /// None to answer: tap.
        case proceed
        /// One was answered: read the target again, since the screen under it moved.
        case reprepare
        /// One stayed in front after its presses, or could not be pressed: a tap would land on it.
        case refuse(ToolResult)
    }

    /// With `dismiss_system_dialogs` on, answers a system dialog that holds the front before
    /// `tap_element` taps, and says whether to read the target again or refuse the tap.
    ///
    /// A tap that lands while "Save Password?" covers part of the app is absorbed by the sheet's
    /// backdrop yet reports `completed`, and a gesture that landed is never sent twice. The hittable
    /// check refuses a tap only when its point is inside a covering frame, so this looks for the sheet
    /// anywhere on screen. It uses only reads the tap already made: on iOS the hierarchy of the
    /// hittable check (no hierarchy, no check), on Android the app in front, which is the `android`
    /// package while one of its dialogs is up. A step that taps the dialog's own button, one that
    /// scopes its selector to another app, and a call without the switch are left alone.
    func answeringSystemDialogBeforeTap(
        matched: ElementInfo,
        hierarchy: ViewNode?,
        foreground: String?,
        request: TapRequest,
        driver: any PlatformDriver
    ) async -> DialogBeforeTap {
        guard boolArgument(request.arguments["dismiss_system_dialogs"]) ?? dismissSystemDialogsByDefault,
              request.appID == nil,
              SystemDialogActivity.current?.actedBeforeGesture != true
        else { return .proceed }
        let started = ContinuousClock.now
        return await withSpan("system_dialog.precheck") { span in
            let platform = await knownPlatform(driver: driver, arguments: request.arguments)
            let dialog: BlockingSystemDialog?
            if platform == .android {
                span.attributes["amoo.system_dialog.source"] = "foreground"
                dialog = await blockingSystemDialog(frontmost: foreground, driver: driver)
            } else {
                // A sheet without a frame cannot tell its own elements from the app's.
                let inTree = hierarchy.flatMap(BlockingSystemDialog.findIOS(in:)).flatMap { $0.frame == nil ? nil : $0 }
                if let inTree {
                    span.attributes["amoo.system_dialog.source"] = "hierarchy"
                    dialog = inTree
                } else {
                    // The hierarchy read does not show a sheet another process draws over the app, so its
                    // host is read too, while it runs.
                    let hosted = await hostedSystemSheet(driver: driver)
                    span.attributes["amoo.system_dialog.source"] = hosted.looked ? "host" : "hierarchy"
                    dialog = hosted.dialog
                    // The app's own tree went unread; a sheet linked into it alone would be missed.
                    if hierarchy == nil, hosted.dialog == nil {
                        request.log.skipPrecheck("no_hierarchy")
                    }
                }
            }
            guard let dialog, dialog.isSystemPrompt, let button = dialog.harmlessButton, !dialog.owns(matched) else {
                span.attributes["amoo.system_dialog.answered"] = false
                return .proceed
            }
            logger.info("A system dialog is in front before a tap", context: "platform=\(platform?.rawValue ?? "?")")
            // Timed only when there was a dialog to answer, so a plain tap reports no such stage.
            defer { request.log.addPrecheck(started.duration(to: .now)) }
            let activity = SystemDialogActivity.current
            let (pressesBefore, failuresBefore) = (activity?.pressed.count ?? 0, activity?.failed.count ?? 0)
            let answered = await dismissSystemDialog(arguments: request.arguments, found: dialog)
            let pressed = (activity?.pressed.count ?? 0) > pressesBefore
            let pressFailed = (activity?.failed.count ?? 0) > failuresBefore
            span.attributes["amoo.system_dialog.answered"] = answered != nil
            if let answered {
                activity?.recordAnsweredBeforeGesture(answered)
                logger.info("Answered a system dialog before a tap", context: "button=\(button.label)")
                return .reprepare
            }
            guard pressed || pressFailed else {
                // Left alone on purpose (the target app's own "isn't responding"): tap as before.
                return .proceed
            }
            activity?.recordActedBeforeGesture()
            logger.info("A system dialog stayed in front before a tap", context: "pressed=\(pressed)")
            let why = pressed
                ? "stayed in front after amoo pressed \(button.label)"
                : "is in front, and amoo could not press \(button.label)"
            return .refuse(ToolExecutionError(
                code: "system_dialog_in_front",
                message: "tap_element refused: the system dialog \(dialog.shortDescription) \(why), so the tap was"
                    + " not sent; it would land on the dialog. Answer it with tap_element after a wait_for idle=true.",
                extra: ["dispatch_status": .string("not_dispatched"), "blocking_dialog": dialog.value]
            ).result)
        }
    }

    /// An iOS system sheet drawn by one of `BlockingSystemDialog.iosSheetHosts`, read from that process
    /// only while it runs (one state query otherwise), and whether a host was read at all.
    func hostedSystemSheet(driver: any PlatformDriver) async -> (dialog: BlockingSystemDialog?, looked: Bool) {
        var looked = false
        for host in BlockingSystemDialog.iosSheetHosts {
            guard let state = try? await driver.appState(appID: host) else { continue }
            looked = true
            guard state == .running else { continue }
            logger.debug("Reading a system sheet's host before a tap", context: "host=\(host)")
            let elements = await (try? driver.findElements(ElementSelector(), appID: host)) ?? []
            if let dialog = BlockingSystemDialog.findIOS(in: elements), dialog.frame != nil {
                return (dialog, true)
            }
        }
        return (nil, looked)
    }

    /// `result` naming the dialog `tap_element` answered before its gesture, on every way out of the
    /// call, so a caller sees it met one even when the tap then failed.
    func notingDialogAnsweredBeforeGesture(_ result: ToolResult) -> ToolResult {
        guard let dialog = SystemDialogActivity.current?.answeredBeforeGesture else { return result }
        var noted = result
        var fields = noted.structuredContent?.objectValue ?? [:]
        if fields["dismissed_dialog"] == nil {
            fields["dismissed_dialog"] = dialog.value
            fields["dismissed_dialog_when"] = .string("before_gesture")
        } else if fields["dismissed_dialog_when"] == .string("after_gesture") {
            // The tap's expectation answered another one after the tap.
            fields["dismissed_dialog_when"] = .string("before_and_after_gesture")
        }
        noted.structuredContent = .object(fields)
        noted.content += "\n(Answered the system dialog \(dialog.shortDescription) before the tap.)"
        return noted
    }
}
