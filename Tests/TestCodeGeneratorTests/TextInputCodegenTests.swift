import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `set_text` resolves its field the way the live tool does: among several matches with no recorded
/// pick, the one text input is the target. A SwiftUI search bar's magnifier image carries the field's id.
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
        XCTAssertTrue(source.contains("private func textInput(_ query: XCUIElementQuery"), source)
        XCTAssertTrue(source.contains("[.textField, .secureTextField, .searchField, .textView]"), source)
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

    func testTheHelperCompilesUnderSwift6() throws {
        let source = try source(["id": "search.field"])
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6, extraArguments: ["-warnings-as-errors"])
    }
}
