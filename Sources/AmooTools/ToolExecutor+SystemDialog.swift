import AmooCore
import AmooLogging
import StudioProtocol

private let logger = AmooLogger.forType(BlockingSystemDialog.self)

/// A system dialog holding the foreground, such as Android's "<app> isn't responding".
///
/// Android draws its ANR and crash dialogs in the `android` package, so a launch that met one
/// reported only "frontmost app is android", and finding the cause took a screenshot and a query.
struct BlockingSystemDialog: Equatable {
    var title: String
    /// `id: label` of each button, such as `aerr_wait: Wait`.
    var actions: [String]
    /// The button `dismiss_system_dialogs` presses: one that only closes the dialog (Android's Wait,
    /// iOS's Not Now or Cancel). nil when the dialog offers none, so it is never answered.
    var harmlessButton: ElementInfo?
    /// Whether the system drew it. Android's dialogs always are; on iOS an app's own alert has the same
    /// element types as Apple's sheets, so only a title in `appleSystemPromptTitles` counts, and only
    /// those are ever answered: cancelling the app's "Discard changes?" would hide a behaviour change.
    var isSystemPrompt = true
    /// The iOS alert or sheet's frame; nil on Android and when the capture reports none.
    var frame: Rect?
    /// Every element inside the dialog's node, when it was found in a hierarchy read.
    var members: [ElementInfo] = []

    /// Buttons that close a dialog without changing anything: never Save, Allow, Close app or OK.
    static let harmlessLabels: Set = ["wait", "not now", "cancel", "dismiss", "no thanks", "don't save"]

    /// Lowercased title prefixes of the Apple prompts that interrupt a run over the app.
    static let appleSystemPromptTitles = [
        "save password", "save this password", "would you like to save this password", "update password",
        "update saved password", "sign in to apple account",
        // The account daemon's reminders to sign in again, both with Not Now and Settings.
        "apple account verification", "apple account required", "apple id verification"
    ]

    /// iOS processes that draw a system sheet over the app: Safari's view service draws "Save
    /// Password?" and "Update Password?" in a remote view that is not part of SpringBoard's tree. When
    /// the link that shows the sheet inside the app's tree drops, only a read of its host finds it.
    static let iosSheetHosts = ["com.apple.SafariViewService"]

    /// SpringBoard draws the alerts iOS services post over any app, such as "Apple Account
    /// Verification", and the app's tree never shows them. It always runs in the foreground, so unlike
    /// `iosSheetHosts` its state says nothing about an alert on its way.
    static let iosAlertHost = "com.apple.springboard"

    /// Android's own package, frontmost while one of its dialogs is up.
    static let androidSystemPackage = "android"
    /// The amoo companion's app, frontmost when its instrumentation has stopped.
    static let companionPackages: Set<String> = ["com.amoo.companion", "com.amoo.companion.test"]

    /// The dialog among `elements`, recognised by the framework's `alertTitle` and `aerr_*` buttons.
    static func find(in elements: [ElementInfo]) -> Self? {
        let buttons = elements.filter { $0.id.hasPrefix("aerr_") }
        guard !buttons.isEmpty, let title = elements.first(where: { $0.id == "alertTitle" })?.label else { return nil }
        return Self(
            title: title,
            actions: buttons.map { "\($0.id): \($0.label)" },
            harmlessButton: buttons.first { $0.id == "aerr_wait" }
        )
    }

