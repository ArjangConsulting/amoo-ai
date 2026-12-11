import Foundation
import StudioProtocol

/// Generated Android tests answering another app's "isn't responding" dialog, for a test whose flow
/// asked amoo to answer system dialogs (`dismiss_system_dialogs`).
///
/// The dialog takes window focus from the app under test, so every Espresso call fails with
/// `RootViewWithoutFocusException` after about 10 seconds until it is answered; Compose semantics
/// queries and actions are not affected. Each Espresso call is wrapped on its own in
/// `answeringSystemDialog { ... }`, which presses the dialog's Wait and runs that call once more only
/// when it failed for want of focus. Espresso sends nothing before it has focus, so the retry never
/// repeats an action. A whole step is never wrapped, because an earlier call in it may have landed.
///
/// The helper copies KotlinTestCommons' `answeringSystemDialog`, as the runtime's policy: Wait only,
/// never Close app, no crash dialog, and never the app under test's own dialog.
enum KotlinSystemDialog {
    /// The call that runs a wrapped Espresso call.
    static let wrapperCall = "answeringSystemDialog {"

    /// `statement` with each top-level Espresso call that starts with one of `calls` wrapped.
    ///
    /// A call spanning several lines (a wait with an `allOf` matcher, a drag) is wrapped as a block.
    /// Comment lines and other statements are left as they are.
    static func wrapping(_ statement: String, calls: [String]) -> String {
        var output: [String] = []
        var group: [Substring] = []
        var depth = 0
        for line in statement.split(separator: "\n", omittingEmptySubsequences: false) {
            group.append(line)
            depth += parenthesisBalance(of: line)
            if depth <= 0 {
                output.append(wrapped(group, calls: calls))
                group = []
                depth = 0
            }
        }
        output.append(contentsOf: group.map(String.init))
        return output.joined(separator: "\n")
    }

    /// The Espresso calls the Views emitter emits, including the KotlinTestCommons waits.
    static let espressoCalls = [
        "onView(", "pressBack()", "closeSoftKeyboard()", "waitUntilDisplayed(", "waitUntilNotDisplayed("
    ]

    private static func wrapped(_ lines: [Substring], calls: [String]) -> String {
        guard let first = lines.first else { return "" }
        let code = first.drop { $0 == " " }
        guard calls.contains(where: { code.hasPrefix($0) }) else { return lines.joined(separator: "\n") }
        let indent = String(first.prefix { $0 == " " })
        if lines.count == 1 {
            return "\(indent)\(wrapperCall) \(code) }"
        }
        return (["\(indent)\(wrapperCall)"] + lines.map { "    \($0)" } + ["\(indent)}"])
            .joined(separator: "\n")
    }

    /// Opening minus closing parentheses on `line`, outside string literals and line comments.
    private static func parenthesisBalance(of line: Substring) -> Int {
        if line.drop(while: { $0 == " " }).hasPrefix("//") {
            return 0
        }
        var balance = 0
        var inString = false
        var escaped = false
        for character in line {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "(" {
                balance += 1
            } else if character == ")" {
                balance -= 1
            }
        }
        return balance
    }

    /// The imports the pasted helper needs beyond those every generated test has.
    static let imports = [
        "import androidx.test.platform.app.InstrumentationRegistry",
        "import androidx.test.uiautomator.By",
        "import androidx.test.uiautomator.UiDevice",
        "import androidx.test.uiautomator.Until"
    ]

    /// The pasted helpers, indented for the class body. They need
    /// `androidTestImplementation("androidx.test.uiautomator:uiautomator:<version>")`.
    static let helpers = indented(wrapperSource + "\n\n" + answerSource)

    /// The test body, helpers and imports once the context's `systemDialogBindings` apply. A bound
    /// `answeringSystemDialog` replaces each wrapper call and nothing is pasted; a bound
    /// `answerSystemDialog` leaves only the wrapper pasted, calling it, with no UiAutomator import.
    static func finishing(_ body: String, bindings: StudioTestContext.SystemDialogBindings?) -> Finished {
        guard body.contains(wrapperCall) else { return Finished(body: body, helpers: nil, imports: []) }
        if let wrapper = bindings?.answeringSystemDialog,
           let step = wrapper.range(of: #"\{\s*\{\{step\}\}\s*\}\s*$"#, options: .regularExpression) {
            let opening = wrapper[..<step.lowerBound].trimmingCharacters(in: .whitespaces) + " {"
            return Finished(body: body.replacingOccurrences(of: wrapperCall, with: opening), helpers: nil, imports: [])
        }
        if let answer = bindings?.answerSystemDialog {
            let wrapper = wrapperSource
                .replacingOccurrences(of: "Needs androidx.test.uiautomator. ", with: "")
                .replacingOccurrences(of: "answerSystemDialog()", with: answer)
            return Finished(body: body, helpers: indented(wrapper), imports: [])
        }
        return Finished(body: body, helpers: helpers, imports: imports)
    }

    /// A test body once system dialog bindings apply, with the helpers to paste (nil for none) and
    /// the imports they need.
    struct Finished {
        let body: String
        let helpers: String?
        let imports: [String]
    }

    private static func indented(_ raw: String) -> String {
        raw.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : "    \($0)" }
            .joined(separator: "\n")
    }

    private static let wrapperSource = """
    // Runs `step` once more when it failed for want of window focus behind another app's "isn't
    // responding" dialog, after pressing the dialog's Wait. Espresso sends nothing before it has
    // focus, so the retry never repeats an action; any other failure is rethrown as it is.
    // Needs androidx.test.uiautomator. KotlinTestCommons' `device` module has the same helper.
    private fun <T> answeringSystemDialog(step: () -> T): T {
        try {
            return step()
        } catch (failure: Throwable) {
            val focusLost =
                generateSequence(failure) { it.cause }
                    .take(16)
                    .any { it.javaClass.simpleName == "RootViewWithoutFocusException" }
            if (!focusLost) throw failure
            val answered = try {
                answerSystemDialog()
            } catch (lookFailure: Exception) {
                failure.addSuppressed(lookFailure)
                false
            }
            if (!answered) throw failure
            try {
                return step()
            } catch (retryFailure: Throwable) {
                retryFailure.addSuppressed(failure)
                throw retryFailure
            }
        }
    }
    """

    private static let answerSource = """
    // Presses Wait, never Close app, on another app's "isn't responding" dialog. A crash dialog
    // has no Wait, and the app under test's own dialog, named by its label or package, is left
    // alone: that hang is the app's own.
    private fun answerSystemDialog(): Boolean {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val device = UiDevice.getInstance(instrumentation)
        val context = instrumentation.targetContext
        val label =
            context.applicationInfo
                .loadLabel(context.packageManager)
                .toString()
                .lowercase()
        val generic = setOf("com", "org", "net", "android", "app", "apps", "ios", "qa", "debug", "dev", "staging")
        val parts =
            context.packageName
                .lowercase()
                .split('.')
                .filter { it.length > 3 && it !in generic }
        repeat(2) { press ->
            val wait = device.findObject(By.res("android", "aerr_wait")) ?: return press > 0
            val title = device.findObject(By.res("android", "alertTitle"))?.text?.lowercase() ?: return false
            if ((label.isNotBlank() && title.contains(label)) || parts.any { title.contains(it) }) return false
            wait.click()
            if (device.wait(Until.gone(By.res("android", "aerr_wait")), 2_000L) == true) return true
        }
        return false
    }
    """
}
