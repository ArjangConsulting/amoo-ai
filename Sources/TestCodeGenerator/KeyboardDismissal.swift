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

    static func xcuiTestStatement(_ operation: StudioToolOperation, indent: String) -> String {
        "\(indent)dismissKeyboard(\(usesReturnKey(operation) ? "usingReturnKey: true" : ""))"
    }

    static func espressoStatement(_ operation: StudioToolOperation, indent: String) -> String {
        usesReturnKey(operation)
            ? "\(indent)onView(hasFocus()).perform(pressImeActionButton())"
            : "\(indent)closeSoftKeyboard()"
    }

    /// `closeSoftKeyboard()` is an Espresso call, so another app's dialog can block it as it blocks
    /// `pressBack()`.
    static func composeStatement(
        _ operation: StudioToolOperation,
        indent: String,
        dialogs answersSystemDialogs: Bool
    ) -> String {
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

    /// The generated XCUITest helper, at member indentation, for a body that calls it.
    static func xcuiTestHelper(body: String) -> String {
        guard body.contains("dismissKeyboard(") else { return "" }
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
                let deadline: Date = Date().addingTimeInterval(defaultTimeout)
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
            + ComposeNodeHelpers.imports(body: body, existing: existing))
            .map { "\n\($0)" }
            .joined()
    }
}
