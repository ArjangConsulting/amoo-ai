import AmooCore
import StudioProtocol

extension XCUITestEmitter {
    /// `source` with its waits answering an Apple password prompt, for a test whose flow asked amoo to
    /// answer system prompts (`dismiss_system_dialogs`). Other tests are returned unchanged.
    ///
    /// amoo answers such a prompt when a step fails behind it and runs the step once more; the
    /// generated waits do the same. A wait first gives its condition up to two seconds; if a prompt
    /// covers the app then, it presses its Not Now (never Save) and waits again, so an answered prompt
    /// costs about two seconds rather than the whole timeout. Otherwise it waits out the rest, and
    /// looks for a prompt once more if that fails. iOS draws "Save Password?" in Safari's view
    /// service, over the app, and an Apple Account prompt in SpringBoard, so the helper looks there as
    /// well as in the app. Each answer is an activity in the test's results, with a screenshot of the
    /// prompt, so a pass shows it met one.
    ///
    /// A wait bound in `waitBindings` replaces the helper that would be wrapped here, so
    /// `answeringBeforeBoundWait` answers ahead of it where the call is written.
    ///
    /// A harness that answers prompts itself binds the helpers in `systemDialogBindings`: a bound
    /// `waitAnsweringSystemPrompt` leaves nothing pasted and each wait calls the harness; a bound
    /// `answerSystemPasswordPrompt` keeps the in-file wait helper, which calls the harness to answer.
    static func answeringSystemPrompts(_ source: String, test: StudioAuthoredTest) -> String {
        guard test.platform == .ios, test.compiledPlan?.dismissSystemDialogs == true,
              let helpers = source.range(of: "    private func replaceText(") else { return source }
        let bindings = test.testContext?.systemDialogBindings
        var source = source
        if bindings?.waitAnsweringSystemPrompt == nil {
            source.insert(
                contentsOf: promptHelpers(answering: bindings?.answerSystemPasswordPrompt, context: test.testContext),
                at: helpers.lowerBound
            )
        }
        let wait = bindings?.waitAnsweringSystemPrompt
        for condition in XCUITestWait.allCases.compactMap(\.condition) {
            // The plain helpers assert the condition, so it is wrapped and a timeout only waits again
            // after a prompt was answered.
            source = source.replacingOccurrences(
                of: "            \(condition),\n",
                with: "            \(answering(condition, binding: wait, indent: "            ")),\n"
            )
        }
        for helper in XCUITestWait.allCases {
            guard let method = helper.testCommonsMethod, let condition = helper.condition else { continue }
            let call = "element.\(method)"
            // The library's wait asserts inside, so its wait is preceded by one that answers a prompt.
            source = source.replacingOccurrences(
                of: "        \(call)(\n",
                with: "        _ = \(answering(condition, binding: wait, indent: "        "))\n        \(call)(\n"
            )
        }
        return answeringBeforeBlindGestures(source, bindings: bindings)
    }

    /// `call`, a `waitBindings` wait, after a wait that answers a prompt, for a test whose flow asked.
    /// The repository's wait knows nothing of prompts, so the condition it is about to assert is waited
    /// for first, through the same helper or binding as a pasted wait. A template that takes
    /// `{{answersSystemPrompts}}` answers for itself and is left alone.
    static func answeringBeforeBoundWait(
        _ call: String,
        of helper: XCUITestWait,
        _ variable: String,
        timeout: String,
        context: StudioTestContext?
    ) -> String {
        guard answersSystemPrompts, let condition = helper.condition,
              context?.waitBindings[helper.name]?.contains("{{answersSystemPrompts}}") == false else { return call }
        let own = condition.replacingOccurrences(of: "(element,", with: "(\(variable),")
            .replacingOccurrences(of: "element.", with: "\(variable).")
        let wait = answering(
            own, binding: context?.systemDialogBindings?.waitAnsweringSystemPrompt, indent: indent
        ).replacingOccurrences(of: "timeout ?? defaultTimeout", with: timeout)
        return "_ = \(wait)\n\(indent)\(call)"
    }

    /// Statements that send a gesture to a point or a direction, not to an element a wait found.
    static let blindGesturePrefixes = ["app.swipe", "swipe(from: app.", "app.pinch(", "app.coordinate("]

    /// `source` with a prompt answered before each gesture that names no element, as amoo does live:
    /// no wait precedes such a gesture, so under "Save Password?" it would land on the sheet. With only
    /// a bound wait and no bound answer, the harness owns prompts and nothing is added.
    static func answeringBeforeBlindGestures(
        _ source: String,
        bindings: StudioTestContext.SystemDialogBindings?
    ) -> String {
        let answer: String
        if let bound = bindings?.answerSystemPasswordPrompt {
            answer = bound.replacingOccurrences(of: "{{onlyWhileItsServiceRuns}}", with: "true")
                .replacingOccurrences(of: "{{app}}", with: "app")
        } else if bindings?.waitAnsweringSystemPrompt == nil {
            answer = "answerSystemPasswordPrompt(onlyWhileItsServiceRuns: true)"
        } else {
            return source
        }
        return source.components(separatedBy: "\n").map { line in
            let statement = line.drop { $0 == " " }
            guard line.hasPrefix("        "),
                  blindGesturePrefixes.contains(where: statement.hasPrefix) else { return line }
            return "\(line.prefix(line.count - statement.count))_ = \(answer)\n\(line)"
        }.joined(separator: "\n")
    }

