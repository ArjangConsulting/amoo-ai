import StudioProtocol

/// Calls into SwiftTestCommonsXCUI (SwiftTestCommons 0.11.0 or later) that replace pasted helpers, for a
/// test that uses the library (`useTestCommons`, or a context importing `SwiftTestCommonsXCUI`).
///
/// - `set_text`'s target: the query's `textInput(timeout:)` instead of the pasted `textInput(_:timeout:)`.
/// - `dismiss_keyboard`: `app.dismissKeyboard(by:timeout:)` with `.returnKey()`, or `.hideKey(labels:)`
///   naming both labels the pasted helper looks for, instead of the pasted `dismissKeyboard`.
/// - `set_text` into a field the run proved plain (its recorded type a text field, search field or text
///   view): the element's `replaceText(with:in:timeout:named:)`, which waits for the field, clears it
///   by Unicode scalar and checks the value it ends with. A secure field, whose value cannot be read
///   back that way, or a field of unknown type keeps the pasted `replaceText`.
/// - `scroll_to_element` on an id with no recorded `distance`: the library's bounded drags,
///   `scrollToHittable(_:revealing:maxAttempts:in:)` on the app, which finds the scroll view owning the
///   id. A label selector or a `distance` cap keeps the pasted `scrollToElement`, which handles both.
extension XCUITestEmitter {
    /// Whether the test being emitted calls TestCommonsXCUI's helpers.
    @TaskLocal static var usesTestCommons = false

    /// The module a test imports for the library, and the name a context lists to opt in.
    static let testCommonsModule = "SwiftTestCommonsXCUI"

    /// The labels the pasted `dismissKeyboard` presses, passed to the library's `hideKey`.
    static let hideKeyboardLabels = #"["Hide keyboard", "Dismiss keyboard"]"#

    /// `dismiss_keyboard` through the library.
    static func testCommonsDismissKeyboard(returnKey: Bool) -> String {
        let dismissal = returnKey ? ".returnKey()" : ".hideKey(labels: \(hideKeyboardLabels))"
        return "app.dismissKeyboard(by: \(dismissal), timeout: .seconds(defaultTimeout))"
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
        let reveal = switch direction {
        case "up": ".above"
        case "down": ".below"
        // Content that comes after the viewport lies on the left in a right-to-left layout.
        case "left": ".after(.rightToLeft)"
        default: ".after(.leftToRight)"
        }
        return "app.scrollToHittable(\(variable), revealing: \(reveal), maxAttempts: \(attempts), in: app)"
    }

    /// The recorded types whose value is the text typed, which the library's `replaceText` checks.
    static let plainTextToolkitTypes: Set<String> = ["textField", "searchField", "textView"]

    /// `set_text` through the library, or nil when the pasted `replaceText` must run it. A member of the
    /// element, so a test that also pastes `replaceText` for a secure field still reaches the library's.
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
        return "\(variable).replaceText(with: \(literal(value)), in: app, timeout: .seconds(\(timeout)),"
            + " named: \(literal(variable)))"
    }

    /// Whether `body` calls the pasted `textInput(_:timeout:)`, rather than only the library's.
    static func callsPastedTextInput(_ body: String) -> Bool {
        body.replacingOccurrences(of: ".textInput(timeout: ", with: "").contains("textInput(")
    }
}