    /// An iOS alert or sheet in front ("Save Password?" with Not Now and Save), with the buttons inside
    /// its frame. It may be the app's own; `isSystemPrompt` says whether Apple's.
    static func findIOS(in elements: [ElementInfo]) -> Self? {
        guard let sheet = elements.first(where: {
            ($0.type == .sheet || $0.type == .alert) && $0.isVisible
                && !$0.label.trimmingCharacters(in: .whitespaces).isEmpty
        }) else { return nil }
        let buttons = elements.filter { element in
            guard element.type == .button, !element.label.isEmpty,
                  let point = element.hitPoint ?? element.frame?.centre else { return false }
            guard let frame = sheet.frame else { return true }
            return (frame.x ... frame.x + frame.width).contains(point.x)
                && (frame.y ... frame.y + frame.height).contains(point.y)
        }
        return Self(
            title: sheet.label,
            actions: buttons.map(\.label),
            harmlessButton: buttons.first { harmlessLabels.contains($0.label.lowercased()) },
            isSystemPrompt: isAppleSystemPrompt(sheet.label),
            frame: sheet.frame
        )
    }

    /// An iOS alert or sheet in `root`, a hierarchy read, as ``findIOS(in:)-([ElementInfo])`` finds one
    /// among elements.
    static func findIOS(in root: ViewNode) -> Self? {
        var elements: [ElementInfo] = []
        func collect(_ node: ViewNode) {
            elements.append(ElementInfo(
                id: node.id,
                label: node.label,
                type: node.type,
                frame: node.frame,
                hitPoint: node.hitPoint,
                isEnabled: node.isEnabled,
                isVisible: node.isVisible
            ))
            node.children.forEach(collect)
        }
        collect(root)
        guard var dialog = findIOS(in: elements) else { return nil }
        func sheetNode(_ node: ViewNode) -> ViewNode? {
            if node.type == .sheet || node.type == .alert, node.isVisible, node.label == dialog.title {
                return node
            }
            return node.children.lazy.compactMap(sheetNode).first
        }
        if let sheet = sheetNode(root) {
            var inside: [ElementInfo] = []
            func members(_ node: ViewNode) {
                inside.append(ElementInfo(id: node.id, label: node.label, type: node.type, frame: node.frame))
                node.children.forEach(members)
            }
            sheet.children.forEach(members)
            dialog.members = inside
        }
        return dialog
    }

    /// Whether `element` is part of this dialog (a button, field or link inside it): a step that taps it
    /// answers the dialog itself. An app control under the dialog with the same label is not.
    func owns(_ element: ElementInfo) -> Bool {
        if element.id.hasPrefix("aerr_") {
            return true
        }
        guard let point = element.hitPoint ?? element.frame?.centre else { return false }
        func contains(_ rect: Rect?) -> Bool {
            guard let rect else { return false }
            return (rect.x ... rect.x + rect.width).contains(point.x)
                && (rect.y ... rect.y + rect.height).contains(point.y)
        }
        let member = members.contains { node in
            ((!node.id.isEmpty && node.id == element.id) || (!node.label.isEmpty && node.label == element.label))
                && contains(node.frame)
        }
        return member || (actions.contains(element.label) && contains(frame))
    }

    static func isAppleSystemPrompt(_ title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespaces).lowercased()
        return appleSystemPromptTitles.contains { title.hasPrefix($0) }
    }

    /// Whether this is the target app's own "isn't responding" dialog, judged by a distinctive part of
    /// its package id appearing in the title ("Exampleapp isn't responding" for com.exampleapp.android.qa).
    /// Its own hang is a finding, so it is never answered. Apple's prompts never name the app.
    func belongs(to appID: String?) -> Bool {
        guard let appID, !Self.isAppleSystemPrompt(title) else { return false }
        let generic: Set = ["com", "org", "net", "android", "app", "apps", "ios", "qa", "debug", "dev", "staging"]
        let title = title.lowercased()
        return appID.lowercased().split(separator: ".")
            .contains { $0.count > 3 && !generic.contains(String($0)) && title.contains($0) }
    }

    var value: Value {
        .object([
            "title": .string(title),
            "actions": .array(actions.map(Value.string)),
            "system": .bool(isSystemPrompt)
        ])
    }

    var shortDescription: String {
        "\"\(title)\" (\(actions.joined(separator: ", ")))"
    }

    var sentence: String {
        "a system dialog is in front: \"\(title)\" (\(actions.joined(separator: ", "))). Tap one of its buttons"
            + " with tap_element, then retry"
    }
}

