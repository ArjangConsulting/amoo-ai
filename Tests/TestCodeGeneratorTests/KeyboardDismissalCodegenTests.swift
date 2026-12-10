import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `dismiss_keyboard` in each emitter: it hides the keyboard by default and presses the return key
/// only for `method=return`, and a test that never dismisses the keyboard carries no helper for it.
final class KeyboardDismissalCodegenTests: XCTestCase {
    private func makeTest(platform: Platform, method: String? = nil) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Search",
            description: "",
            platform: platform,
            steps: [],
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: [
                    .init(id: "op-1", tool: "type_text", arguments: ["text": "milk"]),
                    .init(id: "op-2", tool: "dismiss_keyboard", arguments: method.map { ["method": $0] } ?? [:])
                ]
            )
        )
    }

    func testXCUITestCallsItsHelperOnlyWhenTheFlowDismissesTheKeyboard() throws {
        let hide = try XCUITestEmitter().generate(makeTest(platform: .ios)).source
        XCTAssertTrue(hide.contains("        dismissKeyboard()\n"), hide)
        XCTAssertTrue(hide.contains("private func dismissKeyboard("), hide)
        XCTAssertTrue(hide.contains("private func keyboardIsShown() -> Bool"), hide)

        let submit = try XCUITestEmitter().generate(makeTest(platform: .ios, method: "return")).source
        XCTAssertTrue(submit.contains("        dismissKeyboard(usingReturnKey: true)\n"), submit)

        let tap = StudioToolOperation(id: "op-1", tool: "tap_element", arguments: ["id": "submit"])
        let none = StudioAuthoredTest(
            formatVersion: 1,
            name: "Tap",
            description: "",
            platform: .ios,
            steps: [],
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [tap])
        )
        XCTAssertFalse(try XCUITestEmitter().generate(none).source.contains("dismissKeyboard"))
    }

    func testAMacHasNoKeyboardToDismiss() throws {
        let source = try XCUITestEmitter(useTestCommons: false, target: .macos).generate(makeTest(platform: .ios))
            .source
        XCTAssertTrue(source.contains("// dismiss_keyboard: a Mac has no software keyboard to hide."), source)
        XCTAssertFalse(source.contains("private func dismissKeyboard("), source)
    }

    func testEspressoClosesTheKeyboardOrSendsTheImeAction() throws {
        for shared in [false, true] {
            let hide = try EspressoEmitter(useTestCommons: shared).generate(makeTest(platform: .android)).source
            XCTAssertTrue(hide.contains("            closeSoftKeyboard()\n"), hide)
            XCTAssertTrue(hide.contains("import androidx.test.espresso.Espresso.closeSoftKeyboard"), hide)

            let submit = try EspressoEmitter(useTestCommons: shared)
                .generate(makeTest(platform: .android, method: "return")).source
            XCTAssertTrue(submit.contains("onView(hasFocus()).perform(pressImeActionButton())"), submit)
            XCTAssertTrue(submit.contains("import androidx.test.espresso.action.ViewActions.pressImeActionButton"))
            XCTAssertFalse(submit.contains("closeSoftKeyboard"), submit)
        }
    }

    func testComposeClosesTheKeyboardOrPerformsTheImeAction() throws {
        for shared in [false, true] {
            let hide = try ComposeEspressoEmitter(useTestCommons: shared).generate(makeTest(platform: .android)).source
            XCTAssertTrue(hide.contains("closeSoftKeyboard()\n"), hide)
            XCTAssertTrue(hide.contains("import androidx.test.espresso.Espresso.closeSoftKeyboard"), hide)

            let submit = try ComposeEspressoEmitter(useTestCommons: shared)
                .generate(makeTest(platform: .android, method: "return")).source
            XCTAssertTrue(submit.contains("composeTestRule.onNode(isFocused()).performImeAction()"), submit)
            XCTAssertTrue(submit.contains("import androidx.compose.ui.test.performImeAction"), submit)
        }
    }
}
