import AmooCore
import AmooLogging
import Foundation

private let logger = AmooLogger.forType(KeyboardDismissalMarks.self)

/// When `dismiss_keyboard` began, found its control and sent it, for `stage_ms`.
struct KeyboardDismissalMarks {
    let started: ContinuousClock.Instant
    let found: ContinuousClock.Instant
    let sent = ContinuousClock.now
}

/// `dismiss_keyboard`: hiding the software keyboard without submitting or closing anything.
extension DriverToolExecutor {
    /// Hides the keyboard using one unambiguous, explicitly named dismissal button, or Back on Android.
    ///
    /// Return can submit a form, Escape can close a sheet, and a generic Done button can save it.
    /// Swiping can dismiss the sheet too, so none of those are default fallbacks; `method=return`
    /// opts in to the return key. Android's Back closes the keyboard first and nothing else while it
    /// is shown, so it is safe there.
    func executeDismissKeyboard(arguments: [String: String], driver: any PlatformDriver) async throws -> ToolResult {
        let method = arguments["method"] ?? "auto"
        guard ["auto", "return"].contains(method) else {
            throw ToolExecutionError(code: "invalid_argument", message: "method must be auto or return")
        }
        let started = ContinuousClock.now
        guard try await driver.isKeyboardVisible() else {
            return .success("Keyboard was not visible", structuredContent: .object([
                "dispatch_status": .string("not_dispatched"), "postcondition_verified": .bool(true)
            ]))
        }
        let appID = queryScopeAppID(arguments: arguments, driver: driver)
        var candidates: [ElementInfo] = []
        for label in ["Hide keyboard", "Dismiss keyboard"] {
            let elements = try await driver.findElements(ElementSelector(label: label), appID: appID)
            candidates += elements.filter {
                $0.label == label && $0.type == .button && $0.isVisible && $0.isEnabled
                    && ($0.hitPoint ?? $0.frame?.centre) != nil
            }
        }
        guard candidates.count == 1, let button = candidates.first,
              let point = button.hitPoint ?? button.frame?.centre else {
            return try await dismissKeyboardWithoutAButton(method: method, driver: driver, started: started)
        }
        let found = ContinuousClock.now
        try await driver.tap(at: point)
        let marks = KeyboardDismissalMarks(started: started, found: found)
        return await confirmedKeyboardDismissal("the '\(button.label)' button", driver: driver, marks: marks)
    }

    /// The result of a dismissal that was sent: confirmed once a read shows the keyboard hidden, polled
    /// for up to two seconds so its hide animation can finish. Either way the gesture was sent, and
    /// `stage_ms` shows `find`, `gesture` and `confirm`.
    private func confirmedKeyboardDismissal(
        _ description: String,
        driver: any PlatformDriver,
        marks: KeyboardDismissalMarks
    ) async -> ToolResult {
        let (gone, checks) = await keyboardIsGone(driver)
        let stages: [String: Swift.Duration] = [
            "find": marks.started.duration(to: marks.found),
            "gesture": marks.found.duration(to: marks.sent),
            "confirm": marks.sent.duration(to: .now)
        ]
        if gone {
            return Self.addingStages(
                .success("Keyboard dismissed with \(description)", structuredContent: Self.keyboardGone), stages
            )
        }
        logger.info("Keyboard still visible after a dismissal", context: "checks=\(checks)")
        return Self.addingStages(ToolResult(
            content: "dismiss_keyboard failed: the keyboard is still visible after \(description), checked"
                + " \(checks) times over two seconds. No further action was taken. Inspect the screen and use an"
                + " explicit app control.",
            isError: true,
            structuredContent: .object([
                "dispatch_status": .string("completed"),
                "postcondition_verified": .bool(false),
                "keyboard_visible": .bool(true),
                "keyboard_checks": .int(checks)
            ])
        ), stages)
    }

    /// No dedicated control: Back on Android, the return key when asked for, otherwise a refusal that
    /// names both options.
    private func dismissKeyboardWithoutAButton(
        method: String,
        driver: any PlatformDriver,
        started: ContinuousClock.Instant
    ) async throws -> ToolResult {
        let platform = try? await driver.deviceInfo().platform
        let (action, description): (() async throws -> Void, String)
        var returnMethod: String?
        var candidates: Value?
        if method == "return" {
            // A hardware Return left a SwiftUI search keyboard up; tapping the keyboard's own key closes it.
            if let key = try await keyboardReturnKey(driver: driver), let point = key.hitPoint ?? key.frame?.centre {
                (action, description) = ({ try await driver.tap(at: point) }, "the keyboard's '\(key.label)' key")
                returnMethod = "keyboard_key"
            } else {
                (action, description) = ({ try await driver.pressKey(.returnKey, modifiers: []) }, "the return key")
                returnMethod = "hardware_return"
                candidates = await returnKeyCandidates(driver: driver)
            }
        } else if platform == .android {
            (action, description) = ({ try await driver.pressBack() }, "Back")
        } else {
            return .error(
                "dismiss_keyboard failed: no unambiguous keyboard-dismiss control was found."
                    + " No action was taken. If pressing the keyboard's return key is acceptable here (a search"
                    + " field submits its query), call dismiss_keyboard method=return; otherwise use tap_element"
                    + " with an explicit app control."
            )
        }
        let found = ContinuousClock.now
        try await action()
        let marks = KeyboardDismissalMarks(started: started, found: found)
        let result = await confirmedKeyboardDismissal(description, driver: driver, marks: marks)
        guard let returnMethod else { return result }
        // Which return was sent: a hardware Return can leave a SwiftUI search keyboard up.
        var fields = result.structuredContent?.objectValue ?? [:]
        fields["return_method"] = .string(returnMethod)
        fields["return_key_candidates"] = candidates
        var noted = result
        noted.structuredContent = .object(fields)
        return noted
    }

