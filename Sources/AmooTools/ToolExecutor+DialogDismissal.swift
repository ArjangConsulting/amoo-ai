import AmooCore
import AmooLogging

private let logger = AmooLogger.forType(BlockingSystemDialog.self)

/// What `dismiss_system_dialogs` did about a system dialog in front.
enum SystemDialogDismissal: Equatable {
    /// Nothing to answer: no dialog, the app's own, one without a harmless button, or the switch is off.
    case leftAlone
    /// A press closed it.
    case answered(BlockingSystemDialog)
    /// It closed before amoo pressed anything.
    case alreadyClosed
    /// It still holds the front, with or without a press having been sent.
    case stillInFront(pressed: Bool)

    /// The dialog a press closed.
    var answered: BlockingSystemDialog? {
        guard case let .answered(dialog) = self else { return nil }
        return dialog
    }

    /// Whether a dialog was in front and no longer is, so what it covered can be tried again.
    var frontIsClear: Bool {
        switch self {
        case .answered, .alreadyClosed: true
        case .leftAlone, .stillInFront: false
        }
    }

    /// `system_dialog_precheck.result`.
    var reportedResult: String {
        switch self {
        case .leftAlone: "left_alone"
        case .answered: "answered"
        case .alreadyClosed: "already_closed"
        case .stillInFront: "refused"
        }
    }
}

extension DriverToolExecutor {
    /// The button to press now, read again just before each press.
    private enum CurrentButton {
        case button(ElementInfo)
        /// The dialog left the front.
        case gone
        /// The read failed, or the dialog is up without that button visible and enabled inside it.
        case unavailable
    }

    /// With `dismiss_system_dialogs=true`, presses the harmless button of a system dialog in front of the
    /// app (never the target app's own "isn't responding"), and returns what became of it.
    /// `found` identifies the initial dialog. Each press checks the current button in its host.
    func dismissSystemDialog(
        arguments: [String: String],
        found: BlockingSystemDialog? = nil
    ) async -> SystemDialogDismissal {
        guard boolArgument(arguments["dismiss_system_dialogs"]) ?? dismissSystemDialogsByDefault,
              let driver = try? await resolveDriver(arguments: arguments)
        else { return .leftAlone }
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
            return .leftAlone
        }
        guard dialog.isSystemPrompt, let button = dialog.harmlessButton else { return .leftAlone }
        var target = arguments["app_id"]
        if target == nil {
            target = try? await driver.currentApp().targetBundleID
        }
        guard !dialog.belongs(to: target) else {
            logger.info("Left the target app's own dialog unanswered", context: "title_length=\(dialog.title.count)")
            return .leftAlone
        }
        return await pressDialog(dialog, label: button.label, driver: driver, arguments: arguments)
    }

    /// Presses the button labelled `label`, once more if the dialog stays: a sheet still sliding in drops a press.
    private func pressDialog(
        _ dialog: BlockingSystemDialog,
        label: String,
        driver: any PlatformDriver,
        arguments: [String: String]
    ) async -> SystemDialogDismissal {
        var pressed = false
        for attempt in 1 ... 2 {
            let current = await Self.withinBudget(milliseconds: 3000) {
                await self.currentButton(labelled: label, of: dialog, driver: driver, arguments: arguments)
            } ?? .unavailable
            guard !Task.isCancelled else { return .leftAlone }
            let point: Point
            switch current {
            case .gone:
                logger.info("A system dialog closed before a press", context: "attempt=\(attempt)")
                return pressed ? .answered(dialog) : .alreadyClosed
            case .unavailable:
                logger.info("A system dialog's button could not be pressed", context: "button=\(label)")
                SystemDialogActivity.current?.record(label, sent: false)
                return .stillInFront(pressed: pressed)
            case let .button(button):
                guard let centre = button.hitPoint ?? button.frame?.centre else {
                    SystemDialogActivity.current?.record(label, sent: false)
                    return .stillInFront(pressed: pressed)
                }
                point = centre
            }
            do {
                try await driver.tap(at: point)
            } catch {
                logger.error("Could not answer a system dialog", error: error, context: "button=\(label)")
                SystemDialogActivity.current?.record(label, sent: false)
                return .stillInFront(pressed: pressed)
            }
            pressed = true
            SystemDialogActivity.current?.record(label, sent: true)
            if await systemDialogClosed(dialog, driver: driver, arguments: arguments) {
                logger.info("Answered a system dialog", context: "button=\(label) attempt=\(attempt)")
                return .answered(dialog)
            }
            logger.info("System dialog still in front after a press", context: "attempt=\(attempt)")
        }
        return .stillInFront(pressed: pressed)
    }

    private func currentButton(
        labelled label: String,
        of dialog: BlockingSystemDialog,
        driver: any PlatformDriver,
        arguments: [String: String]
    ) async -> CurrentButton {
        let current: BlockingSystemDialog?
        if await knownPlatform(driver: driver, arguments: arguments) == .android {
            guard let frontmost = try? await driver.currentApp().bundleID else { return .unavailable }
            guard frontmost == BlockingSystemDialog.androidSystemPackage else { return .gone }
            guard let elements = try? await driver.findElements(ElementSelector()) else { return .unavailable }
            current = BlockingSystemDialog.find(in: elements)
        } else {
            guard let root = try? await driver.getViewHierarchy(appID: dialog.host) else { return .unavailable }
            current = BlockingSystemDialog.findIOS(in: root, host: dialog.host)
            // The link that shows a sheet in the app's tree can drop while the sheet stays on screen.
            if current == nil, await frontSystemDialog(driver: driver, arguments: arguments) == nil {
                return .gone
            }
        }
        guard let current, current.isSystemPrompt, current.title == dialog.title,
              let button = current.harmlessButton, button.label == label else { return .unavailable }
        return .button(button)
    }

    /// Whether `dialog` has left the front within about two seconds of a press.
    private func systemDialogClosed(
        _ dialog: BlockingSystemDialog,
        driver: any PlatformDriver,
        arguments: [String: String]
    ) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(2000)
        repeat {
            guard !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(250))
            do {
                let front = try await OperationDeadline.read(until: .now + .milliseconds(1500)) {
                    await self.frontSystemDialog(driver: driver, arguments: arguments)
                }
                if front?.title != dialog.title {
                    return true
                }
            } catch {
                // A look that did not finish says nothing about the dialog.
                logger.debug("A look for the pressed dialog did not finish", context: "budget_ms=1500")
            }
        } while ContinuousClock.now < deadline
        return false
    }
}