extension DriverToolExecutor {
    /// The system dialog in front when `frontmost` is Android's own package, read with one query.
    func blockingSystemDialog(frontmost: String?, driver: any PlatformDriver) async -> BlockingSystemDialog? {
        guard frontmost == BlockingSystemDialog.androidSystemPackage else { return nil }
        logger.debug("Looking for a blocking system dialog", context: "frontmost=android")
        let elements = await (try? driver.findElements(ElementSelector())) ?? []
        let dialog = BlockingSystemDialog.find(in: elements)
        logger.info("Blocking system dialog check finished", context: "found=\(dialog != nil)")
        return dialog
    }

    /// The system dialog in front on either platform: Android's `android` package dialogs, or an iOS
    /// system alert or sheet. nil when none is up.
    ///
    /// On iOS the app's tree usually shows a sheet another process draws over it, through a link the
    /// system keeps between the two. When that link drops (after the app was deactivated and
    /// reactivated, say), the sheet stays on screen while the app's tree holds only the application
    /// element, so a read that finds no dialog there reads each process in `iosSheetHosts`, and before
    /// them SpringBoard, whose alerts are never in the app's tree and cover everything else.
    func frontSystemDialog(driver: any PlatformDriver, arguments: [String: String]) async -> BlockingSystemDialog? {
        guard let platform = await knownPlatform(driver: driver, arguments: arguments) else { return nil }
        if platform == .android {
            let frontmost = try? await driver.currentApp().bundleID
            return await blockingSystemDialog(frontmost: frontmost, driver: driver)
        }
        let elements = await (try? driver.findElements(ElementSelector())) ?? []
        if let dialog = BlockingSystemDialog.findIOS(in: elements) {
            return dialog
        }
        let alertHosts = platform == .ios ? [BlockingSystemDialog.iosAlertHost] : []
        for host in alertHosts + BlockingSystemDialog.iosSheetHosts {
            logger.debug("Looking for a system sheet in its host process", context: "host=\(host)")
            let hosted = await (try? driver.findElements(ElementSelector(), appID: host)) ?? []
            if let dialog = BlockingSystemDialog.findIOS(in: hosted) {
                logger.info("Found a system sheet in its host process", context: "host=\(host)")
                return dialog
            }
        }
        return nil
    }

    /// Sets `dismiss_system_dialogs` for calls that do not pass it; `amoo flow` applies the flow's switch.
    public func setDismissSystemDialogsByDefault(_ value: Bool) {
        dismissSystemDialogsByDefault = value
    }

    /// A failed step behind a system dialog (another app's ANR, iOS "Save Password?") answered on
    /// request, then run once more; `result` unchanged otherwise.
    func retryingPastSystemDialog(
        _ result: ToolResult,
        tool: String,
        arguments: [String: String],
        credentialClass: CredentialField.Class?
    ) async throws -> ToolResult {
        // A gesture that already landed is never sent again: tapping a sign-in button twice is a
        // different test. Its own expectation answers the prompt and looks again instead.
        guard result.isError, !FailureFollowUp.skipped,
              Self.dialogSensitiveTools.union(["device_launch_app"]).contains(tool),
              result.structuredContent?.objectValue?["dispatch_status"] != .string("completed"),
              result.structuredContent?.objectValue?["dismissed_dialog"] == nil,
              SystemDialogActivity.current?.actedBeforeGesture != true,
              let answered = await dismissSystemDialog(arguments: arguments) else { return result }
        let retried = try await CredentialDispatch.$fieldClass.withValue(credentialClass) {
            try await self.dispatch(toolName: tool, arguments: arguments)
        }
        return Self.notingAnsweredDialog(retried, answered)
    }