    /// The pasted prompt helpers; with `answer` bound, only the wait helper, calling the harness.
    private static func promptHelpers(answering answer: String?, context: StudioTestContext?) -> String {
        let helpers = pasted(systemPromptHelpers, context: context)
        guard let answer else { return helpers }
        func call(onlyWhileItsServiceRuns: Bool) -> String {
            answer.replacingOccurrences(of: "{{onlyWhileItsServiceRuns}}", with: String(onlyWhileItsServiceRuns))
                .replacingOccurrences(of: "{{app}}", with: "app")
        }
        return promptAnsweringSteps.reduce("\n" + helpers) { removingMember(named: $1, from: $0) }
            .dropFirst()
            .replacingOccurrences(
                of: "answerSystemPasswordPrompt(onlyWhileItsServiceRuns: true)",
                with: call(onlyWhileItsServiceRuns: true)
            )
            .replacingOccurrences(of: "answerSystemPasswordPrompt()", with: call(onlyWhileItsServiceRuns: false))
    }

    /// The pasted helpers that answer a prompt, which a harness binding replaces.
    static let promptAnsweringSteps = [
        "answerSystemPasswordPrompt", "systemPasswordPromptPredicate", "pressSystemPromptButton"
    ]

    /// Whether the test being emitted answers system prompts: an iOS test whose flow asked. Bound
    /// templates receive it as `{{answersSystemPrompts}}`.
    @TaskLocal static var answersSystemPrompts = false

    /// Runs `body` with `answersSystemPrompts` set for `test`.
    static func withPromptScope<T>(of test: StudioAuthoredTest, _ body: () throws -> T) rethrows -> T {
        try $answersSystemPrompts.withValue(
            test.platform == .ios && test.compiledPlan?.dismissSystemDialogs == true, operation: body
        )
    }

    /// `template` with `{{answersSystemPrompts}}` filled in.
    static func fillingPromptFlag(_ template: String) -> String {
        template.replacingOccurrences(of: "{{answersSystemPrompts}}", with: String(answersSystemPrompts))
    }

    /// `condition`, a wait for `timeout ?? defaultTimeout`, as a call to the helper that runs it for
    /// the time the helper passes in. The closure goes on its own line at `indent`, so the call stays
    /// under 100 characters.
    ///
    /// A hittability wait looks for a prompt first: XCTest raises "Failed to determine hittability"
    /// rather than timing out on an element under the sheet, so a look after the wait would come too
    /// late.
    static func answering(_ condition: String, binding: String? = nil, indent: String = "") -> String {
        let timed = condition.replacingOccurrences(of: "timeout: timeout ?? defaultTimeout", with: "timeout: $0")
        let looksFirst = condition.contains("\\.isHittable")
        if let binding {
            return binding.replacingOccurrences(of: "{{timeout}}", with: "timeout ?? defaultTimeout")
                .replacingOccurrences(of: "{{lookFirst}}", with: String(looksFirst))
                .replacingOccurrences(of: "{{condition}}", with: "{ \(timed) }")
                .replacingOccurrences(of: "{{app}}", with: "app")
        }
        let lookFirst = looksFirst ? ", lookFirst: true" : ""
        return "waitAnsweringSystemPrompt(timeout: timeout ?? defaultTimeout\(lookFirst)) {\n"
            + "\(indent)    \(timed)\n\(indent)}"
    }

    /// `titles` as the lines of an array literal in `systemPromptHelpers`, one title each.
    private static func titleLines(_ titles: [String]) -> String {
        titles.map { "                \(literal($0))" }.joined(separator: ",\n")
    }

    static let systemPromptHelpers = #"""
        /// Whether `condition` holds within `timeout`, answering an Apple password prompt that covers
        /// the app, as amoo's `dismiss_system_dialogs` does. `condition` waits for the time it is
        /// given. With `lookFirst`, a prompt is looked for before the first wait: evaluating
        /// hittability under a sheet raises an error rather than timing out.
        private func waitAnsweringSystemPrompt(
            timeout: TimeInterval,
            lookFirst: Bool = false,
            _ condition: (TimeInterval) -> Bool
        ) -> Bool {
            let answeredFirst: Bool = lookFirst
                && answerSystemPasswordPrompt(onlyWhileItsServiceRuns: true)
            let first: TimeInterval = answeredFirst ? timeout : min(timeout, 2)
            if condition(first) {
                return true
            }
            if answerSystemPasswordPrompt() {
                return condition(timeout)
            }
            // A wait of two seconds or less has already looked for a prompt once.
            guard timeout > first else {
                return false
            }
            if condition(timeout - first) {
                return true
            }
            return answerSystemPasswordPrompt() && condition(timeout)
        }

