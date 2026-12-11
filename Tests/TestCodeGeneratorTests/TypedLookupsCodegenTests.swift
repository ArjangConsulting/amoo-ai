import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `codeStyle.typedLookups` types a lookup only where the run proved the element's type, so a name
/// that says `Button` matches a query that checks it, and nothing the run did not see is typed.
final class TypedLookupsCodegenTests: XCTestCase {
    private func generate(
        _ operations: [StudioToolOperation],
        typed: Bool = true,
        mapped: [String: String] = [:],
        template: String? = nil,
        suffixes: [String: String] = [:]
    ) throws -> String {
        let context = StudioTestContext(
            selectorExpressions: mapped,
            idLookupTemplate: template,
            codeStyle: .init(explicitTypes: true, typedLookups: typed),
            elementNaming: .init(suffixes: suffixes)
        )
        return try XCUITestEmitter().generate(StudioAuthoredTest(
            formatVersion: 1,
            name: "Typed",
            description: "",
            platform: .ios,
            steps: [],
            testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
        )).source
    }

    private func step(_ tool: String, _ arguments: [String: String]) -> StudioToolOperation {
        StudioToolOperation(id: "op-\(arguments.count)", tool: tool, arguments: arguments)
    }

    func testTheExactToolkitTypeTypesTheLookup() throws {
        let source = try generate([
            step("tap_element", ["id": "save", "element_type": "button", "toolkit_type": "button"]),
            step(
                "set_text",
                ["id": "query", "value": "milk", "element_type": "textField", "toolkit_type": "searchField"]
            ),
            step("tap_element", ["id": "terms", "element_type": "button", "toolkit_type": "link"])
        ])
        XCTAssertTrue(source.contains(#"let saveButton: XCUIElement = app.buttons["save"]"#), source)
        XCTAssertTrue(source.contains(#"textInput(app.searchFields.matching(identifier: "query")"#), source)
        XCTAssertTrue(source.contains(#"app.links["terms"]"#), source)
        XCTAssertFalse(source.contains(#"descendants(matching: .any)["save"]"#), source)
        try CompileVerification.verifySwiftCompiles(source)
    }

    /// A typed lookup names its element by the type it checks, so a suffix the context maps for that
    /// type makes the name and the query agree.
    func testTheNameFollowsTheTypeTheQueryChecks() throws {
        let operations = [
            step("tap_element", ["id": "terms", "element_type": "button", "toolkit_type": "link"]),
            step(
                "set_text",
                ["id": "query", "value": "milk", "element_type": "textField", "toolkit_type": "searchField"]
            )
        ]
        let suffixes = ["link": "Link", "searchField": "SearchField", "textField": "TextField"]
        let typed = try generate(operations, suffixes: suffixes)
        XCTAssertTrue(typed.contains(#"let termsLink: XCUIElement = app.links["terms"]"#), typed)
        XCTAssertTrue(typed.contains("let querySearchField: XCUIElement = textInput(app.searchFields"), typed)
        let untyped = try generate(operations, typed: false, suffixes: suffixes)
        XCTAssertTrue(untyped.contains("let termsButton: XCUIElement = app.descendants(matching: .any)"), untyped)
        XCTAssertTrue(untyped.contains("let queryTextField: XCUIElement = textInput("), untyped)
    }

    func testAnAmooTypeTypesTheLookupOnlyWhereItIsOneToolkitType() throws {
        let source = try generate([
            step("assert_visible", ["id": "title", "element_type": "staticText"]),
            step("tap_element", ["id": "row", "element_type": "cell"]),
            step("tap_element", ["id": "save", "element_type": "button"]),
            step("set_text", ["id": "query", "value": "milk", "element_type": "textField"]),
            step("set_text", ["id": "note", "value": "x"])
        ])
        XCTAssertTrue(source.contains(#"app.staticTexts["title"]"#), source)
        XCTAssertTrue(source.contains(#"app.cells["row"]"#), source)
        XCTAssertTrue(source.contains(#"app.descendants(matching: .any)["save"]"#), source)
        XCTAssertTrue(source.contains(#"descendants(matching: .any).matching(identifier: "query")"#), source)
        XCTAssertTrue(source.contains(#"descendants(matching: .any).matching(identifier: "note")"#), source)
        try CompileVerification.verifySwiftCompiles(source)
    }

    func testOffByDefaultEvenWithARecordedType() throws {
        let source = try generate(
            [step("tap_element", ["id": "save", "element_type": "button", "toolkit_type": "button"])], typed: false
        )
        XCTAssertTrue(source.contains(#"app.descendants(matching: .any)["save"]"#), source)
        XCTAssertFalse(source.contains("app.buttons"), source)
    }

    func testScopedLabelledAndPickedLookupsAreTypedToo() throws {
        let source = try generate([
            step("tap_element", ["id": "delete", "parent_id": "row.1", "toolkit_type": "button"]),
            step("assert_visible", ["label": "Saved", "toolkit_type": "staticText"]),
            step("tap_element", ["id": "tab", "first": "true", "toolkit_type": "button"])
        ])
        XCTAssertTrue(source.contains(
            #"app.descendants(matching: .any)["row.1"].buttons.matching(identifier: "delete").element"#
        ), source)
        XCTAssertTrue(
            source.contains(#"app.staticTexts.matching(NSPredicate(format: "label == %@", "Saved"))"#),
            source
        )
        XCTAssertTrue(source.contains(#"app.buttons.matching(identifier: "tab").firstMatch"#), source)
        try CompileVerification.verifySwiftCompiles(source)
    }

    func testAMappedIdIsTypedAndATemplateTakesTheTypeWhereItAsksForIt() throws {
        let operations = [step("tap_element", ["id": "app.save", "toolkit_type": "button"])]
        let ids = ["app.save": "AppIDs.save"]
        let mapped = try generate(operations, mapped: ids)
        XCTAssertTrue(mapped.contains("app.buttons[AppIDs.save]"), mapped)
        let typeTemplate = "app.element(id: {{id}}, type: {{elementType}})"
        let asking = try generate(operations, mapped: ids, template: typeTemplate)
        XCTAssertTrue(asking.contains("app.element(id: AppIDs.save, type: .button)"), asking)
        let untypedTemplate = try generate(operations, typed: false, mapped: ids, template: typeTemplate)
        XCTAssertTrue(untypedTemplate.contains("app.element(id: AppIDs.save, type: .any)"), untypedTemplate)
        let fixed = try generate(operations, mapped: ids, template: "app.element(id: {{id}})")
        XCTAssertTrue(fixed.contains("app.element(id: AppIDs.save)"), fixed)
    }

    func testTheKeyDecodesAndAMisspellingIsRefused() throws {
        let style = try JSONDecoder().decode(
            StudioTestContext.CodeStyle.self, from: Data(#"{"typedLookups": true}"#.utf8)
        )
        XCTAssertTrue(style.typedLookups)
        XCTAssertThrowsError(try JSONDecoder().decode(
            StudioTestContext.CodeStyle.self, from: Data(#"{"typedLookup": true}"#.utf8)
        ))
        let encoded = try XCTUnwrap(String(bytes: JSONEncoder().encode(style), encoding: .utf8))
        XCTAssertEqual(encoded, #"{"typedLookups":true}"#)
    }
}