    /// Runs a tool; when it throws a failure that a system dialog in front can cause (a selector miss,
    /// a gesture the companion could not send), answers the dialog on request and runs the tool once
    /// more. `answered` names the dialog, so the result of a retry that throws again still says so;
    /// `failed` is when the first run threw, for `stage_ms`.
    func dispatchingPastThrownSystemDialog(
        tool: String,
        arguments: [String: String],
        credentialClass: CredentialField.Class?,
        answered: inout BlockingSystemDialog?,
        failed: inout ContinuousClock.Instant?
    ) async throws -> ToolResult {
        let precheck = await answeringSystemDialogBeforeGesture(tool: tool, arguments: arguments)
        if let refusal = precheck.refusal {
            return Self.reportingPrecheck(refusal, precheck)
        }
        do {
            let result = try await CredentialDispatch.$fieldClass.withValue(credentialClass) {
                try await self.dispatch(toolName: tool, arguments: arguments)
            }
            return await checkingForSystemDialogAfterGesture(
                Self.reportingPrecheck(result, precheck), tool: tool, arguments: arguments, precheck: precheck
            )
        } catch {
            guard !FailureFollowUp.skipped, Self.dialogSensitiveTools.contains(tool),
                  Self.mayBeBehindSystemDialog(error),
                  SystemDialogActivity.current?.actedBeforeGesture != true else { throw error }
            failed = .now
            logger.debug("A thrown failure may be a system dialog in front", context: "tool=\(tool)")
            guard let dialog = await dismissSystemDialog(arguments: arguments) else { throw error }
            answered = dialog
            logger.info("Retrying a thrown failure after answering a system dialog", context: "tool=\(tool)")
            var retried = try await CredentialDispatch.$fieldClass.withValue(credentialClass) {
                try await self.dispatch(toolName: tool, arguments: arguments)
            }
            retried = Self.notingAnsweredDialog(retried, dialog)
            answered = nil
            return retried
        }
    }

    /// Whether `error` can come from a system dialog covering the app: a selector that matched
    /// nothing, or a gesture the companion reported as not sent. A gesture known to have landed, a
    /// device or channel failure, a spent time budget or a cancellation never is.
    static func mayBeBehindSystemDialog(_ error: any Error) -> Bool {
        switch error {
        case let error as ToolExecutionError:
            ["element_not_found", "element_not_actionable"].contains(error.code)
                && error.extra["dispatch_status"] == .string("not_dispatched")
        case is GestureNotSent:
            true
        case AmooError.commandFailed:
            true
        default:
            false
        }
    }

    /// `result` with the answered dialog in `dismissed_dialog` and its note.
    static func notingAnsweredDialog(_ result: ToolResult, _ dialog: BlockingSystemDialog) -> ToolResult {
        var noted = result
        var fields = noted.structuredContent?.objectValue ?? [:]
        fields["dismissed_dialog"] = dialog.value
        fields["dismissed_dialog_when"] = .string("after_failure")
        noted.structuredContent = .object(fields)
        noted.content += "\n(Answered the system dialog \(dialog.shortDescription) and retried.)"
        return noted
    }

    /// The platform from the session or the executor's configuration, asking the device only when
    /// neither knows: an unresponsive device should not be asked twice.
    func knownPlatform(driver: any PlatformDriver, arguments: [String: String]) async -> Platform? {
        if let id = arguments["session_id"], let session = await sessionManager?.session(id) {
            return session.platform
        }
        if let defaultPlatform {
            return defaultPlatform
        }
        return try? await driver.deviceInfo().platform
    }

    /// Tools whose failure can be a system dialog in front rather than the app.
    static let dialogSensitiveTools: Set = [
        "tap_element", "set_text", "fill_field", "type_text", "scroll_to_element", "scroll", "swipe_in_direction",
        "assert_visible", "assert_enabled", "assert_value", "assert_selected", "assert_checked",
        "assert_selected_count", "assert_state_description", "assert_screen_changed", "find_elements", "navigate_to"
    ]

