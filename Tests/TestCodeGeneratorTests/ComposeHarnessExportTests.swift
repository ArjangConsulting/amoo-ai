import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Compose exports that fit a repository's test target: only the imports they use, the recording's
/// launch environment, label matching on text or content description, and the harness's own hooks.
final class ComposeHarnessExportTests: XCTestCase {
    private func makeTest(
        requirements: StudioTestRequirements? = nil,
        context: StudioTestContext? = nil
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Search",
            description: "",
            platform: .android,
            steps: [.init(id: "step-1", instruction: "Search", expected: "Results")],
            requirements: requirements,
            testContext: context,
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: operations())
        )
    }

    private func operations() -> [StudioToolOperation] {
        [
            .init(id: "op-1", tool: "assert_visible", arguments: ["id": "home.search"]),
            .init(id: "op-2", tool: "tap_element", arguments: ["id": "home.search"]),
            .init(id: "op-3", tool: "tap_element", arguments: ["label": "Practice"])
        ]
    }

    func testStandaloneExportImportsOnlyWhatItUsesAndCarriesTheLaunchEnvironment() throws {
        let test = makeTest(requirements: StudioTestRequirements(launchEnvironment: ["UI_TEST_PROFILE": "clean-home"]))
        let source = try ComposeEspressoEmitter().generate(test).source
        XCTAssertFalse(source.contains("androidx.test.espresso"), "unused Espresso imports break Compose-only targets")
        XCTAssertFalse(source.contains("import androidx.compose.ui.test.swipeUp"))
        XCTAssertTrue(source.contains(#"launchIntent.putExtra("UI_TEST_PROFILE", "clean-home")"#), source)
        XCTAssertTrue(source.contains(#"(hasText("Practice") or hasContentDescription("Practice"))"#), source)
        let waits = source.components(separatedBy: #"{ anyTaggedNode(hasTestTag("home.search")) }"#).count - 1
        XCTAssertEqual(waits, 1, "the tap right after the assertion needs no second wait")
    }

    func testAHarnessContextSuppliesPackageAnnotationsRuleAndLauncher() throws {
        let test = makeTest(context: StudioTestContext(
            imports: ["com.example.support.AppUiTest"],
            baseClass: "AppUiTest()",
            harnessOwnsApp: true,
            kotlinPackage: "com.example.generated",
            classAnnotations: ["@MockedUiTest"],
            launchWrapper: "launchApp"
        ))
        let source = try ComposeEspressoEmitter().generate(test).source
        XCTAssertTrue(source.hasPrefix("package com.example.generated\n\n"), source)
        XCTAssertTrue(source.contains("@MockedUiTest\nclass "), source)
        XCTAssertFalse(source.contains("RunWith"), "the base class's runner is inherited")
        let imports = source.split(separator: "\n").filter { $0.hasPrefix("import ") }
        XCTAssertEqual(imports, imports.sorted(), "context imports sort into the block")
        XCTAssertTrue(source.contains("import com.example.support.AppUiTest\nimport org.junit."), source)
        XCTAssertTrue(source.contains(": AppUiTest() {\n"), source)
        XCTAssertFalse(source.contains("val composeTestRule"), source)
        XCTAssertFalse(source.contains("createEmptyComposeRule"), "the base class owns the rule")
        XCTAssertTrue(source.contains("        launchApp {\n"), source)
        XCTAssertFalse(source.contains("ActivityScenario"))
    }

    /// A wrapper with `{{extras}}` receives the launch environment; a plain name cannot, and the
    /// keys it leaves out are reported instead of dropped without a word.
    func testALaunchWrapperWithExtrasReceivesTheLaunchEnvironmentInBothEmitters() throws {
        let requirements = StudioTestRequirements(launchEnvironment: ["UI_TEST_PROFILE": "clean-home", "A_FLAG": "1"])
        let withExtras = makeTest(
            requirements: requirements,
            context: StudioTestContext(launchWrapper: "launchApp(extras = mapOf({{extras}}))")
        )
        let call = #"        launchApp(extras = mapOf("A_FLAG" to "1", "UI_TEST_PROFILE" to "clean-home")) {"#
        for source in try [
            ComposeEspressoEmitter().generate(withExtras).source, EspressoEmitter().generate(withExtras).source
        ] {
            XCTAssertTrue(source.contains(call + "\n"), source)
            XCTAssertFalse(source.contains("launchIntent.putExtra"), source)
        }
        XCTAssertEqual(LaunchPlacement.unplacedEnvironmentKeys(in: withExtras), [])

        let plain = makeTest(requirements: requirements, context: StudioTestContext(launchWrapper: "launchApp"))
        XCTAssertTrue(try EspressoEmitter().generate(plain).source.contains("        launchApp {\n"))
        XCTAssertEqual(LaunchPlacement.unplacedEnvironmentKeys(in: plain), ["A_FLAG", "UI_TEST_PROFILE"])
    }

    /// Kotlin reads `"$name"` as a string template, so recorded text with a `$` is escaped.
    func testADollarSignInRecordedTextStaysLiteralInKotlin() throws {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Price",
            description: "",
            platform: .android,
            steps: [],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: [
                .init(id: "op-1", tool: "assert_visible", arguments: ["label": "$total ${due}"])
            ])
        )
        for source in try [ComposeEspressoEmitter().generate(test).source, EspressoEmitter().generate(test).source] {
            XCTAssertTrue(source.contains(#""\$total \${due}""#), source)
            XCTAssertFalse(source.contains(#""$total"#), source)
        }
    }

    func testTheViewsEmitterAlsoCarriesTheLaunchEnvironment() throws {
        let test = makeTest(requirements: StudioTestRequirements(launchEnvironment: ["UI_TEST_PROFILE": "clean-home"]))
        let source = try EspressoEmitter().generate(test).source
        XCTAssertTrue(source.contains(#"launchIntent.putExtra("UI_TEST_PROFILE", "clean-home")"#), source)
    }
}
