import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Real-compiles generated test source with the actual toolchains (swiftc against the iOS
/// Simulator SDK; kotlinc against a resolved Espresso/JUnit/Hamcrest classpath), rather than
/// only asserting on substrings the way `TestCodeGeneratorTests` does. This is what actually
/// catches invalid output — three real bugs (an invalid Espresso `pressBack()` call, a
/// digit-leading class/method name, and an unescaped control character in a string literal)
/// slipped past the substring-based tests and were only caught by this tier.
final class GeneratedCodeCompileTests: XCTestCase {
    /// One operation per supported tool, plus the specific inputs that broke earlier: a name
    /// starting with a digit and text containing a newline/tab.
    private static let allToolOperations: [StudioToolOperation] = [
        .init(id: "op-1", tool: "tap_element", arguments: ["id": "email-field"]),
        .init(id: "op-2", tool: "set_text", arguments: ["id": "email-field", "value": "user@example.com"]),
        .init(id: "op-3", tool: "type_text", arguments: ["text": "line one\nline two\ttabbed"]),
        .init(id: "op-4", tool: "swipe_in_direction", arguments: ["direction": "up", "element_id": "list"]),
        .init(id: "op-5", tool: "wait_for_element", arguments: ["id": "spinner", "timeout_ms": "2000"]),
        // scroll followed by a targeted step -> performScrollToNode path.
        .init(id: "op-6", tool: "scroll", arguments: ["direction": "down"]),
        .init(id: "op-7", tool: "assert_visible", arguments: ["label": "Welcome"]),
        .init(id: "op-8", tool: "assert_not_visible", arguments: ["id": "spinner"]),
        .init(id: "op-9", tool: "assert_text", arguments: ["id": "greeting", "value": "Hi there"]),
        .init(id: "op-9b", tool: "assert_value", arguments: ["id": "email-field", "value": "user@example.com"]),
        // Drag-and-drop between two elements, then pinches on an element and on the whole app.
        .init(id: "op-9c", tool: "drag", arguments: ["id": "card", "to_id": "done-column"]),
        .init(
            id: "op-9d",
            tool: "drag",
            arguments: ["label": "Card", "to_contains_text": "Done", "hold_ms": "600", "duration_ms": "400"]
        ),
        .init(id: "op-9e", tool: "pinch", arguments: ["id": "map", "scale": "2"]),
        .init(id: "op-9f", tool: "pinch", arguments: ["scale": "0.5", "velocity": "2"]),
        .init(id: "op-10", tool: "take_screenshot", arguments: [:]),
        .init(id: "op-11", tool: "press_back", arguments: [:]),
        .init(id: "op-11b", tool: "dismiss_keyboard", arguments: [:]),
        .init(id: "op-11c", tool: "dismiss_keyboard", arguments: ["method": "return"]),
        .init(id: "op-11d", tool: "press_home", arguments: [:]),
        .init(id: "op-11e", tool: "activate_application", arguments: [:]),
        .init(id: "op-12", tool: "assert_enabled", arguments: ["id": "submit-button"]),
        .init(id: "op-12b", tool: "assert_enabled", arguments: ["id": "submit-button", "expected": "false"]),
        // trailing scroll with no following target -> scrollByViewport fallback path.
        .init(id: "op-13", tool: "scroll", arguments: ["direction": "down", "distance": "400"])
    ]

    private func makeTest(platform: Platform) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "2FA Sign In Flow",
            description: "",
            platform: platform,
            steps: [.init(id: "step-1", instruction: "Sign in", expected: "Home screen appears")],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: Self.allToolOperations)
        )
    }

    func testGeneratedXCUITestCompiles() throws {
        let result = try XCUITestEmitter().generate(makeTest(platform: .ios))
        try CompileVerification.verifySwiftCompiles(result.source)
    }

    func testGeneratedEspressoTestCompiles() throws {
        let result = try EspressoEmitter().generate(makeTest(platform: .android))
        try CompileVerification.verifyKotlinCompiles(result.source)
    }

    /// A `package` line has to come before the imports, or kotlinc rejects the file.
    func testGeneratedEspressoTestInAPackageCompiles() throws {
        let test = makeTest(platform: .android)
            .replacingTestContext(StudioTestContext(kotlinPackage: "com.example.app"))
        let result = try EspressoEmitter().generate(test)
        XCTAssertTrue(result.source.hasPrefix("package com.example.app\n"))
        try CompileVerification.verifyKotlinCompiles(result.source)
    }

    func testGeneratedComposeEspressoTestCompiles() throws {
        let result = try ComposeEspressoEmitter().generate(makeTest(platform: .android))
        try CompileVerification.verifyKotlinCompiles(result.source)
    }

    func testGeneratedEspressoTestWithSharedHelpersCompiles() throws {
        let result = try EspressoEmitter(useTestCommons: true).generate(makeTest(platform: .android))
        try CompileVerification.verifyKotlinCompiles(result.source)
    }

    func testGeneratedComposeEspressoTestWithSharedHelpersCompiles() throws {
        let result = try ComposeEspressoEmitter(useTestCommons: true).generate(makeTest(platform: .android))
        try CompileVerification.verifyKotlinCompiles(result.source)
    }

    /// Picks among duplicate matches (`index` / `first`) on every targeting step.
    private static let pickOperations: [StudioToolOperation] = [
        .init(id: "p1", tool: "tap_element", arguments: ["id": "tab.reports", "index": "1"]),
        .init(id: "p2", tool: "assert_visible", arguments: ["label": "Reports", "first": "true"]),
        .init(id: "p3", tool: "tap_element", arguments: ["contains_text": "Rep", "index": "0"]),
        // A substring value check, beside an exact one.
        .init(id: "p4", tool: "assert_value", arguments: ["id": "greeting", "contains": "Hi"]),
        .init(id: "p5", tool: "assert_value", arguments: ["id": "greeting", "value": "Hi there"]),
        // Scrolling a below-the-fold row into view, in both directions of travel.
        .init(id: "p6", tool: "scroll_to_element", arguments: ["id": "row.far", "max_attempts": "5"]),
        .init(id: "p7", tool: "scroll_to_element", arguments: ["label": "Top", "direction": "up"])
    ]

    private func makePickTest(platform: Platform) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Pick Flow",
            description: "",
            platform: platform,
            steps: [.init(id: "step-1", instruction: "Tap", expected: "Tapped")],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: Self.pickOperations)
        )
    }

    func testGeneratedXCUITestWithAnIdiomGuardCompiles() throws {
        var test = makePickTest(platform: .ios)
        test = StudioAuthoredTest(
            formatVersion: test.formatVersion,
            name: test.name,
            description: test.description,
            platform: .ios,
            steps: test.steps,
            testContext: StudioTestContext(requiredIdiom: .pad),
            compiledPlan: test.compiledPlan
        )
        let result = try XCUITestEmitter().generate(test)
        try CompileVerification.verifySwiftCompiles(result.source)
    }

    func testGeneratedXCUITestPicksAndSubstringValueCompile() throws {
        let result = try XCUITestEmitter().generate(makePickTest(platform: .ios))
        XCTAssertTrue(result.source.contains(".contains(\"Hi\")"), result.source)
        try CompileVerification.verifySwiftCompiles(result.source)
    }

    func testGeneratedEspressoPicksCompile() throws {
        let result = try EspressoEmitter().generate(makePickTest(platform: .android))
        XCTAssertTrue(result.source.contains("private fun withIndex("), "the helper accompanies its use")
        try CompileVerification.verifyKotlinCompiles(result.source)
    }

    func testGeneratedComposePicksCompile() throws {
        let result = try ComposeEspressoEmitter().generate(makePickTest(platform: .android))
        try CompileVerification.verifyKotlinCompiles(result.source)
    }

    /// Native state assertions build a `SemanticsMatcher` inline in shared mode too, so its import must be
    /// the test package's, not the semantics package's.
    func testComposeStateAssertionsWithSharedHelpersCompile() throws {
        let operations: [StudioToolOperation] = [
            .init(id: "s1", tool: "assert_selected", arguments: ["id": "tab.home", "expected": "true"]),
            .init(id: "s2", tool: "assert_checked", arguments: ["id": "remember", "expected": "false"]),
            .init(id: "s3", tool: "assert_state_description", arguments: ["id": "volume", "value": "Loud"])
        ]
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "State Flow",
            description: "",
            platform: .android,
            steps: [.init(id: "step-1", instruction: "Check", expected: "Checked")],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: operations)
        )
        let source = try ComposeEspressoEmitter(useTestCommons: true).generate(test).source
        XCTAssertFalse(source.contains("import androidx.compose.ui.semantics.SemanticsMatcher"), source)
        try CompileVerification.verifyKotlinCompiles(source)
    }

    /// A lazy list never composes an off-screen item, so `scroll_to_element` scrolls the container until
    /// the node exists before it waits for it, rather than waiting first and calling `performScrollTo()`.
    func testComposeScrollToElementScrollsTheContainerBeforeItWaits() throws {
        let source = try ComposeEspressoEmitter().generate(makePickTest(platform: .android)).source

        XCTAssertFalse(source.contains("performScrollTo()"), source)
        XCTAssertTrue(source.contains("private fun scrollContainer(vertical: Boolean)"), source)
        let flat = source.unwrapped
        let scroll = try XCTUnwrap(flat.range(of: "scrollContainer(vertical=true).performScrollToNode("), source)
        let wait = try XCTUnwrap(
            flat.range(of: "fetchSemanticsNodes().isNotEmpty()", range: scroll.upperBound ..< flat.endIndex),
            source
        )
        XCTAssertLessThan(scroll.lowerBound, wait.lowerBound)
    }

    func testGeneratedEspressoPicksWithSharedHelpersCompile() throws {
        let result = try EspressoEmitter(useTestCommons: true).generate(makePickTest(platform: .android))
        XCTAssertFalse(result.source.contains("private fun withIndex("))
        try CompileVerification.verifyKotlinCompiles(result.source)
    }

    func testGeneratedComposePicksWithSharedHelpersCompile() throws {
        let result = try ComposeEspressoEmitter(useTestCommons: true).generate(makePickTest(platform: .android))
        try CompileVerification.verifyKotlinCompiles(result.source)
    }
}
