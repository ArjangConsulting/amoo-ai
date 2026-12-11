import StudioProtocol

/// Calls into TestCommonsXCUI (0.7.0 or later) that replace pasted helpers, for a test that uses the
/// library (`useTestCommons`, or a context importing `TestCommonsXCUI`).
///
/// - `set_text`'s target: `textInput(in:timeout:)` instead of the pasted `textInput(_:timeout:)`.
/// - `dismiss_keyboard`: `dismissKeyboard(in:by:timeout:)` with `.returnKey()`, or `.hideKey(labels:)`
///   naming both labels the pasted helper looks for, instead of the pasted `dismissKeyboard`.
/// - `set_text` into a field the run proved plain (its recorded type a text field, search field or text
///   view): `TestCommonsXCUI.replaceText(in:with:timeout:named:)`, which waits for the field, clears
///   it by Unicode scalar and checks the value it ends with. A secure field, whose value the library
///   cannot read back, or a field of unknown type keeps the pasted `replaceText`.
/// - `scroll_to_element` on an id with no recorded `distance`: the library's bounded drags,
///   `scrollVerticallyUntilHittable` (`revealingAbove` for `up`) or `scrollHorizontallyUntilHittable`
///   (`.rightToLeft` for `left`), on the app, which finds the scroll view owning the id. A label
///   selector or a `distance` cap keeps the pasted `scrollToElement`, which handles both.
extension XCUITestEmitter {
    /// Whether the test being emitted calls TestCommonsXCUI's helpers.
    @TaskLocal static var usesTestCommons = false

    /// The labels the pasted `dismissKeyboard` presses, passed to the library's `hideKey`.
    static let hideKeyboardLabels = #"["Hide keyboard", "Dismiss keyboard"]"#

    /// `dismiss_keyboard` through the library.
    static func testCommonsDismissKeyboard(returnKey: Bool) -> String {
        let dismissal = returnKey ? ".returnKey()" : ".hideKey(labels: \(hideKeyboardLabels))"
        return "dismissKeyboard(in: app, by: \(dismissal), timeout: defaultTimeout)"
    }

    /// `scroll_to_element` through the library, or nil when the pasted helper must run it.
    static func testCommonsScroll(
        _ operation: StudioToolOperation,
        variable: String,
        direction: String,
        attempts: Int
    ) -> String? {
        let arguments = operation.arguments
        guard usesTestCommons, arguments["id"] != nil, arguments["label"] == nil,
              arguments["contains_text"] == nil, arguments["distance"] == nil
        else { return nil }
        switch direction {
        case "up", "down":
            let above = direction == "up" ? ", revealingAbove: true" : ""
            return "app.scrollVerticallyUntilHittable(\(variable), maxAttempts: \(attempts)\(above), in: app)"
        default:
            let reading = direction == "left" ? ", direction: .rightToLeft" : ""
            return "app.scrollHorizontallyUntilHittable(\(variable), maxAttempts: \(attempts)\(reading), in: app)"
        }
    }

    /// The recorded types whose value is the text typed, which the library's `replaceText` checks.
    static let plainTextToolkitTypes: Set<String> = ["textField", "searchField", "textView"]

    /// `set_text` through the library, or nil when the pasted `replaceText` must run it. Qualified, so a
    /// test that also pastes `replaceText` for a secure field still reaches the library's.
    static func testCommonsReplaceText(
        _ operation: StudioToolOperation,
        variable: String,
        context: StudioTestContext?
    ) throws -> String? {
        let arguments = operation.arguments
        let plain = arguments["toolkit_type"].map(plainTextToolkitTypes.contains)
            ?? (arguments["element_type"] == "textField")
        guard usesTestCommons, plain, let value = arguments["value"] else { return nil }
        let timeout = try timeoutExpression(operation, context: context)
        return "TestCommonsXCUI.replaceText(in: \(variable), with: \(literal(value)), timeout: \(timeout),"
            + " named: \(literal(variable)))"
    }

    /// Whether `body` calls the pasted `textInput(_:timeout:)`, rather than only the library's.
    static func callsPastedTextInput(_ body: String) -> Bool {
        body.replacingOccurrences(of: "textInput(in: ", with: "").contains("textInput(")
    }
}
