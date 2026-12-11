import StudioProtocol

/// `dismiss_keyboard` in each generated language, mirroring the live tool: by default it only hides
/// the keyboard and never submits anything; `method=return` presses the keyboard's return key, which
/// the flow accepted (a search field submitting its query).
///
/// On iOS that is the single Hide keyboard / Dismiss keyboard control, as live; with `method=return`,
/// the keyboard's own return key, else a typed Return. Either way the keyboard must then be gone. On
/// Android, Espresso's `closeSoftKeyboard()` hides it the way Back does live, and `method=return` sends
/// the focused field's IME action.
enum KeyboardDismissal {
    static func usesReturnKey(_ operation: StudioToolOperation) -> Bool {
        operation.arguments["method"]?.lowercased() == "return"
    }

    /// The context's `dismissKeyboardHelper` call for `operation`, or nil when none is bound.
    /// `{{method}}` becomes the string literal `"hide"` or `"return"` and `{{usingReturnKey}}` a Bool
    /// literal, which read the same in Swift and Kotlin. A template that names another placeholder, or
    /// that cannot tell the call to press the return key a step pressed, stops generation.
    static func boundCall(_ operation: StudioToolOperation, context: StudioTestContext?) throws -> String? {
        guard let template = context?.dismissKeyboardHelper else { return nil }
        let known = ["{{method}}", "{{usingReturnKey}}"]
        if let unknown = template.matches(of: #/\{\{[^}]*\}\}/#).map({ String($0.output) })
            .first(where: { !known.contains($0) }) {
            throw TestCodeGeneratorError.invalidTestHelperTemplate(
                helper: "dismissKeyboardHelper",
                placeholder: unknown
            )
        }
        let returnKey = usesReturnKey(operation)
        if returnKey, !known.contains(where: template.contains) {
            throw TestCodeGeneratorError.unsupportedOnTarget(
                tool: operation.tool,
                target: "a dismissKeyboardHelper without {{method}} or {{usingReturnKey}}",
                reason: "the step pressed the keyboard's return key, and the bound call cannot be told to."
            )
        }
        return template
            .replacingOccurrences(of: "{{method}}", with: returnKey ? #""return""# : #""hide""#)
            .replacingOccurrences(of: "{{usingReturnKey}}", with: returnKey ? "true" : "false")
    }

    static func xcuiTestStatement(
        _ operation: StudioToolOperation,
        indent: String,
        context: StudioTestContext?
    ) throws -> String {
        if let call = try boundCall(operation, context: context) {
            return indent + call
        }
        if XCUITestEmitter.usesTestCommons {
            return indent + XCUITestEmitter.testCommonsDismissKeyboard(returnKey: usesReturnKey(operation))
        }
        return "\(indent)dismissKeyboard(\(usesReturnKey(operation) ? "usingReturnKey: true" : ""))"
    }

    static func espressoStatement(
        _ operation: StudioToolOperation,
        indent: String,
        context: StudioTestContext?
    ) throws -> String {
        if let call = try boundCall(operation, context: context) {
            return indent + call
        }
        return usesReturnKey(operation)
            ? "\(indent)onView(hasFocus()).perform(pressImeActionButton())"
            : "\(indent)closeSoftKeyboard()"
    }

    /// `closeSoftKeyboard()` is an Espresso call, so another app's dialog can block it as it blocks
    /// `pressBack()`.
    static func composeStatement(
        _ operation: StudioToolOperation,
        indent: String,
        context: StudioTestContext?,
        dialogs answersSystemDialogs: Bool
    ) throws -> String {
        // The repository's own call handles what its harness needs, dialogs included.
        if let call = try boundCall(operation, context: context) {
            return indent + call
        }
        if usesReturnKey(operation) {
            return "\(indent)composeTestRule.onNode(isFocused()).performImeAction()"
        }
        return answersSystemDialogs
            ? "\(indent)answeringSystemDialog { closeSoftKeyboard() }"
            : "\(indent)closeSoftKeyboard()"
    }

    /// The imports a generated Kotlin body needs for the calls above, one per line.
    static func kotlinImports(body: String) -> [String] {
        [
            ("closeSoftKeyboard()", "import androidx.test.espresso.Espresso.closeSoftKeyboard"),
            ("pressImeActionButton()", "import androidx.test.espresso.action.ViewActions.pressImeActionButton"),
            (".performImeAction()", "import androidx.compose.ui.test.performImeAction")
        ]
        .filter { body.contains($0.0) }
        .map(\.1)
    }

    /// The generated XCUITest helper, at member indentation, for a body that calls it and a context
    /// that binds no call of its own.
    static func xcuiTestHelper(body: String, context: StudioTestContext?) -> String {
        let pasted = body.contains("dismissKeyboard()") || body.contains("dismissKeyboard(usingReturnKey")
        guard context?.dismissKeyboardHelper == nil, pasted else { return "" }
        return """
            /// Hides the software keyboard: with its one Hide keyboard or Dismiss keyboard control, or
            /// with `usingReturnKey`, the keyboard's own return key, which may submit the field.
            private func dismissKeyboard(
                usingReturnKey: Bool = false,
                file: StaticString = #filePath,
                line: UInt = #line
            ) {
                guard keyboardIsShown() else { return }
                if usingReturnKey {
                    let names: [String] = [
                        "Search", "Return", "Go", "Done", "Next", "Send", "Join", "Route", "Continue"
                    ]
                    let keys: XCUIElementQuery = app.keyboards.buttons.matching(NSPredicate(
                        format: "identifier IN %@ AND label IN %@", names, names.map { $0.lowercased() }
                    ))
                    if keys.count == 1, keys.element.isHittable {
                        keys.element.tap()
                    } else {
                        app.typeText(XCUIKeyboardKey.return.rawValue)
                    }
                } else {
                    let controls: XCUIElementQuery = app.buttons.matching(NSPredicate(
                        format: "label IN %@ AND enabled == true", ["Hide keyboard", "Dismiss keyboard"]
                    ))
                    guard controls.count == 1 else {
                        let message: String = "No single Hide keyboard or Dismiss keyboard control."
                        XCTFail(message, file: file, line: line)
                        return
                    }
                    controls.element.tap()
                }
                let deadline = Date().addingTimeInterval(defaultTimeout)
                while keyboardIsShown(), Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                }
                let message: String = "The keyboard was still shown after dismissing it."
                XCTAssertFalse(keyboardIsShown(), message, file: file, line: line)
            }

            /// A keyboard element can outlive the keyboard; only one on screen counts.
            private func keyboardIsShown() -> Bool {
                app.keyboards.allElementsBoundByIndex.contains { keyboard in
                    let onScreen: CGRect = keyboard.frame.standardized.intersection(app.frame)
                    return !onScreen.isNull && onScreen.width >= 1 && onScreen.height >= 1
                }
            }


        """
    }
}

extension ComposeEspressoEmitter {
    /// The body-driven imports: the shared library's when `shared`, and the keyboard and text-input
    /// calls', leaving out any `existing` already holds.
    static func bodyImports(_ body: String, shared: Bool, existing: String) -> String {
        ((shared ? sharedImports(body: body) : []) + KeyboardDismissal.kotlinImports(body: body)
            + ComposeNodeHelpers.imports(body: body, existing: existing)
            + (body.contains("swipe(start = ") ? SwipeGeometry.composeImports : []))
            .map { "\n\($0)" }
            .joined()
    }
}
