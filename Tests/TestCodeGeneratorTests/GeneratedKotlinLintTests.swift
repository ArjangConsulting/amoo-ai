import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import TestCommons
import XCTest

/// Generated Kotlin passes ktlint in its `ktlint_official` style as generated, without `--format`:
/// the pinned ktlint from `Tooling/ktlint/resolve.sh`, with the `.editorconfig` Android projects
/// commonly use (`Tooling/ktlint/editorconfig`: 120 columns, `function-naming` off). Both toolkits,
/// standalone and with the shared helper library, and a harness context with long mapped tags and a
/// launch wrapper, and the standalone and shared-library output compiles with `kotlinc`. Skips when
/// ktlint cannot be resolved (no Java, or no network on first use).
final class GeneratedKotlinLintTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func ktlint() throws -> String {
        let resolver = Self.repository.appendingPathComponent("Tooling/ktlint/resolve.sh")
        let result = CompileVerification.run(resolver.path, [])
        let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.exitCode == 0, !path.isEmpty else {
            throw XCTSkip("ktlint could not be resolved (no Java, or no network on first use).")
        }
        return path
    }

    private static let operations: [StudioToolOperation] = [
        ("tap_element", ["id": "search.button"]),
        ("set_text", ["id": "search.field", "value": "milk"]),
        ("dismiss_keyboard", ["method": "return"]),
        ("scroll_to_element", ["id": "result.row", "direction": "down"]),
        ("assert_visible", ["label": "Results"]),
        ("assert_text", ["id": "result.title", "expected": "Milk"]),
        ("assert_not_visible", ["id": "spinner"]),
        ("tap_element", ["id": "result.row", "index": "1"]),
        ("swipe_in_direction", ["direction": "left", "element_id": "card"]),
        ("swipe_in_direction", ["direction": "up", "element_id": "list", "distance": "250", "duration_ms": "1500"]),
        ("swipe_in_direction", ["direction": "down", "distance": "200"]),
        ("swipe_in_direction", ["direction": "down", "element_id": "list", "distance_fraction": "0.7"]),
        ("drag", ["id": "card", "to_id": "column.done"]),
        ("pinch", ["id": "map", "scale": "0.5"]),
        ("scroll", ["direction": "down"]),
        ("assert_selected", ["id": "tab.home", "expected": "true"]),
        ("assert_checked", ["id": "toggle", "expected": "false"]),
        ("assert_state_description", ["id": "toggle", "expected": "On"]),
        ("assert_enabled", ["id": "submit", "expected": "false"]),
        ("set_text", ["label": "Email", "value": "user@example.com"]),
        ("wait_for_element", ["contains_text": "Welcome back to the example application home screen"]),
        ("dismiss_keyboard", [:]),
        // Selectors whose matchers join with `and` / `or`, long enough that the grouped expression wraps.
        ("assert_visible", ["id": "result.title", "label": "A fairly long expected value for the title text"]),
        ("tap_element", ["id": "result.row", "label": "Another rather long label value for a row", "index": "0"]),
        ("tap_element", ["contains_text": "Welcome back", "parent_id": "result.row", "label": "Some longer label"]),
        ("assert_checked", ["id": "settings.notifications.marketing.toggle", "expected": "false"]),
        ("press_back", [:]),
        ("press_home", [:]),
        ("activate_application", [:])
    ].enumerated().map { index, step in
        StudioToolOperation(id: "op-\(index + 1)", tool: step.0, arguments: step.1)
    }

    private static let harness = StudioTestContext(
        imports: ["com.example.app.AppId", "com.example.support.AppUiTest"],
        baseClass: "AppUiTest",
        selectorExpressions: [
            "search.button": "AppId.searchToolbarPrimaryActionButton",
            "search.field": "AppId.searchToolbarQueryInputField",
            "result.row": "AppId.searchResultsListPrimaryRowContainer",
            "result.title": "AppId.searchResultsListPrimaryRowTitleText",
            "spinner": "AppId.searchResultsLoadingSpinnerIndicator"
        ],
        harnessOwnsApp: true,
        kotlinPackage: "com.example.app.generated",
        classAnnotations: ["@MockedUiTest"],
        launchWrapper: "launchApp(extras = mapOf({{extras}}))"
    )

    /// A limit the operations pass, so the test method calls step functions, and above the longest
    /// single step (a wait and a tap answering system dialogs), which no split can shorten.
    private static let split = StudioTestContext(codeStyle: .init(maxBodyLines: 40))

    /// Launch wrappers whose block gives the body a scope (a `this` object), and none, declared after the test so
    /// it compiles on its own.
    private struct Wrapper {
        let context: StudioTestContext
        let stub: String
        let declaration: String
    }

    private static let wrappers: [Wrapper] = [
        Wrapper(
            context: StudioTestContext(
                launchWrapper: "launchApp(extras = mapOf({{extras}}))",
                launchWrapperScope: "LaunchedApp",
                codeStyle: .init(maxBodyLines: 40)
            ),
            stub: """
            class LaunchedApp

            fun launchApp(extras: Map<String, String>, body: LaunchedApp.() -> Unit) = LaunchedApp().body()
            """,
            declaration: "    private fun LaunchedApp.steps2() {"
        ),
        Wrapper(
            context: StudioTestContext(
                launchWrapper: "launchPlain(extras = mapOf({{extras}}))",
                launchWrapperScope: "none",
                codeStyle: .init(maxBodyLines: 40)
            ),
            stub: "fun launchPlain(extras: Map<String, String>, body: () -> Unit) = body()",
            declaration: "    private fun steps2() {"
        )
    ]

    /// The test method and step functions longer than `limit` as detekt's `LongMethod` counts: from the annotation
    /// or signature to the closing brace, without blank or comment lines.
    private static func longMethods(_ source: String, limit: Int) -> [String] {
        let lines = source.components(separatedBy: "\n")
        return lines.indices.compactMap { start -> String? in
            let line = lines[start]
            guard line.hasPrefix("    fun test") || line.contains("steps") && line.hasPrefix("    private fun "),
                  let end = lines[start...].firstIndex(of: "    }") else { return nil }
            let first = start > 0 && lines[start - 1].hasPrefix("    @") ? start - 1 : start
            let counted = lines[first ... end].filter { line in
                let text = line.trimmingCharacters(in: .whitespaces)
                return !text.isEmpty && !text.hasPrefix("//") && !text.hasPrefix("*") && !text.hasPrefix("/*")
            }.count
            return counted > limit ? "\(line.trimmingCharacters(in: .whitespaces)) \(counted)" : nil
        }
    }

    private func test(
        context: StudioTestContext?,
        answeringDialogs: Bool,
        operations: [StudioToolOperation] = operations
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Search Results",
            description: "",
            platform: .android,
            steps: [.init(id: "step-1", instruction: "Search", expected: "Found")],
            requirements: StudioTestRequirements(launchEnvironment: [
                "FEATURE_FLAG_A": "x",
                "FEATURE_FLAG_B": "1",
                "UI_TEST_MOCK_SERVER_URL": "http://api.example.test:8080",
                "UI_TEST_PROFILE": "clean"
            ]),
            testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
        ).answeringSystemDialogs(answeringDialogs)
    }

    private func findings(_ result: StudioTestExportResult, ktlint: String) throws -> String {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try result.source.write(to: scratch.url.appending(path: result.fileName), atomically: true, encoding: .utf8)
        try FileManager.default.copyItem(
            at: Self.repository.appendingPathComponent("Tooling/ktlint/editorconfig"),
            to: scratch.url.appending(path: ".editorconfig")
        )
        let run = CompileVerification.run(ktlint, ["--relative", scratch.url.appending(path: result.fileName).path])
        return run.exitCode == 0 ? "" : run.output
    }

    func testGeneratedKotlinPassesKtlintWithoutFormatting() throws {
        let ktlint = try ktlint()
        let contexts: [(String, StudioTestContext?)] = [
            ("standalone", nil),
            ("shared library", StudioTestContext(useTestCommons: true)),
            ("harness", Self.harness),
            ("split into step functions", Self.split)
        ]
        for (name, context) in contexts {
            for answeringDialogs in [false, true] {
                let test = test(context: context, answeringDialogs: answeringDialogs)
                for (toolkit, result) in try [
                    ("Espresso", EspressoEmitter().generate(test)),
                    ("Compose", ComposeEspressoEmitter().generate(test))
                ] {
                    XCTAssertEqual(
                        result.source.unreferencedKotlinHelpers,
                        [],
                        "\(toolkit), \(name):\n\(result.source)"
                    )
                    if context == Self.split {
                        XCTAssertTrue(result.source.contains("    private fun steps2() {"), result.source)
                        XCTAssertEqual(Self.longMethods(result.source, limit: 40), [], result.source)
                        XCTAssertFalse(result.source.contains("amoo-step"), result.source)
                    }
                    let output = try findings(result, ktlint: ktlint)
                    XCTAssertEqual(output, "", "\(toolkit), \(name), dialogs \(answeringDialogs):\n\(result.source)")
                }
            }
        }
    }

    /// Every step in an optional step's block passes ktlint and compiles too, at both line limits.
    func testOptionalStepsPassKtlintAndCompile() throws {
        let ktlint = try ktlint()
        let operations = Self.operations.map { $0.markingOptional(true) }
        let contexts: [(String, StudioTestContext?)] = [
            ("standalone", nil),
            ("shared library", StudioTestContext(useTestCommons: true)),
            ("narrow", StudioTestContext(codeStyle: .init(maxLineLength: 80, maxBodyLines: 40)))
        ]
        for (name, context) in contexts {
            let test = test(context: context, answeringDialogs: true, operations: operations)
            for result in try [EspressoEmitter().generate(test), ComposeEspressoEmitter().generate(test)] {
                XCTAssertEqual(result.source.unreferencedKotlinHelpers, [], "\(name):\n\(result.source)")
                // ktlint's configuration allows 120 columns and joins what a narrower limit wraps.
                if context?.codeStyle == nil {
                    XCTAssertEqual(try findings(result, ktlint: ktlint), "", "\(name):\n\(result.source)")
                }
                try CompileVerification.verifyKotlinCompiles(result.source)
            }
        }
    }

    /// Under a launch wrapper whose scope the context names, a long test splits into functions on
    /// that type, which pass ktlint and compile; with the scope unknown it stays whole.
    func testATestUnderALaunchWrapperSplitsOnTheNamedScope() throws {
        let ktlint = try ktlint()
        for wrapper in Self.wrappers {
            for result in try [
                EspressoEmitter().generate(test(context: wrapper.context, answeringDialogs: false)),
                ComposeEspressoEmitter().generate(test(context: wrapper.context, answeringDialogs: false))
            ] {
                XCTAssertTrue(result.source.contains(wrapper.declaration), result.source)
                XCTAssertEqual(Self.longMethods(result.source, limit: 40), [], result.source)
                XCTAssertEqual(try findings(result, ktlint: ktlint), "", result.source)
                try CompileVerification.verifyKotlinCompiles(result.source + "\n" + wrapper.stub + "\n")
            }
        }
        let unknown = test(
            context: StudioTestContext(launchWrapper: "launchApp", codeStyle: .init(maxBodyLines: 40)),
            answeringDialogs: false
        )
        XCTAssertFalse(try ComposeEspressoEmitter().generate(unknown).source.contains("private fun steps"))
        XCTAssertNotNil(KotlinStepFunctions.wholeUnderWrapperWarning(for: unknown))
        XCTAssertNil(KotlinStepFunctions.wholeUnderWrapperWarning(for: test(
            context: Self.wrappers[0].context,
            answeringDialogs: false
        )))
    }

    /// A test whose steps alone would fit one function but not together with its launch wrapper and
    /// extras still moves them into a step function, so the test method stays within the limit too.
    func testTheLaunchWrapperCountsTowardTheTestMethod() throws {
        let context = StudioTestContext(
            launchWrapper: "launchPlain(extras = mapOf({{extras}}))",
            launchWrapperScope: "none",
            codeStyle: .init(maxLineLength: 120, maxBodyLines: 20)
        )
        let stub = "fun launchPlain(extras: Map<String, String>, body: () -> Unit) = body()"
        for count in 1 ... 18 {
            let taps = (0 ..< count).map { index in
                StudioToolOperation(id: "step-\(index)", tool: "tap_element", arguments: ["id": "row.item\(index)"])
            }
            var test = test(context: context, answeringDialogs: false)
            test = test.replacingToolOperations(taps)
            for result in try [EspressoEmitter().generate(test), ComposeEspressoEmitter().generate(test)] {
                XCTAssertEqual(Self.longMethods(result.source, limit: 20), [], "\(count) taps:\n\(result.source)")
                if count == 18 {
                    try CompileVerification.verifyKotlinCompiles(result.source + "\n" + stub + "\n")
                }
            }
        }
    }

    /// The selected-count steps, a count of zero and above, scoped and not, in both modes as wrapped.
    func testSelectedCountStepsPassKtlintWithoutFormatting() throws {
        let ktlint = try ktlint()
        let counts: [StudioToolOperation] = [
            .init(id: "c1", tool: "assert_selected_count", arguments: ["parent_id": "calendar.grid", "expected": "0"]),
            .init(
                id: "c2",
                tool: "assert_selected_count",
                arguments: ["parent_id": "calendar.grid", "contains_text": "Day", "expected": "0"]
            ),
            .init(id: "c3", tool: "assert_selected_count", arguments: ["label": "Tab", "expected": "0"])
        ]
        let above = StudioToolOperation(
            id: "c4", tool: "assert_selected_count", arguments: ["id": "day.cell", "expected": "2"]
        )
        func test(_ operations: [StudioToolOperation], context: StudioTestContext?) -> StudioAuthoredTest {
            StudioAuthoredTest(
                formatVersion: 1,
                name: "Selected Count",
                description: "",
                platform: .android,
                steps: [],
                testContext: context,
                compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
            )
        }
        for context in [nil, StudioTestContext(useTestCommons: true)] {
            for result in try [
                EspressoEmitter().generate(test(counts, context: context)),
                ComposeEspressoEmitter().generate(test(counts + [above], context: context))
            ] {
                XCTAssertEqual(result.source.unreferencedKotlinHelpers, [], result.source)
                XCTAssertEqual(try findings(result, ktlint: ktlint), "", result.source)
            }
        }
    }

    /// The same tests compile, wrapped as they are: a grouped `(a or b)` that wraps keeps no comma
    /// inside its parentheses. The harness context is left out, as it names the repository's own types.
    func testGeneratedKotlinCompilesAsWrapped() throws {
        for context in [nil, StudioTestContext(useTestCommons: true), Self.split] {
            for answeringDialogs in [false, true] {
                let test = test(context: context, answeringDialogs: answeringDialogs)
                try CompileVerification.verifyKotlinCompiles(EspressoEmitter().generate(test).source)
                try CompileVerification.verifyKotlinCompiles(ComposeEspressoEmitter().generate(test).source)
            }
        }
    }
}
