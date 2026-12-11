import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `index` / `first` on a recorded step become `.element(boundBy:)` / `.firstMatch`, so a test
/// recorded against duplicate accessibility elements (iPadOS 27's doubled top tab bar) still
/// resolves to exactly one element instead of failing as ambiguous.
final class ElementPickCodegenTests: XCTestCase {
    private func source(
        _ operations: [StudioToolOperation],
        context: StudioTestContext? = nil
    ) throws -> String {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Pick Flow",
            description: "",
            platform: .ios,
            steps: [.init(id: "step-1", instruction: "Tap", expected: "Tapped")],
            testContext: context,
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: operations)
        )
        return try XCUITestEmitter().generate(test).source
    }

    func testScrollToElementCallsTheLiveAlgorithmHelperThenWaits() throws {
        let code = try source([
            .init(
                id: "op-1",
                tool: "scroll_to_element",
                arguments: ["id": "row.far", "direction": "down", "max_attempts": "5", "distance": "120"]
            )
        ])
        let call = try XCTUnwrap(
            code.range(of: #"scrollToElement(farRow, direction: "down", maxAttempts: 5, maximumDistance: 120.0)"#),
            code
        )
        let wait = try XCTUnwrap(code.range(of: "waitForHittability(", range: call.upperBound ..< code.endIndex))
        XCTAssertLessThan(call.lowerBound, wait.lowerBound)
        XCTAssertTrue(code.contains("func scrollToElement("), "the helper ships with the test:\n\(code)")
        XCTAssertTrue(code.contains("withVelocity: .slow"), "a slow drag, not a flinging swipe:\n\(code)")
        XCTAssertFalse(code.contains("swipeUp()"), code)
    }

    /// With the keyboard up, a drag through the screen's centre lands on keys and moves nothing, so the
    /// helper drags in the area above the keyboard and does not stop on a row the keyboard covers.
    func testScrollToElementDragsAboveAShownKeyboard() throws {
        let code = try source([.init(id: "op-1", tool: "scroll_to_element", arguments: ["id": "row.far"])])
        XCTAssertTrue(code.contains("let keys: CGRect = keyboard.frame.intersection(screen)"), code)
        XCTAssertTrue(code.contains("height: height)"), code)
        XCTAssertTrue(code.contains("area.contains(CGPoint(x: frame.midX, y: frame.midY))"), code)
        XCTAssertTrue(code.contains("var travel: CGFloat = (vertical ? area.height : area.width) * 0.6"), code)
        XCTAssertTrue(code.contains("dy: area.midY - origin.y - finger.dy / 2"), code)
        XCTAssertFalse(code.contains("withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)"), code)
    }

    /// A label several rows share: the live scroll refuses it without a pick, so a recorded scroll
    /// either carries `first` / `index`, which the test resolves the same way, or matched one row,
    /// which the test checks after the scroll.
    func testScrollToARepeatedLabelResolvesTheRecordedPick() throws {
        let query = #"app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Results"))"#
        let scroll = { (pick: [String: String]) in
            try self.source([.init(
                id: "op-1",
                tool: "scroll_to_element",
                arguments: ["label": "Results", "direction": "down"].merging(pick) { $1 }
            )])
        }
        let first = try scroll(["first": "true"])
        XCTAssertTrue(first.contains("let results = \(query).firstMatch"), first)
        XCTAssertFalse(first.contains("requireSingleMatch("), first)

        let second = try scroll(["index": "1"])
        XCTAssertTrue(second.contains("let results = \(query).element(boundBy: 1)"), second)
        XCTAssertFalse(second.contains("requireSingleMatch("), second)

        let unpicked = try scroll([:])
        XCTAssertTrue(unpicked.contains("requireSingleMatch(\(query), named: \"results\""), unpicked)

        let operation = StudioToolOperation(
            id: "op-1",
            tool: "scroll_to_element",
            arguments: ["label": "Results", "index": "1"]
        )
        let espresso = try EspressoEmitter().generate(StudioAuthoredTest(
            formatVersion: 1,
            name: "Pick Flow",
            description: "",
            platform: .android,
            steps: [.init(id: "step-1", instruction: "Scroll", expected: "Shown")],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: [operation])
        )).source
        let matcher = #"withIndex(anyOf(withText("Results"), withContentDescription("Results")), 1)"#
        XCTAssertTrue(espresso.containsUnwrapped("onView(\(matcher)).perform(scrollTo())"), espresso)
    }

    func testScrollToElementHelperIsOmittedWhenUnusedOrBoundByTheContext() throws {
        let tap = try source([.init(id: "op-1", tool: "tap_element", arguments: ["id": "row"])])
        XCTAssertFalse(tap.contains("scrollToElement"), tap)

        let bound = try source(
            [.init(id: "op-1", tool: "scroll_to_element", arguments: ["id": "row.far", "max_attempts": "4"])],
            context: StudioTestContext(waitBindings: [
                "scrollToElement": "app.scrollVerticallyUntilHittable({{element}}, maxAttempts: {{attempts}})"
            ])
        )
        XCTAssertTrue(bound.contains("app.scrollVerticallyUntilHittable(farRow, maxAttempts: 4)"), bound)
        XCTAssertFalse(bound.contains("func scrollToElement("), bound)
    }

    func testABareLabelUsesTheRepositoryLabelExpression() throws {
        let context = StudioTestContext(labelExpressions: ["Settings": #"app.tabButton("Settings")"#])
        let code = try source([
            .init(id: "op-1", tool: "tap_element", arguments: ["label": "Settings", "first": "true"]),
            .init(id: "op-2", tool: "tap_element", arguments: ["label": "Settings", "index": "1"]),
            .init(id: "op-3", tool: "tap_element", arguments: ["label": "Settings", "parent_id": "sheet"])
        ], context: context)
        XCTAssertEqual(code.components(separatedBy: #"app.tabButton("Settings")"#).count - 1, 1, code)
        XCTAssertTrue(code.contains(".element(boundBy: 1)"), "an index pick keeps the query:\n\(code)")
    }

    func testASwipeOnAPickedElementKeepsThePickInTheQuery() throws {
        let code = try source([
            .init(
                id: "op-1",
                tool: "swipe_in_direction",
                arguments: ["element_id": "detail.screen", "first": "true", "direction": "up"]
            )
        ])
        XCTAssertTrue(
            code.contains(#"app.descendants(matching: .any).matching(identifier: "detail.screen").firstMatch"#), code
        )
        XCTAssertTrue(code.contains(".swipeUp()"), code)
    }

    func testIDWithIndexNarrowsAMatchingQueryByPosition() throws {
        let code = try source([.init(id: "op-1", tool: "tap_element", arguments: ["id": "tab.reports", "index": "1"])])
        XCTAssertTrue(
            code.contains(#"app.descendants(matching: .any).matching(identifier: "tab.reports").element(boundBy: 1)"#),
            code
        )
        XCTAssertFalse(code.contains(#"app.descendants(matching: .any)["tab.reports"]"#), code)
    }

    func testIDWithFirstUsesFirstMatch() throws {
        let code = try source([.init(
            id: "op-1", tool: "tap_element", arguments: ["id": "tab.reports", "first": "true"]
        )])
        XCTAssertTrue(
            code.contains(#"app.descendants(matching: .any).matching(identifier: "tab.reports").firstMatch"#),
            code
        )
    }

    func testLabelWithIndexReplacesTheImplicitFirstMatch() throws {
        let code = try source([.init(id: "op-1", tool: "tap_element", arguments: ["label": "Reports", "index": "0"])])
        XCTAssertTrue(
            code.contains(#"NSPredicate(format: "label == %@", "Reports")).element(boundBy: 0)"#),
            code
        )
        XCTAssertFalse(code.contains("firstMatch"), code)
    }

    func testContainsTextWithIndex() throws {
        let code = try source([.init(
            id: "op-1", tool: "assert_visible", arguments: ["contains_text": "Rep", "index": "2"]
        )])
        XCTAssertTrue(code.contains(#"label CONTAINS %@", "Rep")).element(boundBy: 2)"#), code)
    }

    func testStepsWithoutAPickAreUnchanged() throws {
        let code = try source([
            .init(id: "op-1", tool: "tap_element", arguments: ["id": "plain"]),
            .init(id: "op-2", tool: "tap_element", arguments: ["label": "Plain"])
        ])
        XCTAssertTrue(code.contains(#"app.descendants(matching: .any)["plain"]"#), code)
        XCTAssertTrue(code.contains(#"NSPredicate(format: "label == %@", "Plain")).firstMatch"#), code)
    }

    func testMappedIDUsesTheContextExpressionInTheNarrowedQuery() throws {
        let context = StudioTestContext(selectorExpressions: ["tab.reports": "AppIDs.reports.tab"])
        let code = try source(
            [.init(id: "op-1", tool: "tap_element", arguments: ["id": "tab.reports", "index": "1"])],
            context: context
        )
        XCTAssertTrue(
            code.contains(
                "app.descendants(matching: .any).matching(identifier: AppIDs.reports.tab).element(boundBy: 1)"
            ),
            code
        )
    }

    /// A tap's `expect_id` compiles to an assertion with `first`, so a mapped id behind a lookup
    /// template takes the template's element and its `firstMatch`, which any `XCUIElement` has.
    func testFirstThroughALookupTemplateTakesTheFirstMatch() throws {
        let context = StudioTestContext(
            selectorExpressions: ["tab.reports": "AppIDs.reports.tab"],
            idLookupTemplate: "app.element(id: {{id}})"
        )
        let code = try source(
            [.init(id: "op-1", tool: "assert_visible", arguments: ["id": "tab.reports", "first": "true"])],
            context: context
        )
        XCTAssertTrue(code.contains("app.element(id: AppIDs.reports.tab).firstMatch"), code)
    }

    func testCustomLookupTemplateCannotBeNarrowedSoItIsRejectedRatherThanIgnored() {
        let context = StudioTestContext(
            selectorExpressions: ["tab.reports": "AppIDs.reports.tab"],
            idLookupTemplate: "app.element(id: {{id}})"
        )
        XCTAssertThrowsError(try source(
            [.init(id: "op-1", tool: "tap_element", arguments: ["id": "tab.reports", "index": "1"])],
            context: context
        ))
    }

    func testInvalidIndexIsRejectedInsteadOfGuessed() {
        for bad in ["-1", "two", ""] {
            XCTAssertThrowsError(try source([.init(
                id: "op-1", tool: "tap_element", arguments: ["id": "x", "index": bad]
            )]), "index '\(bad)'") { error in
                guard case let TestCodeGeneratorError.invalidArgument(_, argument, value) = error else {
                    return XCTFail("Unexpected error \(error)")
                }
                XCTAssertEqual(argument, "index")
                XCTAssertEqual(value, bad)
            }
        }
    }
}

/// Android picks: Espresso gets a stateless `withIndex` matcher, Compose indexes `onAllNodes`.
final class AndroidElementPickCodegenTests: XCTestCase {
    private func test(_ operations: [StudioToolOperation]) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Pick Flow",
            description: "",
            platform: .android,
            steps: [.init(id: "step-1", instruction: "Tap", expected: "Tapped")],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: operations)
        )
    }

    func testEspressoWrapsTheMatcherInWithIndexOnlyWhenPicked() throws {
        let picked = try EspressoEmitter().generate(test([
            .init(id: "1", tool: "tap_element", arguments: ["id": "tab.reports", "index": "2"]),
            .init(id: "2", tool: "tap_element", arguments: ["label": "Reports", "first": "true"])
        ])).source
        XCTAssertTrue(picked.contains(#"withIndex(anyOf(hasResourceEntryName("tab.reports")"#), picked)
        XCTAssertTrue(picked.contains(#"withContentDescription("tab.reports")), 2)"#), picked)
        XCTAssertTrue(picked.contains(#"withIndex(anyOf(withText("Reports")"#), picked)
        XCTAssertTrue(picked.contains("private fun withIndex("), picked)

        let plain = try EspressoEmitter().generate(test([
            .init(id: "1", tool: "tap_element", arguments: ["id": "tab.reports"])
        ])).source
        XCTAssertFalse(plain.contains("withIndex"), "no pick, no helper")
    }

    func testComposeIndexesAllNodesForAPick() throws {
        let code = try ComposeEspressoEmitter().generate(test([
            .init(id: "1", tool: "tap_element", arguments: ["id": "tab.reports", "index": "1"]),
            .init(id: "2", tool: "tap_element", arguments: ["id": "tab.reports", "first": "true"]),
            .init(id: "3", tool: "tap_element", arguments: ["id": "plain"])
        ])).source
        XCTAssertTrue(code.contains(#"taggedNodes(hasTestTag("tab.reports"))[1]"#), code)
        XCTAssertTrue(code.contains(#"taggedNodes(hasTestTag("tab.reports"))[0]"#), code)
        XCTAssertTrue(code.contains(#"taggedNode(hasTestTag("plain"))"#), code)
        XCTAssertTrue(code.contains("private fun taggedNodes(matcher: SemanticsMatcher)"), code)
    }
}

final class RepeatedWaitCollapseTests: XCTestCase {
    func testAnAssertThenATapOfTheSameElementWaitsOnce() {
        let body = """
                let close = app.buttons["Close"]
                waitForHittability(close, named: "close", timeout: 5.0)

                waitForHittability(close, named: "close", timeout: 5.0)
                close.tap()
        """
        let collapsed = XCUITestEmitter.collapsingRepeatedWaits(body)
        XCTAssertEqual(collapsed.components(separatedBy: "waitForHittability(").count - 1, 1, collapsed)
        XCTAssertFalse(collapsed.contains("\n\n"), collapsed)
        XCTAssertTrue(collapsed.hasSuffix("close.tap()"))
    }

    /// A tap expectation's wait, then the next tap's own wait on the same element, differ only in
    /// timeout; the first (explicit) one is kept.
    func testAnExpectationWaitThenATapWaitOfTheSameElementWaitsOnce() {
        let body = """
                waitForHittability(dangerousRow, named: "dangerousRow", timeout: 15.0)
                waitForHittability(dangerousRow, named: "dangerousRow", timeout: 5.0)
                dangerousRow.tap()
        """
        let collapsed = XCUITestEmitter.collapsingRepeatedWaits(body)
        XCTAssertEqual(collapsed.components(separatedBy: "waitForHittability(").count - 1, 1, collapsed)
        XCTAssertTrue(collapsed.contains("timeout: 15.0"), collapsed)
    }

    func testDifferentOrNonAdjacentWaitsAreKept() {
        let body = """
                waitForHittability(a, named: "a", timeout: 5.0)
                waitForHittability(b, named: "b", timeout: 5.0)
                a.tap()
                waitForHittability(a, named: "a", timeout: 5.0)
        """
        XCTAssertEqual(XCUITestEmitter.collapsingRepeatedWaits(body), body)
    }

    func testALongerWaitOrDifferentHelperIsKept() {
        let body = """
                waitForHittability(a, named: "a", timeout: 5.0)
                waitForHittability(a, named: "a", timeout: 15.0)
                TestCommonsXCUI.waitForHittability(a, named: "a", timeout: 5.0)
        """
        XCTAssertEqual(XCUITestEmitter.collapsingRepeatedWaits(body), body)
    }
}
