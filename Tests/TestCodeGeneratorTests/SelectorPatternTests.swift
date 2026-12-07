import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Pattern entries in `selectorExpressions`: whole-id matching, exact entries first, the most specific
/// pattern winning, ties and malformed patterns refused, and captures rendered as string literals.
final class SelectorPatternTests: XCTestCase {
    private func makeTest(
        platform: Platform = .ios,
        ids: [String],
        expressions: [String: String],
        idLookupTemplate: String? = nil
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Rows",
            description: "",
            platform: platform,
            steps: [],
            testContext: StudioTestContext(selectorExpressions: expressions, idLookupTemplate: idLookupTemplate),
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: ids.enumerated().map { index, id in
                    .init(id: "op-\(index)", tool: "tap_element", arguments: ["id": id])
                }
            )
        )
    }

    func testAPatternMapsEveryIdItMatchesAndAnExactEntryWins() throws {
        let test = makeTest(
            ids: ["row.milk", "row.header", "row.say \"hi\""],
            expressions: ["row.{{key}}": "Ids.row({{key}})", "row.header": "Ids.rowHeader"]
        )
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains(#"app.descendants(matching: .any)[Ids.row("milk")]"#), source)
        XCTAssertTrue(source.contains("app.descendants(matching: .any)[Ids.rowHeader]"), source)
        XCTAssertTrue(source.contains(#"Ids.row("say \"hi\"")"#), source)
        XCTAssertFalse(source.contains("{{"), source)
    }

    func testTheMostSpecificPatternWinsAndATieIsAnError() throws {
        let specific = makeTest(
            ids: ["list.today.row.milk"],
            expressions: [
                "list.{{section}}.row.{{item}}": "Ids.row(section: {{section}}, item: {{item}})",
                "list.{{rest}}": "Ids.list({{rest}})"
            ]
        )
        let source = try XCUITestEmitter().generate(specific).source
        XCTAssertTrue(source.contains(#"Ids.row(section: "today", item: "milk")"#), source)

        let tie = makeTest(ids: ["a.b"], expressions: ["{{x}}.b": "X({{x}})", "a.{{y}}": "Y({{y}})"])
        XCTAssertThrowsError(try XCUITestEmitter().generate(tie)) { error in
            XCTAssertEqual(
                error as? TestCodeGeneratorError,
                .ambiguousSelectorPattern(id: "a.b", keys: ["a.{{y}}", "{{x}}.b"])
            )
        }
    }

    func testAPatternMatchesTheWholeIdOrNotAtAll() throws {
        let test = makeTest(
            ids: ["row.milk.extra", "header.row.milk"],
            expressions: ["row.{{key}}.extra": "Ids.row({{key}})"]
        )
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains(#"Ids.row("milk")"#), source)
        XCTAssertTrue(source.contains(#"app.descendants(matching: .any)["header.row.milk"]"#), source)
    }

    func testMalformedPatternsAreRefused() {
        let cases: [(String, String)] = [
            ("row.{{a}}{{b}}", "Ids.row({{a}}, {{b}})"),
            ("row.{{a}}.{{a}}", "Ids.row({{a}})"),
            ("row.{{a}}", "Ids.row"),
            ("row.{{a}}", "Ids.row({{a}}, {{b}})")
        ]
        for (key, expression) in cases {
            let test = makeTest(ids: ["row.x"], expressions: [key: expression])
            XCTAssertThrowsError(try XCUITestEmitter().generate(test), key) { error in
                guard case let .invalidSelectorPattern(reportedKey, _) = error as? TestCodeGeneratorError else {
                    return XCTFail("\(error)")
                }
                XCTAssertEqual(reportedKey, key)
            }
        }
    }

    /// A resolved id is a mapped id: the lookup template wraps it.
    func testAResolvedIdGoesThroughTheLookupTemplate() throws {
        let test = makeTest(
            ids: ["row.milk"],
            expressions: ["row.{{key}}": "Ids.row({{key}})"],
            idLookupTemplate: "app.element(id: {{id}})"
        )
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains(#"app.element(id: Ids.row("milk"))"#), source)
    }

    func testComposeRendersCapturesAsKotlinLiterals() throws {
        let test = makeTest(
            platform: .android,
            ids: ["row.$milk"],
            expressions: ["row.{{key}}": "TestTags.row({{key}})"]
        )
        let source = try ComposeEspressoEmitter().generate(test).source
        XCTAssertTrue(source.contains(#"hasTestTag(TestTags.row("\$milk"))"#), source)
    }

    /// An exact entry's expression is pasted as written, even when it contains `{{`.
    func testAnExactEntryIsUnchanged() throws {
        let test = makeTest(ids: ["home"], expressions: ["home": "Ids.make(\"{{home}}\")"])
        let resolved = try SelectorPatterns.resolving(test, literal: XCUITestEmitter.literal)
        XCTAssertEqual(resolved.testContext, test.testContext)
        XCTAssertTrue(try XCUITestEmitter().generate(test).source.contains("[Ids.make(\"{{home}}\")]"))
    }
}
