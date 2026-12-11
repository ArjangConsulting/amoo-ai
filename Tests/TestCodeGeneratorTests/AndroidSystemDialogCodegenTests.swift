import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A flow that asked amoo to answer system dialogs (`dismiss_system_dialogs`) generates an Android test
/// that answers another app's "isn't responding" dialog the same way. That dialog takes window focus,
/// so every Espresso call fails behind it; Compose queries and actions do not, which leaves only
/// `pressBack()` in a Compose test.
final class AndroidSystemDialogCodegenTests: XCTestCase {
    private let viewsOperations: [StudioToolOperation] = [
        .init(id: "op-1", tool: "tap_element", arguments: ["id": "sign_in.submit"]),
        .init(id: "op-2", tool: "set_text", arguments: ["id": "email", "value": "user@example.com"]),
        .init(id: "op-3", tool: "assert_checked", arguments: ["id": "remember", "expected": "true"]),
        .init(id: "op-4", tool: "swipe_in_direction", arguments: ["direction": "up"]),
        .init(id: "op-5", tool: "drag", arguments: ["id": "card", "to_id": "done-column"]),
        .init(id: "op-6", tool: "take_screenshot", arguments: [:]),
        .init(id: "op-7", tool: "press_back", arguments: [:]),
        .init(id: "op-8", tool: "assert_not_visible", arguments: ["id": "spinner"])
    ]

    private let composeOperations: [StudioToolOperation] = [
        .init(id: "op-1", tool: "tap_element", arguments: ["id": "sign_in.submit"]),
        .init(id: "op-2", tool: "assert_visible", arguments: ["id": "home.title"]),
        .init(id: "op-3", tool: "press_back", arguments: [:])
    ]

