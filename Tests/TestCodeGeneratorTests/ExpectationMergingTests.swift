import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A tap's `expect_*` compiles to a first-match visibility check after the tap. When the next step uses
/// that same element, the generated test waits for it once, through the next step's own lookup.
final class ExpectationMergingTests: XCTestCase {
    private func step(_ index: Int, _ tool: String, _ arguments: [String: String]) -> StudioToolOperation {
        StudioToolOperation(id: "step-\(index)", tool: tool, arguments: arguments)
    }

    /// `tap open` expecting `expected`, then `next` as the following action.
    private func flow(
        expecting expected: [String: String],
        then next: (tool: String, arguments: [String: String])
    ) -> [StudioToolOperation] {
        [
            step(0, "tap_element", ["id": "filter.open"]),
            step(0, "assert_visible", expected.merging(["first": "true"]) { $1 }),
            step(1, next.tool, next.arguments)
        ]
    }

    private func test(
        _ operations: [StudioToolOperation],
        platform: Platform = .ios,
        context: StudioTestContext? = nil,
        warnings: [StudioPlanWarning] = []
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Filter",
            description: "",
            platform: platform,
            steps: [],
            testContext: context,
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: operations,
                warnings: warnings
            )
        )
    }

    private func ios(_ operations: [StudioToolOperation], context: StudioTestContext? = nil) throws -> String {
        try XCUITestEmitter().generate(test(operations, context: context)).source
    }

    private func compose(_ operations: [StudioToolOperation]) throws -> String {
        try ComposeEspressoEmitter().generate(test(operations, platform: .android)).source
    }

    private func espresso(_ operations: [StudioToolOperation]) throws -> String {
        try EspressoEmitter().generate(test(operations, platform: .android)).source
    }

    private func count(_ text: String, in source: String) -> Int {
        source.components(separatedBy: text).count - 1
    }

    private var doneTap: [StudioToolOperation] {
        flow(expecting: ["id": "filter.done"], then: ("tap_element", ["id": "filter.done"]))
    }

    // MARK: - One wait, one local

    func testXCUITestWaitsOnceThroughTheTapsOwnStrictLookup() throws {
        let source = try ios(doneTap)
        XCTAssertTrue(source.contains("""
                let done = app.descendants(matching: .any)["filter.done"]
                waitForHittability(done, named: "done", timeout: 5.0)
                done.tap()
        """), source)
        XCTAssertEqual(count("\"filter.done\"", in: source), 1, source)
        XCTAssertFalse(source.contains("done2"), source)
        XCTAssertFalse(source.contains(".firstMatch"), source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    func testComposeWaitsOnceThenActsOnTheStrictNode() throws {
        let source = try compose(doneTap)
        XCTAssertTrue(
            source.contains(#"taggedNode(hasTestTag("filter.done")).assertIsDisplayed().performClick()"#),
            source
        )
        XCTAssertEqual(count(#"anyTaggedNode(hasTestTag("filter.done"))"#, in: source), 1, source)
        XCTAssertFalse(source.contains("taggedNodes("), source)
        try CompileVerification.verifyKotlinCompiles(source)
    }

    func testEspressoWaitsOnceThenActsOnTheStrictView() throws {
        let source = try espresso(doneTap)
        XCTAssertEqual(count(#"hasResourceEntryName("filter.done")"#, in: source), 2, "one wait, one click\n\(source)")
        XCTAssertFalse(source.contains("withIndex("), source)
        try CompileVerification.verifyKotlinCompiles(source)
    }

    /// A label the caller did not pick from several matches still has to name one element.
    func testALabelKeepsTheNextStepsSingleMatchCheck() throws {
        let source = try ios(flow(expecting: ["label": "Done"], then: ("tap_element", ["label": "Done"])))
        XCTAssertEqual(count("        waitForHittability(done", in: source), 1, source)
        XCTAssertEqual(count("        requireSingleMatch(", in: source), 1, source)
    }

    /// Several elements may carry a field's id; `set_text` picks the text input among them.
    func testAFillResolvesItsTextInputAndWaitsOnce() throws {
        let operations = flow(
            expecting: ["id": "home.search", "timeout_ms": "9000"],
            then: ("set_text", ["id": "home.search", "value": "milk"])
        )
        let source = try ios(operations)
        XCTAssertTrue(source.contains("= textInput("), source)
        XCTAssertEqual(
            count("        waitForHittability(", in: source),
            2,
            "the opening tap's and the field's\n\(source)"
        )
        XCTAssertFalse(source.contains("timeout: 5.0)\n        replaceText"), source)
        XCTAssertEqual(try count("anyTaggedNode(hasTestTag(\"home.search\"))", in: compose(operations)), 1)
    }

    func testAnElementSwipeUsesWhatTheExpectationFound() throws {
        let source = try ios(flow(
            expecting: ["id": "task.row"],
            then: ("swipe_in_direction", ["element_id": "task.row", "direction": "left"])
        ))
        XCTAssertEqual(count("\"task.row\"", in: source), 1, source)
    }

    // MARK: - Nothing weaker

    /// The expectation's budget is what bounded the element's appearance, so it stays the wait's.
    func testTheWaitKeepsTheExpectationsTimeout() throws {
        func check(expectation: String?, own: String?, waits seconds: String) throws {
            var expected = ["id": "filter.done"]
            expected["timeout_ms"] = expectation
            var next = ["id": "filter.done"]
            next["timeout_ms"] = own
            let source = try ios(flow(expecting: expected, then: ("tap_element", next)))
            XCTAssertTrue(source.contains("waitForHittability(done, named: \"done\", timeout: \(seconds))"), source)
        }
        try check(expectation: "8000", own: nil, waits: "8.0")
        try check(expectation: "2000", own: "10000", waits: "2.0")
        try check(expectation: nil, own: "10000", waits: "5.0")
    }

    /// These steps alone wait only for the element to exist; the expectation needed it visible.
    func testAPresenceBasedNextStepStillNeedsTheElementVisible() throws {
        let checks: [(String, [String: String])] = [
            ("assert_text", ["value": "3 tasks"]),
            ("assert_value", ["value": "3 tasks"]),
            ("assert_enabled", [:]),
            ("assert_selected", ["expected": "true"])
        ]
        for (tool, arguments) in checks {
            let next = arguments.merging(["id": "tasks.count"]) { $1 }
            let operations = flow(expecting: ["id": "tasks.count"], then: (tool, next))
            let swift = try ios(operations)
            XCTAssertEqual(count("\"tasks.count\"", in: swift), 1, "\(tool)\n\(swift)")
            XCTAssertTrue(swift.contains("waitForHittability(count, "), "\(tool)\n\(swift)")
            XCTAssertFalse(swift.contains("waitForExistence(count, "), "\(tool)\n\(swift)")

            let kotlin = try compose(operations)
            XCTAssertEqual(count("anyTaggedNode(hasTestTag(\"tasks.count\"))", in: kotlin), 1, "\(tool)\n\(kotlin)")
            let unwrapped = kotlin.filter { !$0.isWhitespace }
            XCTAssertTrue(
                unwrapped.contains("taggedNode(hasTestTag(\"tasks.count\")).assertIsDisplayed().assert"),
                kotlin
            )
            try CompileVerification.verifyKotlinCompiles(kotlin)
            try CompileVerification.verifySwiftCompiles(swift, swiftVersion: 6)
        }
    }

    /// The state's own budget is not the element's: with different ones, both waits stay.
    func testAStateCheckWithItsOwnTimeoutKeepsBothWaits() throws {
        let source = try ios(flow(
            expecting: ["id": "tab.home", "timeout_ms": "2000"],
            then: ("assert_selected", ["id": "tab.home", "expected": "true", "timeout_ms": "10000"])
        ))
        XCTAssertEqual(count("\"tab.home\"", in: source), 2, source)
        let enabled = flow(
            expecting: ["id": "submit", "timeout_ms": "2000"],
            then: ("assert_enabled", ["id": "submit", "timeout_ms": "10000"])
        )
        XCTAssertEqual(ExpectationMerging.merge(test(enabled)).operations, enabled)
    }

    // MARK: - Left alone

    func testStepsThatNameAnotherElementKeepTheExpectation() {
        let nexts: [(String, [String: String])] = [
            ("tap_element", ["id": "filter.reset"]),
            ("tap_element", ["id": "filter.done", "index": "1"]),
            ("tap_element", ["id": "filter.done", "parent_id": "filter.sheet"]),
            ("tap_element", ["id": "filter.done", "label": "Done"]),
            ("scroll_to_element", ["id": "filter.done"]),
            ("assert_not_visible", ["id": "filter.done"])
        ]
        for (tool, arguments) in nexts {
            let operations = flow(expecting: ["id": "filter.done"], then: (tool, arguments))
            XCTAssertEqual(ExpectationMerging.merge(test(operations)).operations, operations, "\(tool) \(arguments)")
        }
    }

    func testAnAuthoredAssertionIsNotAnExpectation() {
        let operations = [
            step(0, "tap_element", ["id": "filter.open"]),
            step(1, "assert_visible", ["id": "filter.done", "first": "true"]),
            step(2, "tap_element", ["id": "filter.done"])
        ]
        XCTAssertEqual(ExpectationMerging.merge(test(operations)).operations, operations)
    }

    func testAnUncompiledActionBetweenKeepsTheExpectation() {
        let operations = [
            step(0, "tap_element", ["id": "filter.open"]),
            step(0, "assert_visible", ["id": "filter.done", "first": "true"]),
            step(2, "tap_element", ["id": "filter.done"])
        ]
        let warning = StudioPlanWarning(kind: .excluded, actionIndex: 1, toolName: "swipe", reason: "no equivalent")
        XCTAssertEqual(ExpectationMerging.merge(test(operations, warnings: [warning])).operations, operations)
        XCTAssertEqual(ExpectationMerging.merge(test(operations)).operations.count, 2)
    }

    func testAppOwnedHelpersKeepTheExpectation() {
        var operations = doneTap
        operations[2] = operations[2].bindingHelper("tapDone")
        XCTAssertEqual(ExpectationMerging.merge(test(operations)).operations, operations)
        let context = StudioTestContext(assertionBindings: ["assert_visible": "assertShown({{element}})"])
        XCTAssertEqual(ExpectationMerging.merge(test(doneTap, context: context)).operations, doneTap)
    }

    // MARK: - With other passes

    func testSplitStepFunctionsWaitOnceInTheFunctionThatActs() throws {
        var operations: [StudioToolOperation] = []
        for index in 0 ..< 8 {
            operations.append(step(index, "tap_element", ["id": "wizard.page\(index)"]))
            operations.append(step(index, "assert_visible", ["id": "wizard.page\(index + 1)", "first": "true"]))
        }
        operations.append(step(8, "tap_element", ["id": "wizard.page8"]))
        let context = StudioTestContext(codeStyle: .init(maxBodyLines: 12))
        let swift = try ios(operations, context: context)
        XCTAssertTrue(swift.contains("func steps2()"), swift)
        let kotlinTest = test(operations, platform: .android, context: context)
        let kotlin = try ComposeEspressoEmitter().generate(kotlinTest).source
        XCTAssertTrue(kotlin.contains("fun steps2()"), kotlin)
        for index in 0 ... 8 {
            XCTAssertEqual(count("[\"wizard.page\(index)\"]", in: swift), 1, swift)
            XCTAssertEqual(count("anyTaggedNode(hasTestTag(\"wizard.page\(index)\"))", in: kotlin), 1, kotlin)
        }
        XCTAssertFalse(swift.contains(".firstMatch"), swift)
        try CompileVerification.verifySwiftCompiles(swift, swiftVersion: 6)
    }

    func testAShortenedNameTakesNoNumber() throws {
        let id = "settings.monthly_newsletter_subscription_toggle"
        let source = try ios(
            flow(expecting: ["id": id], then: ("tap_element", ["id": id])),
            context: StudioTestContext(codeStyle: .init(maxIdentifierLength: 20))
        )
        let names = source.matches(of: #/\n        let (\w+) = app\./#).map { String($0.output.1) }
        XCTAssertEqual(names.count, 2, source)
        XCTAssertTrue(names.allSatisfy { $0.count <= 20 && $0.last?.isNumber == false }, "\(names)")
    }

    /// Entries keep the plan's own operation indices, with none for the check that was merged away.
    func testTheSourceMapKeepsThePlansOperationIndices() throws {
        let operations = doneTap + [step(2, "assert_visible", ["id": "tasks.list"])]
        let cases: [(any StudioCodeEmitting, Platform)] = [
            (XCUITestEmitter(), .ios), (EspressoEmitter(), .android), (ComposeEspressoEmitter(), .android)
        ]
        for (emitter, platform) in cases {
            let mapped = try emitter.generateMapped(test(operations, platform: platform))
            XCTAssertEqual(mapped.sourceMap.map(\.operationIndex), [0, 2, 3], "\(type(of: emitter))")
            XCTAssertEqual(mapped.sourceMap.map(\.operationId), ["step-0", "step-1", "step-2"])
            let lines = mapped.source.components(separatedBy: "\n")
            let done = try XCTUnwrap(mapped.sourceMap.dropFirst().first)
            XCTAssertTrue(lines[(done.startLine - 1) ..< done.endLine].joined().contains("filter.done"))
        }
    }
}
