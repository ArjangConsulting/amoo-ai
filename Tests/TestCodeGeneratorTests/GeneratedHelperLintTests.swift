import StudioProtocol
@testable import TestCodeGenerator
import TestCommons
import XCTest

/// The helpers a generated XCUITest pastes into its class pass a strict SwiftLint configuration of
/// the kind host test targets use: lines of at most 100 characters, function bodies of at most 40
/// lines, explicit types on locals, and one argument or parameter per line once a list wraps. The
/// test body and the class's own declarations are the app's to shape and are not checked here.
/// Skips when `swiftlint` is not installed.
final class GeneratedHelperLintTests: XCTestCase {
    private static let configuration = """
    opt_in_rules:
      - explicit_type_interface
      - multiline_arguments
      - multiline_parameters
      - redundant_type_annotation
      - literal_expression_end_indentation
    disabled_rules:
      - type_body_length
      - file_length
    explicit_type_interface:
      allow_redundancy: true
    line_length:
      warning: 100
      error: 120
    function_body_length:
      warning: 40
      error: 60

    """

    private func generated(
        _ operations: [StudioToolOperation],
        answeringPrompts: Bool = false,
        context: StudioTestContext? = nil,
        target: XCUITestEmitter.Target = .ios
    ) throws -> String {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Search Results",
            description: "",
            platform: target == .macos ? .macos : .ios,
            steps: [.init(id: "step-1", instruction: "Search", expected: "Found")],
            testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
        )
        let source = try XCUITestEmitter(target: target)
            .generate(test.answeringSystemDialogs(answeringPrompts)).source
        // Every helper it carries is called, so a target's dead-code rule finds none.
        XCTAssertEqual(source.unreferencedSwiftHelpers, [], source)
        return source
    }

    /// The lifecycle overrides, inside a bare class, and the extension the helpers are pasted into,
    /// as generated.
    private func helpers(of source: String) throws -> String {
        let end = try XCTUnwrap(source.range(of: "    @MainActor func test"), source)
        let start = source.range(of: "    @MainActor override func ")?.lowerBound ?? end.lowerBound
        let helpers = try XCTUnwrap(source.range(of: "\nprivate extension "), source)
        return "import XCTest\n\nfinal class Helpers {\n" + source[start ..< end.lowerBound] + "}\n"
            + source[helpers.lowerBound...]
    }

    private func assertLintClean(
        _ helpers: String,
        configuration text: String = configuration,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        guard let swiftlint = CompileVerification.commandPath("swiftlint") else {
            throw XCTSkip("swiftlint not installed — skipping the generated-helper lint check.")
        }
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let source = scratch.url.appending(path: "Helpers.swift")
        let configuration = scratch.url.appending(path: "strict.yml")
        try helpers.write(to: source, atomically: true, encoding: .utf8)
        try text.write(to: configuration, atomically: true, encoding: .utf8)
        let result = CompileVerification.run(
            swiftlint,
            ["lint", "--strict", "--quiet", "--no-cache", "--config", configuration.path, source.path]
        )
        XCTAssertEqual(result.exitCode, 0, "\(result.output)\n\(helpers)", file: file, line: line)
    }

    func testPastedHelpersPassAStrictConfiguration() throws {
        let source = try generated([
            .init(id: "op-1", tool: "tap_element", arguments: ["id": "search.field"]),
            .init(id: "op-2", tool: "set_text", arguments: ["id": "search.query", "value": "milk"]),
            .init(id: "op-3", tool: "scroll_to_element", arguments: ["id": "result.row", "direction": "down"]),
            .init(id: "op-4", tool: "assert_visible", arguments: ["label": "Results"]),
            .init(id: "op-5", tool: "dismiss_keyboard", arguments: ["method": "return"]),
            .init(id: "op-6", tool: "assert_selected", arguments: ["id": "tab.home", "expected": "true"]),
            .init(id: "op-6b", tool: "assert_enabled", arguments: ["id": "tab.home", "expected": "false"]),
            .init(id: "op-7", tool: "assert_not_visible", arguments: ["id": "spinner"]),
            .init(id: "op-8", tool: "press_back", arguments: [:]),
            .init(id: "op-8b", tool: "assert_selected_count", arguments: ["parent_id": "tab.bar", "expected": "1"]),
            .init(
                id: "op-9",
                tool: "swipe_in_direction",
                arguments: ["direction": "up", "element_id": "result.list", "distance": "250", "duration_ms": "1500"]
            )
        ])
        let helpers = try helpers(of: source)
        for name in [
            "scrollToElement", "textInput", "dismissKeyboard", "requireSingleMatch", "waitForSelection",
            "waitForSelectedCount", "waitForEnabled", "waitForVisibility"
        ] {
            XCTAssertTrue(helpers.contains("func \(name)("), "\(name) missing:\n\(helpers)")
        }
        try assertLintClean(helpers)
    }

    /// The helpers optional steps call, and with `codeStyle` the steps themselves.
    func testOptionalStepsPassAStrictConfiguration() throws {
        let operations = OptionalStepCodegenTests.operations(.ios)
        let helpers = try helpers(of: generated(operations))
        for name in ["optionalStep", "hasSingleMatch", "distinctMatches", "isOnScreen"] {
            XCTAssertTrue(helpers.contains("func \(name)("), "\(name) missing:\n\(helpers)")
        }
        try assertLintClean(helpers)
        let style = StudioTestContext.CodeStyle(maxLineLength: 100, explicitTypes: true, maxBodyLines: 40)
        for target in [XCUITestEmitter.Target.ios, .macos] {
            // A Mac has no back gesture, and its app is relaunched by the same steps.
            let steps = operations.filter { target == .ios || $0.tool != "press_back" }
            try assertLintClean(generated(steps, context: .init(codeStyle: style), target: target))
        }
    }

    /// The helpers a Mac test pastes in place of the touch ones.
    func testPastedMacHelpersPassAStrictConfiguration() throws {
        let source = try generated([
            .init(id: "op-1", tool: "set_text", arguments: ["id": "search.query", "value": "milk"]),
            .init(id: "op-2", tool: "assert_visible", arguments: ["label": "Results"]),
            .init(id: "op-3", tool: "assert_selected", arguments: ["id": "tab.home", "expected": "true"]),
            .init(id: "op-4", tool: "assert_enabled", arguments: ["id": "tab.home", "expected": "false"]),
            .init(id: "op-5", tool: "assert_not_visible", arguments: ["id": "spinner"])
        ], target: .macos)
        let helpers = try helpers(of: source)
        for text in ["func waitForVisibility(", "CGGetDisplaysWithPoint(", #"typeKey("a", modifierFlags: .command)"#] {
            XCTAssertTrue(helpers.contains(text), "\(text) missing:\n\(helpers)")
        }
        try assertLintClean(helpers)
    }

    /// The prompt-answering helpers, with the waits pasted and with the shared library's waits.
    func testPromptAnsweringHelpersPassAStrictConfiguration() throws {
        let operations: [StudioToolOperation] = [
            .init(id: "op-1", tool: "tap_element", arguments: ["id": "sign_in.submit"]),
            .init(id: "op-2", tool: "assert_visible", arguments: ["id": "home.title"]),
            .init(id: "op-3", tool: "assert_not_visible", arguments: ["id": "sign_in.submit"])
        ]
        for context in [nil, StudioTestContext(useTestCommons: true)] {
            let helpers = try helpers(of: generated(operations, answeringPrompts: true, context: context))
            XCTAssertTrue(helpers.contains("func answerSystemPasswordPrompt("), helpers)
            try assertLintClean(helpers)
        }
    }

    /// With `codeStyle` set, the whole generated file, test body included, passes the same configuration
    /// and the type body length rule a strictly linted target applies.
    func testAStyledTestPassesAStrictConfigurationWhole() throws {
        let style = StudioTestContext.CodeStyle(maxLineLength: 100, explicitTypes: true)
        let operations: [StudioToolOperation] = [
            .init(id: "op-1", tool: "tap_element", arguments: ["id": "search.field"]),
            .init(id: "op-2", tool: "set_text", arguments: ["id": "search.query", "value": "milk"]),
            .init(id: "op-3", tool: "scroll_to_element", arguments: ["id": "result.row", "direction": "down"]),
            .init(id: "op-4", tool: "assert_visible", arguments: ["label": "Results"]),
            .init(id: "op-5", tool: "dismiss_keyboard", arguments: ["method": "return"]),
            .init(id: "op-6", tool: "assert_selected", arguments: ["id": "tab.home", "expected": "true"]),
            .init(id: "op-7", tool: "tap_element", arguments: ["id": "result.row", "index": "1"]),
            .init(id: "op-8", tool: "press_back", arguments: [:]),
            .init(
                id: "op-9",
                tool: "swipe_in_direction",
                arguments: ["direction": "up", "element_id": "result.list", "distance": "250", "duration_ms": "1500"]
            )
        ]
        let whole = Self.configuration.replacingOccurrences(
            of: "disabled_rules:\n  - type_body_length\n  - file_length\n",
            with: "disabled_rules:\n  - file_length\n"
        ) + "type_body_length:\n  warning: 150\n  error: 200\n"
        for shared in [false, true] {
            let context = StudioTestContext(useTestCommons: shared, codeStyle: style)
            let source = try generated(operations, answeringPrompts: true, context: context)
            XCTAssertTrue(source.contains("let searchField: XCUIElement = "), source)
            try assertLintClean(source, configuration: whole)
            // The shared library is not on the compile check's path.
            if !shared {
                try CompileVerification.verifySwiftCompiles(source)
            }
        }
    }

    /// A flow too long for `function_body_length` splits into step functions the rule accepts.
    func testALongFlowSplitIntoStepFunctionsPassesTheBodyLengthRule() throws {
        let style = StudioTestContext.CodeStyle(maxLineLength: 100, explicitTypes: true, maxBodyLines: 40)
        let operations = (0 ..< 12).flatMap { index -> [StudioToolOperation] in
            [
                .init(id: "step-\(2 * index)", tool: "tap_element", arguments: ["id": "list.row\(index)"]),
                .init(
                    id: "step-\(2 * index + 1)",
                    tool: "set_text",
                    arguments: ["id": "form.note\(index)", "value": "x"]
                )
            ]
        }
        let source = try generated(operations, context: StudioTestContext(codeStyle: style))
        XCTAssertTrue(source.contains("try steps2()"), source)
        try assertLintClean(source, configuration: Self.configuration)
        try CompileVerification.verifySwiftCompiles(source)
    }

    /// A relaunch helper's launch configuration too long for a line wraps one entry per line.
    func testALongRelaunchConfigurationWrapsItsEntries() throws {
        let context = StudioTestContext(
            relaunchHelper: "relaunchApplication(arguments: [{{arguments}}], environment: [{{environment}}])",
            codeStyle: .init(maxLineLength: 100, explicitTypes: true)
        )
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Relaunch",
            description: "",
            platform: .ios,
            steps: [],
            requirements: StudioTestRequirements(
                launchArguments: ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-UITestMode", "enabled"],
                launchEnvironment: [
                    "APP_MOCK_SERVER_URL": "http://127.0.0.1:8080", "APP_RESET_STATE": "1", "APP_UI_TEST_MODE": "on"
                ]
            ),
            testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "1", tool: "relaunch_application", arguments: [:]),
                .init(id: "2", tool: "assert_visible", arguments: ["id": "home.title"])
            ])
        )
        let source = try XCUITestEmitter().generate(test).source

        XCTAssertTrue(source.contains("""
                app.launchArguments = [
                    "-AppleLanguages",
        """), source)
        XCTAssertTrue(source.contains("""
                    environment: [
                        "APP_MOCK_SERVER_URL": "http://127.0.0.1:8080",
                        "APP_RESET_STATE": "1",
                        "APP_UI_TEST_MODE": "on"
                    ]
                )
        """), source)
        let whole = Self.configuration.replacingOccurrences(
            of: "disabled_rules:\n  - type_body_length\n  - file_length\n", with: "disabled_rules:\n  - file_length\n"
        )
        try assertLintClean(source, configuration: whole)
        let helper = """

        extension XCTestCase {
            @MainActor func relaunchApplication(arguments _: [String], environment _: [String: String]) {}
        }
        """
        try CompileVerification.verifySwiftCompiles(source + helper)
    }

    /// A long `+=` of a literal wraps its entries as an assignment's does.
    func testALongAppendedLiteralWrapsItsEntries() throws {
        var test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Pinned Language",
            description: "",
            platform: .ios,
            steps: [],
            testContext: StudioTestContext(codeStyle: .init(maxLineLength: 100, explicitTypes: true)),
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "1", tool: "assert_visible", arguments: ["id": "home.title"])
            ])
        )
        test.extensionCode = StudioExtensionCode(setUp: [
            #"app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-FixtureMode", "on"]"#
        ])
        let source = try XCUITestEmitter().generate(test).source

        XCTAssertTrue(source.contains("""
                app.launchArguments += [
                    "-AppleLanguages",
        """), source)
        let whole = Self.configuration.replacingOccurrences(
            of: "disabled_rules:\n  - type_body_length\n  - file_length\n", with: "disabled_rules:\n  - file_length\n"
        )
        try assertLintClean(source, configuration: whole)
        try CompileVerification.verifySwiftCompiles(source)
    }
}