    private func makeTest(_ operations: [StudioToolOperation], answering: Bool) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Sign In",
            description: "",
            platform: .android,
            steps: [.init(id: "step-1", instruction: "Sign in", expected: "Home")],
            compiledPlan: .init(compiler: "session-compiler", compilerVersion: "1", toolOperations: operations)
        ).answeringSystemDialogs(answering)
    }

    /// The test method's lines that start an Espresso call, outside the wrapper's own line. A pasted
    /// helper the step calls runs inside the step's wrapper, so only the method body is checked.
    private func unwrappedEspressoCalls(in source: String) -> [String] {
        let all = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let lines = Array(all.drop { $0 != "@Test" })
        return lines.indices.compactMap { index in
            let line = lines[index]
            let call = KotlinSystemDialog.espressoCalls.contains { line.hasPrefix($0) }
            let previous = index > 0 ? lines[index - 1] : ""
            let inBlock = previous == KotlinSystemDialog.wrapperCall
            // An argument of a call wrapped over several lines is not a call of its own.
            let continues = ["(", ",", "="].contains { previous.hasSuffix($0) }
            return call && !inBlock && !continues ? line : nil
        }
    }

    func testEveryEspressoCallInAViewsTestIsWrappedAndOnlyWaitIsPressed() throws {
        for shared in [false, true] {
            let source = try EspressoEmitter(useTestCommons: shared).generate(
                makeTest(viewsOperations, answering: true)
            ).source

            XCTAssertEqual(unwrappedEspressoCalls(in: source), [], source)
            XCTAssertTrue(source.contains("private fun <T> answeringSystemDialog(step: () -> T): T {"), source)
            XCTAssertTrue(source.contains(#"By.res("android", "aerr_wait")"#), source)
            XCTAssertFalse(source.contains("aerr_close"), "never presses Close app")
            XCTAssertFalse(source.contains("aerr_restart"), "never answers a crash dialog")
            XCTAssertTrue(source.contains(#"it.javaClass.simpleName == "RootViewWithoutFocusException""#), source)
            XCTAssertTrue(source.contains("import androidx.test.uiautomator.UiDevice"), source)
            XCTAssertTrue(source.contains("answeringSystemDialog { pressBack() }"), source)
            XCTAssertTrue(source.contains("answeringSystemDialog { onView(isRoot()).perform(swipeUp()) }"), source)
            XCTAssertTrue(source.contains("// take_screenshot"), "a comment is left as it is")
            XCTAssertEqual(
                source.components(separatedBy: "import androidx.test.platform.app.InstrumentationRegistry").count,
                2
            )
        }
    }

    /// Each call is retried on its own: wrapping a whole step would repeat a call that already landed.
    func testAWaitAndItsActionAreWrappedSeparately() throws {
        let source = try EspressoEmitter().generate(makeTest(viewsOperations, answering: true)).source
        let id = #"anyOf(hasResourceEntryName("sign_in.submit"), withContentDescription("sign_in.submit"))"#

        let expected = """
                    answeringSystemDialog {
                        onView(isRoot())
                            .perform(
                                waitUntilDisplayed(
                                    \(id),
                                    5000L,
                                ),
                            )
                    }
                    answeringSystemDialog {
                        onView(\(id))
                            .perform(click())
                    }
        """
        XCTAssertTrue(source.contains(expected), "a long call is wrapped inside its own block\n\(source)")
    }

    func testAComposeTestWrapsOnlyPressBack() throws {
        for shared in [false, true] {
            let source = try ComposeEspressoEmitter(useTestCommons: shared).generate(
                makeTest(composeOperations, answering: true)
            ).source

            XCTAssertTrue(source.contains("answeringSystemDialog { pressBack() }"), source)
            XCTAssertEqual(
                source.components(separatedBy: "answeringSystemDialog {").count,
                2,
                "only the back press\n\(source)"
            )
            XCTAssertTrue(source.contains("private fun answerSystemDialog(): Boolean {"), source)
            XCTAssertTrue(source.contains("import androidx.test.uiautomator.Until"), source)
            XCTAssertTrue(source.contains("composeTestRule.onNode("), source)
        }
    }

    func testATestWhoseFlowDidNotAskIsUnchanged() throws {
        let views = try EspressoEmitter().generate(makeTest(viewsOperations, answering: false)).source
        XCTAssertFalse(views.contains("answeringSystemDialog"), views)
        XCTAssertFalse(views.contains("uiautomator"), views)
        let compose = try ComposeEspressoEmitter().generate(makeTest(composeOperations, answering: false)).source
        XCTAssertFalse(compose.contains("answeringSystemDialog"), compose)
        XCTAssertFalse(compose.contains("uiautomator"), compose)
    }

    /// Compose waits and taps are unaffected by the dialog, so a Compose test without a back press
    /// gains nothing.
    func testAComposeTestWithoutABackPressIsUnchanged() throws {
        let operations = Array(composeOperations.dropLast())
        let answering = try ComposeEspressoEmitter().generate(makeTest(operations, answering: true)).source
        let plain = try ComposeEspressoEmitter().generate(makeTest(operations, answering: false)).source
        XCTAssertEqual(answering, plain)
    }

    func testEveryOperationStillMaps() throws {
        let views = try EspressoEmitter().generateMapped(makeTest(viewsOperations, answering: true))
        XCTAssertEqual(views.sourceMap.map(\.operationId), viewsOperations.map(\.id))
        let compose = try ComposeEspressoEmitter().generateMapped(makeTest(composeOperations, answering: true))
        XCTAssertEqual(compose.sourceMap.map(\.operationId), composeOperations.map(\.id))
    }

    /// The harness functions the binding tests call, as a team's test library would provide them.
    private static let harness = """

    fun <T> answeringDialogs(step: () -> T): T = step()

    fun pressDialogWait(): Boolean = false
    """

    private func makeTest(
        _ operations: [StudioToolOperation],
        bindings: StudioTestContext.SystemDialogBindings
    ) -> StudioAuthoredTest {
        makeTest(operations, answering: true)
            .replacingTestContext(StudioTestContext(systemDialogBindings: bindings))
    }

    func testABoundWrapperReplacesEachWrappedCallAndNothingIsPasted() throws {
        let bindings = StudioTestContext.SystemDialogBindings(answeringSystemDialog: "answeringDialogs { {{step}} }")
        let views = try EspressoEmitter().generate(makeTest(viewsOperations, bindings: bindings)).source
        let compose = try ComposeEspressoEmitter().generate(makeTest(composeOperations, bindings: bindings)).source

        for source in [views, compose] {
            XCTAssertFalse(source.contains("answeringSystemDialog"), source)
            XCTAssertFalse(source.contains("fun answerSystemDialog"), source)
            XCTAssertFalse(source.contains("androidx.test.uiautomator"), source)
            XCTAssertTrue(source.contains("answeringDialogs { pressBack() }"), source)
            try CompileVerification.verifyKotlinCompiles(source + Self.harness)
        }
        XCTAssertEqual(unwrappedEspressoCalls(in: views.replacingOccurrences(
            of: "answeringDialogs {", with: KotlinSystemDialog.wrapperCall
        )), [])
    }

    func testABoundAnswerLeavesOnlyTheWrapperPastedAndNoUiAutomatorImport() throws {
        let bindings = StudioTestContext.SystemDialogBindings(answerSystemDialog: "pressDialogWait()")
        let views = try EspressoEmitter().generate(makeTest(viewsOperations, bindings: bindings)).source
        let compose = try ComposeEspressoEmitter().generate(makeTest(composeOperations, bindings: bindings)).source

        for source in [views, compose] {
            XCTAssertTrue(source.contains("private fun <T> answeringSystemDialog(step: () -> T): T {"), source)
            XCTAssertTrue(source.contains("            pressDialogWait()\n"), source)
            XCTAssertFalse(source.contains("fun answerSystemDialog"), source)
            XCTAssertFalse(source.contains("androidx.test.uiautomator"), source)
            try CompileVerification.verifyKotlinCompiles(source + Self.harness)
        }
    }

    func testBindingsChangeNothingForAFlowThatDidNotAsk() throws {
        let bindings = StudioTestContext.SystemDialogBindings(
            answeringSystemDialog: "answeringDialogs { {{step}} }",
            answerSystemDialog: "pressDialogWait()"
        )
        let bound = makeTest(viewsOperations, answering: false)
            .replacingTestContext(StudioTestContext(systemDialogBindings: bindings))
        let plain = makeTest(viewsOperations, answering: false)
            .replacingTestContext(StudioTestContext())
        XCTAssertEqual(try EspressoEmitter().generate(bound).source, try EspressoEmitter().generate(plain).source)
    }

    func testEveryFormCompiles() throws {
        for shared in [false, true] {
            try CompileVerification.verifyKotlinCompiles(
                EspressoEmitter(useTestCommons: shared).generate(makeTest(viewsOperations, answering: true)).source
            )
            try CompileVerification.verifyKotlinCompiles(
                ComposeEspressoEmitter(useTestCommons: shared)
                    .generate(makeTest(composeOperations, answering: true)).source
            )
        }
    }
}