    /// The software keyboard's return key ("search", "go", "done"…). Keyboard keys report a capitalised
    /// identifier and the same word in lower case as their label, which an app's own Done button does not.
    ///
    /// One read of the whole screen finds it usually. When that read holds none, as when a long list of
    /// results fills the capture before the keyboard, each identifier is asked for by itself: falling back
    /// to a hardware Return left a SwiftUI search keyboard up.
    ///
    /// A keyboard that has just come up, or settles after a scroll, can lack its keys for a moment, so the
    /// lookup repeats for up to `keyboardKeyLookupMilliseconds` before a hardware Return is sent: every
    /// hardware Return in the runs that showed this left the keyboard up, and every key tap closed it.
    private func keyboardReturnKey(driver: any PlatformDriver) async throws -> ElementInfo? {
        let deadline = ContinuousClock.now + .milliseconds(Self.keyboardKeyLookupMilliseconds)
        var attempts = 0
        while true {
            attempts += 1
            if let key = try await keyboardReturnKeyOnce(driver: driver) {
                return key
            }
            guard ContinuousClock.now + .milliseconds(250) < deadline else {
                logger.info("No keyboard return key found", context: "attempts=\(attempts)")
                return nil
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// What a read of the screen held that looks like a keyboard return key, when the lookup found none:
    /// whether the key was missing, had another label (a glyph-only key), or was not visible. Keyboard key
    /// names only, never field values.
    private func returnKeyCandidates(driver: any PlatformDriver) async -> Value {
        let names = Set(Self.keyboardReturnKeyIDs.map { $0.lowercased() })
        let elements = await (try? driver.findElements(ElementSelector())) ?? []
        let seen = elements.filter { names.contains($0.id.lowercased()) || names.contains($0.label.lowercased()) }
        logger.info("Keyboard return key candidates", context: "count=\(seen.count) total=\(elements.count)")
        return .object([
            "elements_read": .int(elements.count),
            "matches": .array(seen.prefix(8).map { element in
                .object([
                    "id": .string(element.id),
                    "label": .string(element.label),
                    "type": .string(element.type?.rawValue ?? "unknown"),
                    "visible": .bool(element.isVisible)
                ])
            })
        ])
    }

    /// How long `dismiss_keyboard method=return` looks for the keyboard's own return key.
    static let keyboardKeyLookupMilliseconds = 2000

    private func keyboardReturnKeyOnce(driver: any PlatformDriver) async throws -> ElementInfo? {
        func isKey(_ element: ElementInfo) -> Bool {
            Self.keyboardReturnKeyIDs.contains(element.id) && element.label == element.id.lowercased()
        }
        let keys = try await driver.findElements(ElementSelector()).filter(isKey)
        if let key = Self.soleReturnKey(keys) {
            return key
        }
        guard keys.isEmpty else { return nil }
        for id in Self.keyboardReturnKeyIDs {
            let matches = await ((try? driver.findElements(ElementSelector(id: id))) ?? []).filter(isKey)
            if let key = Self.soleReturnKey(matches) {
                logger.info("Found the keyboard's return key by its identifier", context: "key=\(id)")
                return key
            }
        }
        return nil
    }

    /// The one return key among `keys`, visible ones first.
    ///
    /// The first read after the companion starts can report the keyboard's keys not visible while the
    /// keyboard is up and settled: XCTest gives the keyboard window's elements an empty visible frame.
    /// The keyboard is known to be up here, so a sole key-shaped button with a real frame is taken, and
    /// tapped at its frame's centre.
    static func soleReturnKey(_ keys: [ElementInfo]) -> ElementInfo? {
        let visible = keys.filter(\.isVisible)
        if visible.count == 1 {
            return visible.first
        }
        guard visible.isEmpty else { return nil }
        let framed = keys.filter { key in
            key.type == .button && key.frame.map { $0.width > 0 && $0.height > 0 } == true
        }
        guard framed.count == 1, let key = framed.first else { return nil }
        logger.info(
            "Taking a return key reported not visible",
            context: "key=\(key.id) frame=\(key.frame.map { "\($0)" } ?? "none") hit_point=\(key.hitPoint != nil)"
        )
        return key
    }

    /// Identifiers of the software keyboard's return key, most common first.
    static let keyboardReturnKeyIDs = ["Search", "Return", "Go", "Done", "Next", "Send", "Join", "Route", "Continue"]

    /// The keyboard was read back as hidden, so the dismissal is confirmed, not merely dispatched.
    static let keyboardGone: Value = .object([
        "dispatch_status": .string("completed"),
        "outcome_status": .string("target_state_confirmed"),
        "postcondition_verified": .bool(true)
    ])

    /// Whether a read shows the keyboard hidden within two seconds, and how many reads it took.
    private func keyboardIsGone(_ driver: any PlatformDriver) async -> (gone: Bool, checks: Int) {
        let deadline = ContinuousClock.now + .milliseconds(Self.keyboardHideMilliseconds)
        var checks = 0
        repeat {
            try? await Task.sleep(for: .milliseconds(250))
            checks += 1
            if await (try? driver.isKeyboardVisible()) == false {
                return (true, checks)
            }
        } while ContinuousClock.now < deadline
        return (false, checks)
    }

    /// How long a dismissal waits for the keyboard's hide animation before calling it still visible.
    static let keyboardHideMilliseconds = 2000
}