    /// A failed element step names the system dialog in front of the app, so the cause is in the
    /// failure instead of in a screenshot taken afterwards.
    func diagnoseBlockingDialog(_ original: ToolResult, tool: String, arguments: [String: String]) async -> ToolResult {
        var fields = original.structuredContent?.objectValue ?? [:]
        let failed = original.isError || fields["expected_effect_met"] == .bool(false)
        // A device or channel failure is not a dialog in front, and asking the device again only waits.
        // A look this call already made for a dialog to answer is not repeated.
        guard failed, Self.dialogSensitiveTools.contains(tool), fields["blocking_dialog"] == nil,
              fields["failure_scope"] == nil, fields["code"] != .string("deadline_exceeded"),
              SystemDialogActivity.current?.foundNone != true,
              let driver = try? await resolveDriver(arguments: arguments),
              let dialog = await Self.withinBudget(milliseconds: 2000, {
                  await self.frontSystemDialog(driver: driver, arguments: arguments)
              })
        else { return original }
        logger.info("Failed step met a system dialog", context: "tool=\(tool)")
        fields["blocking_dialog"] = dialog.value
        var result = original
        // The dialog is why the element is not on screen, so the guess about the cause goes.
        result.content = result.content.replacing(Self.nothingSimilarNote, with: "")
        result.content += await blockingDialogHint(
            dialog,
            arguments: arguments,
            dispatchCompleted: fields["dispatch_status"] == .string("completed"),
            driver: driver
        )
        result.structuredContent = .object(fields)
        return result
    }

    /// What to do about `dialog`, which is still in front: never suggests the switch the call already has.
    private func blockingDialogHint(
        _ dialog: BlockingSystemDialog,
        arguments: [String: String],
        dispatchCompleted: Bool,
        driver: any PlatformDriver
    ) async -> String {
        guard dialog.isSystemPrompt else {
            return "\nA dialog is in front: \(dialog.shortDescription). It is not a known system prompt, so"
                + " dismiss_system_dialogs leaves it: answer it with tap_element if the flow expects it."
        }
        let front = "\nA system dialog is in front: \(dialog.shortDescription)."
        guard boolArgument(arguments["dismiss_system_dialogs"]) ?? dismissSystemDialogsByDefault else {
            return front + " Answer it with tap_element, or pass dismiss_system_dialogs=true to let amoo press"
                + " its harmless button and retry."
        }
        guard let button = dialog.harmlessButton else {
            return front + " dismiss_system_dialogs is on, but it has no button that only closes it"
                + " (Not Now, Cancel, Wait): answer it with tap_element."
        }
        var target = arguments["app_id"]
        if target == nil {
            target = try? await driver.currentApp().targetBundleID
        }
        if dialog.belongs(to: target) {
            return front + " dismiss_system_dialogs is on, but its title names the target app, so amoo"
                + " leaves it as a finding."
        }
        let activity = SystemDialogActivity.current
        if activity?.pressed.contains(button.label) == true {
            return front + " dismiss_system_dialogs is on, but it was still in front after amoo pressed"
                + " \(button.label). Answer it with tap_element on \(button.label)."
        }
        // Nothing was pressed: the press failed to send, the step's gesture had already been sent
        // (never repeated), or the dialog came up after amoo looked for one.
        let why = if activity?.failed.contains(button.label) == true {
            "its press could not be sent"
        } else if dispatchCompleted {
            "the step's gesture had already been sent, and amoo never sends one twice"
        } else {
            "it was not in front when amoo looked for it after the failure"
        }
        return front + " dismiss_system_dialogs is on, but amoo did not press \(button.label): \(why)."
            + " Answer it with tap_element, then retry."
    }