        /// Presses the harmless button of an Apple password or account prompt: "Save Password?" in
        /// the app or in Safari's view service, which draws it, or "Apple Account Verification" in
        /// SpringBoard. Never presses Save or Settings, and never answers a permission alert. With
        /// `onlyWhileItsServiceRuns`, looks only in SpringBoard unless Safari's view service runs.
        /// Returns whether it answered one, which the test's results show as an activity with a
        /// screenshot of the prompt.
        private func answerSystemPasswordPrompt(
            onlyWhileItsServiceRuns: Bool = false
        ) -> Bool {
            let service = XCUIApplication(
                bundleIdentifier: "\#(ApplePromptPolicy.safari)"
            )
            let springboard = XCUIApplication(bundleIdentifier: "\#(ApplePromptPolicy.springboard)")
            var hosts: [XCUIApplication] = [springboard, app, service]
            if onlyWhileItsServiceRuns, service.state == .notRunning || service.state == .unknown {
                hosts = [springboard]
            }
            for host in hosts where host.state != .notRunning && host.state != .unknown {
                let prompt: XCUIElement = host.descendants(matching: .any)
                    .matching(systemPasswordPromptPredicate(inSpringBoard: host === springboard))
                    .firstMatch
                guard prompt.exists else {
                    continue
                }
                for label in [\#(ApplePromptPolicy.actions.map(literal).joined(separator: ", "))] {
                    let button: XCUIElement = prompt.buttons[label].firstMatch
                    if button.exists && button.isEnabled {
                        return pressSystemPromptButton(button, labelled: label, on: prompt)
                    }
                }
            }
            return false
        }

        /// What an Apple password or account prompt matches: a sheet or an alert with its title.
        private func systemPasswordPromptPredicate(inSpringBoard: Bool) -> NSPredicate {
            let titles: [String] = inSpringBoard
                ? [
    \#(titleLines(ApplePromptPolicy.accountTitles))
                ]
                : [
    \#(titleLines(ApplePromptPolicy.passwordTitles))
                ]
            let titled: [NSPredicate] = titles.map { NSPredicate(format: "label BEGINSWITH[c] %@", $0) }
            let kinds = NSPredicate(
                format: "elementType IN %@",
                [XCUIElement.ElementType.sheet.rawValue, XCUIElement.ElementType.alert.rawValue]
            )
            return NSCompoundPredicate(andPredicateWithSubpredicates: [
                kinds, NSCompoundPredicate(orPredicateWithSubpredicates: titled)
            ])
        }

        /// Presses `button` on `prompt`, once more if the prompt stays (a prompt still sliding in can
        /// drop a press). A snapshot of an element that is gone throws instead of failing the test,
        /// so the prompt closing on its own between the look and the press is not a failure.
        private func pressSystemPromptButton(
            _ button: XCUIElement,
            labelled label: String,
            on prompt: XCUIElement
        ) -> Bool {
            let title: String = (try? prompt.snapshot())?.label ?? "Apple password prompt"
            return XCTContext.runActivity(named: "Answered \"\(title)\" with \(label)") { activity in
                let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                screenshot.name = "System prompt"
                screenshot.lifetime = .keepAlways
                activity.add(screenshot)
                for timeout in [2.0, 3.0] {
                    guard (try? button.snapshot()) != nil else {
                        return true
                    }
                    // A prompt still sliding in is not hittable yet.
                    let ready: Bool = button.isEnabled
                        && button.wait(for: \.isHittable, toEqual: true, timeout: timeout)
                    guard ready else { return false }
                    button.tap()
                    if prompt.wait(for: \.exists, toEqual: false, timeout: timeout) {
                        return true
                    }
                }
                return false
            }
        }


    """#
}

private extension XCUITestWait {
    /// The condition the pasted helper asserts, which a test that answers system prompts wraps; `nil` for a
    /// state check, which follows a wait that has answered one.
    var condition: String? {
        switch self {
        case .existence: "element.waitForExistence(timeout: timeout ?? defaultTimeout)"
        case .hittability: "element.wait(for: \\.isHittable, toEqual: true, timeout: timeout ?? defaultTimeout)"
        case .absence: "element.wait(for: \\.exists, toEqual: false, timeout: timeout ?? defaultTimeout)"
        case .visibility: "isOnScreen(element, timeout: timeout ?? defaultTimeout)"
        case .selection, .enabled, .selectedCount: nil
        }
    }
}
