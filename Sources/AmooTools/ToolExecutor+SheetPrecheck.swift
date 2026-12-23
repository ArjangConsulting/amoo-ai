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
            await ResolvedTargetType.$current.withValue(ResolvedTargetType()) {
                await DriverNotes.$current.withValue(DriverNotes()) {
                    await executeOrderedCall(toolName: toolName, arguments: arguments)
                }
            }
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
        // Reported on every tap the check runs for, so "looked and found none" reads apart from "never looked".
        var report: [String: Value] = [:]
        defer {
            request.log.addPrecheck(started.duration(to: .now))
            request.log.reportPrecheck(report)
        }
        return await withSpan("system_dialog.precheck") { span in
            let look = await lookForSystemDialogBeforeTap(
                hierarchy: hierarchy, foreground: foreground, arguments: request.arguments, driver: driver
            )
            span.attributes["amoo.system_dialog.source"] = look.lookedIn.last ?? "none"
            report = look.report
            let (dialog, platform) = (look.dialog, look.platform)
            guard let dialog else {
                span.attributes["amoo.system_dialog.answered"] = false
                return .proceed
            }
            guard dialog.isSystemPrompt, let button = dialog.harmlessButton, !dialog.owns(matched) else {
                span.attributes["amoo.system_dialog.answered"] = false
                report["result"] = .string("left_alone")
                return .proceed
            }
            logger.info("A system dialog is in front before a tap", context: "platform=\(platform?.rawValue ?? "?")")
            let activity = SystemDialogActivity.current
            let (pressesBefore, failuresBefore) = (activity?.pressed.count ?? 0, activity?.failed.count ?? 0)
            let answered = await dismissSystemDialog(arguments: request.arguments, found: dialog)
            let pressed = (activity?.pressed.count ?? 0) > pressesBefore
            let pressFailed = (activity?.failed.count ?? 0) > failuresBefore
            span.attributes["amoo.system_dialog.answered"] = answered != nil
            if let answered {
                report["result"] = .string("answered")
                activity?.recordAnsweredBeforeGesture(answered)
                logger.info("Answered a system dialog before a tap", context: "button=\(button.label)")
                return .reprepare
            }
            guard pressed || pressFailed else {
                // Left alone on purpose (the target app's own "isn't responding"): tap as before.
                report["result"] = .string("left_alone")
                return .proceed
            }
            report["result"] = .string("refused")
            activity?.recordActedBeforeGesture()
            logger.info("A system dialog stayed in front before a tap", context: "pressed=\(pressed)")
            let why = pressed
                ? "stayed in front after amoo pressed \(button.label)"
                : "is in front, and amoo could not press \(button.label)"
            return .refuse(ToolExecutionError(
                code: "system_dialog_in_front",
                message: "tap_element refused: the system dialog \(dialog.shortDescription) \(why), so the tap was"
                    + " not sent; it would land on the dialog. Answer it with tap_element on \(button.label).",
                extra: ["dispatch_status": .string("not_dispatched"), "blocking_dialog": dialog.value]
            ).result)
        }
    }

    /// Where the check before a tap looked for a system dialog, and what it found.
    struct DialogLook {
        var dialog: BlockingSystemDialog?
        var platform: Platform?
        var lookedIn: [String] = []
        var hostState: AppState?
        /// The app's own tree went unread on iOS, so a sheet linked into it alone would be missed.
        var skipped = false
        /// How long it waited for a sheet a host in the foreground was about to show.
        var waitedForSheet: Swift.Duration?
        /// How many elements the last read of the sheet's host returned, so a host showing its own content
        /// (an in-app browser) reads apart from one about to show a sheet. Nil when it was not read.
        var hostElements: Int?
        var springboardRead: Swift.Duration?

        var report: [String: Value] {
            var report: [String: Value] = [
                "looked_in": .array(lookedIn.map(Value.string)),
                "result": .string(dialog != nil ? "found" : skipped ? "skipped_no_hierarchy" : "none_found")
            ]
            if let hostState {
                report["host_state"] = .string(hostState.rawValue)
            }
            if let springboardRead {
                report["springboard_read_ms"] = .int(DriverToolExecutor.milliseconds(springboardRead))
            }
            if let waitedForSheet {
                report["waited_for_sheet_ms"] = .int(DriverToolExecutor.milliseconds(waitedForSheet))
            }
            if let hostElements {
                report["host_elements"] = .int(hostElements)
            }
            return report
        }
    }

    /// Looks for a system dialog in front before a tap: on Android in the app in front, on iOS in the
    /// hittable check's hierarchy and, since that read does not show what another process draws over the
    /// app, in SpringBoard and in the sheet's process while it runs.
    func lookForSystemDialogBeforeTap(
        hierarchy: ViewNode?,
        foreground: String?,
        arguments: [String: String],
        driver: any PlatformDriver
    ) async -> DialogLook {
        var look = await DialogLook(platform: knownPlatform(driver: driver, arguments: arguments))
        if look.platform == .android {
            look.lookedIn.append("foreground")
            look.dialog = await blockingSystemDialog(frontmost: foreground, driver: driver)
            return look
        }
        if let hierarchy {
            look.lookedIn.append("hierarchy")
            // A sheet without a frame cannot tell its own elements from the app's.
            if let inTree = BlockingSystemDialog.findIOS(in: hierarchy), inTree.frame != nil {
                look.dialog = inTree
                return look
            }
        }
        if look.platform == .ios {
            look.lookedIn.append("springboard")
            let started = ContinuousClock.now
            let alerts = await (try? driver.findElements(ElementSelector(), appID: BlockingSystemDialog.iosAlertHost))
            look.springboardRead = started.duration(to: .now)
            if let alert = BlockingSystemDialog.findIOS(in: alerts ?? [], host: BlockingSystemDialog.iosAlertHost),
               alert.frame != nil {
                look.dialog = alert
                return look
            }
        }
        look = await lookingInSheetHosts(look, driver: driver)
        look.skipped = look.dialog == nil && hierarchy == nil
        return look
    }

    /// `look` after reading each of `BlockingSystemDialog.iosSheetHosts` that runs: one state query for
    /// a host that does not. A view service drawing over another app runs in the background, which the
    /// companion reports as `suspended`, so any running state counts.
    ///
    /// A host in the foreground (`running`) that shows no sheet yet is about to: in AutoFill runs every
    /// tap absorbed by "Save Password?" met the host running with nothing readable, and no tap that met
    /// it `suspended` was. So a running host is read again, for up to `sheetArrivalMilliseconds`, until
    /// the sheet shows or the host leaves the foreground. Nothing is sent meanwhile, so no gesture is
    /// ever sent twice.
    private func lookingInSheetHosts(_ look: DialogLook, driver: any PlatformDriver) async -> DialogLook {
        var look = look
        for host in BlockingSystemDialog.iosSheetHosts {
            guard let state = try? await driver.appState(appID: host) else { continue }
            look.hostState = state
            guard state == .running || state == .suspended else { continue }
            look.lookedIn.append("host")
            logger.debug("Reading a system sheet's host before a tap", context: "host=\(host) state=\(state)")
            if let dialog = await hostedSheet(host, into: &look, driver: driver) {
                look.dialog = dialog
                return look
            }
            guard state == .running else { continue }
            let waitStarted = ContinuousClock.now
            let deadline = waitStarted + .milliseconds(Self.sheetArrivalMilliseconds)
            var current = state
            while current == .running, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(250))
                current = await (try? driver.appState(appID: host)) ?? .unknown
                look.hostState = current
                if current == .running || current == .suspended,
                   let dialog = await hostedSheet(host, into: &look, driver: driver) {
                    look.dialog = dialog
                    break
                }
            }
            look.waitedForSheet = waitStarted.duration(to: .now)
            logger.info(
                "Waited for a system sheet its host was about to show",
                context: "found=\(look.dialog != nil) host_state=\(current)"
            )
            if look.dialog != nil {
                return look
            }
        }
        return look
    }

    /// How long the check before a tap keeps reading a sheet host in the foreground that shows no sheet yet.
    static let sheetArrivalMilliseconds = 2000

    /// The sheet `host` shows, noting in `look` how many elements the read returned.
    private func hostedSheet(
        _ host: String,
        into look: inout DialogLook,
        driver: any PlatformDriver
    ) async -> BlockingSystemDialog? {
        let read = try? await driver.findElements(ElementSelector(), appID: host)
        look.hostElements = read?.count
        let elements = read ?? []
        guard let dialog = BlockingSystemDialog.findIOS(in: elements), dialog.frame != nil else { return nil }
        return dialog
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
        noted.content += "\n(Answered the system dialog \(dialog.shortDescription) before the gesture.)"
        return noted
    }
}