    /// With `dismiss_system_dialogs=true`, presses the harmless button of a system dialog in front of the
    /// app (never the target app's own "isn't responding"), and returns what it answered.
    /// `found` is a dialog the caller already read in front, which saves reading it again.
    func dismissSystemDialog(
        arguments: [String: String],
        found: BlockingSystemDialog? = nil
    ) async -> BlockingSystemDialog? {
        guard boolArgument(arguments["dismiss_system_dialogs"]) ?? dismissSystemDialogsByDefault,
              let driver = try? await resolveDriver(arguments: arguments)
        else { return nil }
        // nil when the look ran out of time; .some(nil) when it finished and found none. Only the
        // second spares the failure's diagnosis a look of its own: a busy host can take longer.
        let front: BlockingSystemDialog?? = if let found {
            .some(found)
        } else {
            try? await OperationDeadline.read(until: .now + .milliseconds(2000)) {
                await self.frontSystemDialog(driver: driver, arguments: arguments)
            }
        }
        guard case let .some(.some(dialog)) = front else {
            if front != nil {
                SystemDialogActivity.current?.recordFoundNone()
            } else {
                logger.info("Looking for a system dialog ran out of time", context: "budget_ms=2000")
            }
            return nil
        }
        guard dialog.isSystemPrompt,
              let button = dialog.harmlessButton, let point = button.hitPoint ?? button.frame?.centre
        else { return nil }
        var target = arguments["app_id"]
        if target == nil {
            target = try? await driver.currentApp().targetBundleID
        }
        guard !dialog.belongs(to: target) else {
            logger.info("Left the target app's own dialog unanswered", context: "title_length=\(dialog.title.count)")
            return nil
        }
        // A sheet still sliding in drops the press, so it is pressed once more if it stays.
        for attempt in 1 ... 2 {
            do {
                try await driver.tap(at: point)
            } catch {
                logger.error("Could not answer a system dialog", error: error, context: "button=\(button.label)")
                SystemDialogActivity.current?.record(button.label, sent: false)
                return nil
            }
            SystemDialogActivity.current?.record(button.label, sent: true)
            if await systemDialogClosed(dialog, driver: driver, arguments: arguments) {
                logger.info("Answered a system dialog", context: "button=\(button.label) attempt=\(attempt)")
                return dialog
            }
            logger.info("System dialog still in front after a press", context: "attempt=\(attempt)")
        }
        return nil
    }

    /// Whether `dialog` has left the front within about two seconds of a press.
    private func systemDialogClosed(
        _ dialog: BlockingSystemDialog,
        driver: any PlatformDriver,
        arguments: [String: String]
    ) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(2000)
        repeat {
            try? await Task.sleep(for: .milliseconds(250))
            let front = await Self.withinBudget(milliseconds: 1500) {
                await self.frontSystemDialog(driver: driver, arguments: arguments)
            }
            if front?.title != dialog.title {
                return true
            }
        } while ContinuousClock.now < deadline
        return false
    }

    /// Why a launch did not reach the foreground, naming a system dialog or a stopped companion
    /// when either is what is in front.
    func launchMismatch(appID: String, frontmost: String, driver: any PlatformDriver) async -> ToolResult {
        var fields: [String: Value] = [
            "app_id": .string(appID), "verified": .bool(false), "frontmost": .string(frontmost)
        ]
        var message = "device_launch_app failed: frontmost app is \(frontmost), expected \(appID)"
        if let dialog = await blockingSystemDialog(frontmost: frontmost, driver: driver) {
            fields["blocking_dialog"] = dialog.value
            message += ": \(dialog.sentence)."
        } else if BlockingSystemDialog.companionPackages.contains(frontmost) {
            fields["failure_scope"] = .string("companion_channel")
            message += ": the amoo companion's own app is in front, so its instrumentation has likely stopped."
                + " Recover it with `amoo env up --runtime-id <runtime>`, then retry."
        }
        return ToolResult(content: message, isError: true, structuredContent: .object(fields))
    }
}
