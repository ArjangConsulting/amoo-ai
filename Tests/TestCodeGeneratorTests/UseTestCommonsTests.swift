// swiftlint:disable multiline_arguments
import AmooCore
import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `useTestCommons` opts a generated test into the shared helper library without listing the library's
/// `.*` import, which common Kotlin lint rules reject: each helper is imported by name.
final class UseTestCommonsTests: XCTestCase {
    private static let operations: [StudioToolOperation] = [
        .init(id: "op-1", tool: "tap_element", arguments: ["id": "sign_in.submit"]),
        .init(id: "op-2", tool: "set_text", arguments: ["id": "email", "value": "user@example.com"]),
        .init(id: "op-3", tool: "assert_visible", arguments: ["id": "home.title"]),
        .init(id: "op-4", tool: "assert_selected", arguments: ["id": "tab.home", "expected": "true"]),
        .init(id: "op-5", tool: "assert_not_visible", arguments: ["id": "spinner"]),
        .init(id: "op-6", tool: "scroll", arguments: ["direction": "up"]),
        .init(id: "op-7", tool: "press_back", arguments: [:])
    ]

    private func makeTest(_ platform: Platform, context: StudioTestContext) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1, name: "Sign In", description: "", platform: platform,
            steps: [.init(id: "step-1", instruction: "Sign in", expected: "Home")],
            testContext: context,
            compiledPlan: .init(compiler: "session-compiler", compilerVersion: "1", toolOperations: Self.operations)
        )
    }

    private let flag = StudioTestContext(useTestCommons: true)

    func testComposeImportsEachHelperByNameAndCompiles() throws {
        let source = try ComposeEspressoEmitter().generate(makeTest(.android, context: flag)).source
        let marked = try ComposeEspressoEmitter()
            .generate(makeTest(
                .android,
                context: StudioTestContext(imports: [ComposeEspressoEmitter.sharedHelpersImport])
            ))
            .source

        XCTAssertFalse(source.contains(".*"), source)
        XCTAssertTrue(source.contains("import io.github.maniramezan.testcommons.compose.scrollByViewport"), source)
        XCTAssertEqual(
            source,
            marked.replacingOccurrences(of: "import \(ComposeEspressoEmitter.sharedHelpersImport)\n", with: ""),
            "the flag is the marker without its import line"
        )
        try CompileVerification.verifyKotlinCompiles(source)
    }

    func testViewsImportsOnlyWhatItUsesSortedAndCompiles() throws {
        let source = try EspressoEmitter().generate(makeTest(.android, context: flag)).source
        let imports = source.components(separatedBy: "\n").filter { $0.hasPrefix("import ") }

        XCTAssertFalse(source.contains(".*"), source)
        XCTAssertTrue(imports.contains("import io.github.maniramezan.testcommons.device.waitUntilDisplayed"), source)
        XCTAssertTrue(imports.contains("import androidx.test.espresso.action.ViewActions.swipeDown"), source)
        XCTAssertFalse(imports.contains("import androidx.test.espresso.action.ViewActions.swipeLeft"), source)
        XCTAssertEqual(
            imports,
            KotlinSourceFinishing.sortedImports(imports.joined(separator: "\n"))
                .components(separatedBy: "\n")
        )
        XCTAssertFalse(source.contains(" {\n\n"), "no blank line opens the class or the test")
        try CompileVerification.verifyKotlinCompiles(source)
    }

    func testAMarkerOptInKeepsTodaysViewsOutput() throws {
        let marked = StudioTestContext(imports: [EspressoEmitter.sharedHelpersImport])
        let source = try EspressoEmitter().generate(makeTest(.android, context: marked)).source
        let shared = try EspressoEmitter(useTestCommons: true)
            .generate(makeTest(.android, context: StudioTestContext(imports: [EspressoEmitter.sharedHelpersImport])))
            .source
        XCTAssertEqual(source, shared)
        XCTAssertTrue(source.contains("import io.github.maniramezan.testcommons.device.*"), source)
    }

    func testXCUITestImportsTheLibraryAndDelegatesItsWaits() throws {
        let source = try XCUITestEmitter().generate(makeTest(.ios, context: flag)).source
        XCTAssertTrue(source.hasPrefix("import TestCommonsXCUI\n"), source)
        XCTAssertTrue(source.contains("TestCommonsXCUI.waitForExistence("), source)
    }

    func testTheFlagIsEncodedOnlyWhenSet() throws {
        let encoded = try String(bytes: JSONEncoder().encode(StudioTestContext()), encoding: .utf8) ?? ""
        XCTAssertFalse(encoded.contains("useTestCommons"), encoded)
        let decoded = try JSONDecoder().decode(StudioTestContext.self, from: Data(#"{"useTestCommons": true}"#.utf8))
        XCTAssertTrue(decoded.useTestCommons)
    }
}

// swiftlint:enable multiline_arguments
