import Foundation
import StudioProtocol

/// A binding that calls a method SwiftTestCommonsXCUI also declares, in a test that imports the library.
/// Swift can choose the library's over the repository's own of the same name, for one when the
/// repository's has one more defaulted parameter, and nothing says so: the test compiles and the
/// repository's code never runs. An extension member cannot be called by module name, so amoo can
/// only say which binding is at risk.
public enum LibraryShadowWarning {
    /// The methods SwiftTestCommonsXCUI adds to `XCUIElement`, `XCUIElementQuery` and `XCUIApplication`.
    static let libraryMethods: Set<String> = [
        "adjustSlider", "answerSystemPrompts", "attachDiagnostics", "attachDiagnosticsIfFailed",
        "attachScreenshot", "clearText", "dismissKeyboard", "enterText", "hittableMatch", "isSafelyHittable",
        "moveFocus", "pullToRefresh", "relaunch", "replaceSecureText", "replaceText", "rotateDigitalCrown",
        "satisfies", "scroll", "scrollToEdge", "scrollToHittable", "selectPickerWheelValue", "sendToBackground",
        "setSwitch", "tapWhenHittable", "textInput", "wait", "waitAnsweringSystemPrompts", "waitForCount",
        "waitForKeyboard", "waitForKeyboardHidden", "waitForLabel", "waitForSelectedCount", "waitForStableFrame",
        "waitForState", "waitForUniqueHittable", "waitForValue", "waitToBeEnabled", "waitToBeFocused",
        "waitToBeHittable", "waitToBeOnScreen", "waitToBeSelected", "waitToDisappear", "waitToExist"
    ]

    /// One warning per binding of `test` that is at risk, one per line, or `nil` when there is none.
    public static func warning(for test: StudioAuthoredTest) -> String? {
        guard let context = test.testContext,
              context.useTestCommons
              || TestHelperRendering.imports(for: context).contains(XCUITestEmitter.testCommonsModule)
        else { return nil }
        let bindings = context.waitBindings.map { ("waitBindings.\($0.key)", $0.value) }
            + context.assertionBindings.map { ("assertionBindings.\($0.key)", $0.value) }
        let warnings = bindings.sorted { $0.0 < $1.0 }.flatMap { key, template in
            calledNames(in: template).intersection(libraryMethods).sorted().map { name in
                "warning: \(key) calls \(name), which SwiftTestCommonsXCUI also declares. If you mean your own"
                    + " \(name), rename it: the compiler can silently choose the library's."
            }
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
    }

    /// Every name `template` calls.
    static func calledNames(in template: String) -> Set<String> {
        Set(template.matches(of: /([A-Za-z_][A-Za-z0-9_]*)\s*\(/).map { String($0.1) })
    }
}
