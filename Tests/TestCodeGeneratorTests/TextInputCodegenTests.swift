import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `set_text` resolves its field the way the live tool does, in every emitter: among several matches
/// with no recorded pick, the one text input is the target. A SwiftUI search bar's magnifier image
/// carries the field's id.
final class TextInputCodegenTests: XCTestCase {
    private func source(_ arguments: [String: String], context: StudioTestContext? = nil) throws -> String {
        var values = arguments
        values["value"] = "milk"
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Search",
            description: "",
            platform: .ios,
            steps: [],
            testContext: context,
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: "set_text", arguments: values)]
            )
        )
        return try XCUITestEmitter().generate(test).source
    }

    func testALoneIdCountsItsMatchesAndTakesTheOneInput() throws {
        let source = try source(["id": "search.field"])
        XCTAssertTrue(source.contains(
            #"= textInput(app.descendants(matching: .any).matching(identifier: "search.field"), timeout: 5.0)"#
        ), source)
        XCTAssertTrue(source.contains("func textInput(\n        _ query: XCUIElementQuery,"), source)
        XCTAssertTrue(
            source.contains("XCUIElement.ElementType.textField, .secureTextField, .searchField, .textView"),
            source
        )
    }

    func testAMappedIdBypassesTheSingleElementTemplate() throws {
        let context = StudioTestContext(
            selectorExpressions: ["search.field": "AppID.searchField"],
            idLookupTemplate: "app.element(id: {{id}})"
        )
        let source = try source(["id": "search.field"], context: context)
        XCTAssertTrue(source.contains(
            "textInput(app.descendants(matching: .any).matching(identifier: AppID.searchField), timeout: 5.0)"
        ), source)
    }

    func testLabelAndScopedSelectorsDropTheirNarrowingAndTheSeparateCheck() throws {
        let label = try source(["label": "Password"])
        let labelQuery = #"app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Password"))"#
        XCTAssertTrue(label.contains("textInput(\(labelQuery), timeout: 5.0)"), label)
        XCTAssertFalse(label.contains("requireSingleMatch("), label)

        let scoped = try source(["id": "field", "parent_id": "form"])
        XCTAssertTrue(
            scoped.contains(#".descendants(matching: .any).matching(identifier: "field"), timeout: 5.0)"#),
            scoped
        )
    }

    func testARecordedPickKeepsItsQuery() throws {
        let source = try source(["id": "search.field", "index": "1"])
        XCTAssertFalse(source.contains("textInput("), source)
        XCTAssertTrue(source.contains(#".matching(identifier: "search.field").element(boundBy: 1)"#), source)
    }

    /// A tap that resolved the field first already proved it unique, so typing reuses its variable.
    func testAFieldAnEarlierStepResolvedIsReused() throws {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Search",
            description: "",
            platform: .ios,
            steps: [],
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: [
                    .init(id: "op-1", tool: "tap_element", arguments: ["id": "email"]),
                    .init(id: "op-2", tool: "set_text", arguments: ["id": "email", "value": "a@example.com"])
                ]
            )
        )
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains(#"replaceText(in: email, with: "a@example.com")"#), source)
        XCTAssertFalse(source.contains("textInput("), source)
    }

    private func android(_ arguments: [String: String], compose: Bool, shared: Bool = false) throws -> String {
        var values = arguments
        values["value"] = "milk"
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Search",
            description: "",
            platform: .android,
            steps: [],
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: "set_text", arguments: values)]
            )
        )
        return compose
            ? try ComposeEspressoEmitter(useTestCommons: shared).generate(test).source
            : try EspressoEmitter(useTestCommons: shared).generate(test).source
    }

    func testEspressoTypesIntoTheOneEditTextAmongSeveralMatches() throws {
        for shared in [false, true] {
            let source = try android(["id": "search"], compose: false, shared: shared)
            XCTAssertTrue(source.contains("onView(textInput("), source)
            XCTAssertTrue(source.contains("private fun textInput(matcher: Matcher<View>): Matcher<View>"), source)
            XCTAssertTrue(source.contains("import android.widget.EditText"), source)
            XCTAssertTrue(source.contains("import org.hamcrest.Matchers.allOf"), source)
            try CompileVerification.verifyKotlinCompiles(source)
        }
        let picked = try android(["id": "search", "index": "1"], compose: false)
        XCTAssertFalse(picked.contains("textInput("), picked)
    }

    func testComposeTypesIntoTheOneNodeThatTakesText() throws {
        let source = try android(["id": "search"], compose: true)
        XCTAssertTrue(source.contains(#"textInputNode(hasTestTag("search")"#), source)
        XCTAssertTrue(source.contains("val inputs = matcher and hasSetTextAction()"), source)
        XCTAssertEqual(
            source.components(separatedBy: "import androidx.compose.ui.test.SemanticsMatcher\n").count,
            2
        )
        try CompileVerification.verifyKotlinCompiles(source)
    }

    /// KotlinTestCommons 0.4.0's `onTextInputNode` replaces the pasted helper, given the tree the
    /// pasted helper would have picked.
    func testComposeWithTheLibraryCallsItsTextInputNode() throws {
        let source = try android(["id": "search"], compose: true, shared: true)
        let call = #".onTextInputNode(hasTestTag("search"), "#
            + #"useUnmergedTree = inUnmergedTreeOnly(hasTestTag("search")))"#
        XCTAssertTrue(source.contains(call), source)
        XCTAssertTrue(source.contains("import io.github.maniramezan.testcommons.compose.onTextInputNode"), source)
        XCTAssertFalse(source.contains("private fun textInputNode("), source)
        XCTAssertFalse(source.contains("import androidx.compose.ui.test.hasSetTextAction"), source)
        try CompileVerification.verifyKotlinCompiles(source)
        let picked = try android(["id": "search", "first": "true"], compose: true)
        XCTAssertFalse(picked.contains("textInputNode("), picked)
    }

    func testTheHelperCompilesUnderSwift6() throws {
        let source = try source(["id": "search.field"])
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6, extraArguments: ["-warnings-as-errors"])
    }
}
