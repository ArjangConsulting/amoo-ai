// swiftlint:disable multiline_arguments
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A generated XCUITest query with no recorded `first` / `index` names exactly one element, as the
/// live resolver requires, and fails where the flow would report `ambiguous_selector`.
final class XCUITestAmbiguityCodegenTests: XCTestCase {
    private func operation(_ tool: String, _ arguments: [String: String]) -> StudioToolOperation {
        .init(id: "op", tool: tool, arguments: arguments)
    }

    private func xcui(_ operations: [StudioToolOperation], context: StudioTestContext? = nil) throws -> String {
        try XCUITestEmitter().generate(StudioAuthoredTest(
            formatVersion: 1, name: "Ambiguity", description: "", platform: .ios,
            steps: [.init(id: "s", instruction: "Tap", expected: "Tapped")],
            testContext: context,
            compiledPlan: .init(compiler: "t", compilerVersion: "1", toolOperations: operations)
        )).source
    }

    /// The live resolver reports `ambiguous_selector` when an id with no pick matches more than once,
    /// scoped or combined, so the generated query must fail on duplicates too, not act on the first.
    func testAnIdentifierWithoutAPickNeverTakesTheFirstOfSeveralMatches() throws {
        let source = try xcui([
            operation("tap_element", ["id": "item.milk", "parent_id": "section.carousel"]),
            operation("assert_value", ["id": "item.milk", "label": "Milk", "value": "2"]),
            operation("assert_visible", ["id": "item.milk", "parent_id": "section.carousel"]),
            operation("wait_for_element", ["id": "item.milk", "contains_text": "Milk"]),
            operation("assert_text", ["id": "item.milk", "contains_text": "Milk", "value": "Milk"])
        ])
        XCTAssertFalse(source.contains(".firstMatch"), source)
        XCTAssertTrue(source.contains(#".matching(identifier: "item.milk").element"#), source)
        XCTAssertTrue(source.contains(#".matching(NSPredicate(format: "label == %@", "Milk")).element"#), source)
        XCTAssertTrue(source.contains(#".matching(NSPredicate(format: "label CONTAINS %@", "Milk")).element"#), source)
        try CompileVerification.verifySwiftCompiles(source)
    }

    func testAMappedScopedIdentifierWithoutAPickIsAlsoStrict() throws {
        let context = StudioTestContext(
            selectorExpressions: ["item.milk": "AppIDs.milk", "section.carousel": "AppIDs.carousel"],
            idLookupTemplate: "app.element(id: {{id}})"
        )
        let source = try xcui(
            [operation("tap_element", ["id": "item.milk", "parent_id": "section.carousel"])],
            context: context
        )
        XCTAssertTrue(
            source.contains(
                "app.element(id: AppIDs.carousel).descendants(matching: .any).matching(identifier: AppIDs.milk).element"
            ),
            source
        )
    }

    /// A label or text selector with no pick must name one element too. XCUITest cannot express the
    /// live resolver's collapse of a control and its own label text, so a generated check applies it.
    func testALabelOrTextSelectorWithoutAPickChecksForASingleMatch() throws {
        let source = try xcui([
            operation("tap_element", ["label": "Milk"]),
            operation("assert_text", ["contains_text": "Mil", "value": "Milk"]),
            operation("tap_element", ["label": "Milk"])
        ])
        let milk = #"app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Milk"))"#
        let check = "requireSingleMatch(\(milk), named: \"milk\", timeout: 5.0)"
        XCTAssertEqual(source.components(separatedBy: check).count, 3, source)
        XCTAssertTrue(source.contains(#"label CONTAINS %@", "Mil")), named: "#), source)
        XCTAssertTrue(source.contains("private func requireSingleMatch("), source)
        try CompileVerification.verifySwiftCompiles(source)
    }

    func testOnlyStepsThatNeedOneMatchCheckForIt() throws {
        let source = try xcui([
            operation("tap_element", ["label": "Milk", "first": "true"]),
            operation("tap_element", ["id": "item.milk", "label": "Milk"]),
            operation("wait_for_element", ["label": "Spinner"]),
            operation("assert_not_visible", ["label": "Spinner"])
        ])
        XCTAssertFalse(source.contains("requireSingleMatch("), source)
    }

    func testAScrollToALabelChecksForASingleMatchAfterScrolling() throws {
        let source = try xcui([operation("scroll_to_element", ["label": "Milk"])])
        let scroll = try XCTUnwrap(source.range(of: "scrollToElement(milk"), source)
        let check = try XCTUnwrap(source.range(of: "requireSingleMatch(app"), source)
        XCTAssertLessThan(scroll.lowerBound, check.lowerBound)
    }

    func testARecordedPickStillChoosesAmongTheMatches() throws {
        let source = try xcui([
            operation("tap_element", ["id": "item.milk", "parent_id": "section.carousel", "first": "true"]),
            operation("tap_element", ["id": "item.milk", "contains_text": "Milk", "index": "1"])
        ])
        XCTAssertTrue(source.contains(#".matching(identifier: "item.milk").firstMatch"#), source)
        XCTAssertTrue(
            source.contains(#".matching(NSPredicate(format: "label CONTAINS %@", "Milk")).element(boundBy: 1)"#),
            source
        )
    }
}

// swiftlint:enable multiline_arguments
