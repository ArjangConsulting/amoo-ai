// swiftlint:disable multiline_arguments
import AmooCore
import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `assert_selected_count` in generated source: the candidates as a query, a wait for the first of
/// them, then the count; refusals where a count cannot be expressed faithfully.
final class SelectedCountCodegenTests: XCTestCase {
    private func test(
        _ operations: [StudioToolOperation],
        platform: Platform = .ios,
        context: StudioTestContext? = nil
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1, name: "Selection Count", description: "", platform: platform,
            steps: [.init(id: "s", instruction: "Count", expected: "Counted")],
            testContext: context,
            compiledPlan: .init(compiler: "t", compilerVersion: "1", toolOperations: operations)
        )
    }

    private func count(_ arguments: [String: String]) -> StudioToolOperation {
        .init(id: "op", tool: "assert_selected_count", arguments: arguments)
    }

    private static let noneInGrid = ["parent_id": "calendar.grid", "expected": "0"]
    private static let twoDays = ["id": "day.cell", "expected": "2", "timeout_ms": "3000"]
    private static let dayInGrid = ["parent_id": "calendar.grid", "contains_text": "Day", "expected": "1"]

    private func xcui(
        _ operations: [StudioToolOperation],
        context: StudioTestContext? = nil,
        shared: Bool = false
    ) throws -> String {
        try XCUITestEmitter(useTestCommons: shared).generate(test(operations, context: context)).source
    }

    private func compose(_ operations: [StudioToolOperation], shared: Bool = false) throws -> String {
        try ComposeEspressoEmitter(useTestCommons: shared).generate(test(operations, platform: .android)).source
    }

    private func espresso(_ operations: [StudioToolOperation], shared: Bool = false) throws -> String {
        try EspressoEmitter(useTestCommons: shared).generate(test(operations, platform: .android)).source
    }

    // MARK: - XCUITest

    func testXCUITestWaitsForTheScopeThenCountsTheWholeQuery() throws {
        let source = try xcui([count(Self.noneInGrid)])
        XCTAssertTrue(source.contains("""
                let gridElements = app.descendants(matching: .any)["calendar.grid"].descendants(matching: .any)
                waitForExistence(gridElements.firstMatch, named: "gridElements", timeout: 5.0)
                waitForSelectedCount(gridElements, expected: 0, named: "gridElements", timeout: 5.0)
        """), source)
        XCTAssertTrue(source.contains("func waitForSelectedCount(\n        _ candidates: XCUIElementQuery,"), source)
        XCTAssertTrue(source.contains(#".matching(NSPredicate(format: "isSelected == true"))"#), source)
        XCTAssertTrue(source.contains("matched no elements before the timeout,"), source)
        XCTAssertFalse(source.contains("gridElements.element"), "a count never narrows to one element")
        XCTAssertFalse(source.contains("requireSingleMatch("), "a count has no single match to require")
    }

    func testXCUITestKeepsEveryConstraintAndTheRecordedWait() throws {
        let source = try xcui([count(Self.twoDays), count(Self.dayInGrid)])
        XCTAssertTrue(source.contains("""
                let dayCellElements = app.descendants(matching: .any).matching(identifier: "day.cell")
                waitForExistence(dayCellElements.firstMatch, named: "dayCellElements", timeout: 3.0)
                waitForSelectedCount(dayCellElements, expected: 2, named: "dayCellElements", timeout: 3.0)
        """), source)
        XCTAssertTrue(source.contains(
            #"let dayElements = app.descendants(matching: .any)["calendar.grid"].descendants(matching: .any)"#
                + #".matching(NSPredicate(format: "label CONTAINS %@", "Day"))"#
        ), source)
        XCTAssertTrue(source.contains(
            #"waitForSelectedCount(dayElements, expected: 1, named: "dayElements", timeout: 5.0)"#
        ), source)
    }

    func testXCUITestMapsIDsAndStatesTheQueryType() throws {
        let context = StudioTestContext(
            selectorExpressions: ["calendar.grid": "AppID.calendarGrid", "day.cell": "AppID.dayCell"],
            codeStyle: .init(explicitTypes: true)
        )
        let source = try xcui([count(Self.noneInGrid), count(Self.twoDays)], context: context)
        XCTAssertTrue(source.contains(
            "let calendarGridElements: XCUIElementQuery = app.descendants(matching: .any)[AppID.calendarGrid]"
                + ".descendants(matching: .any)"
        ), source)
        XCTAssertTrue(source.contains(".matching(identifier: AppID.dayCell)"), source)
        XCTAssertFalse(source.contains(#""calendar.grid""#), source)
    }

    func testXCUITestCallsTheLibraryInsteadOfPastingTheHelper() throws {
        let source = try xcui([count(Self.noneInGrid)], shared: true)
        XCTAssertTrue(source.contains(
            #"gridElements.waitForSelectedCount(0, timeout: .seconds(5.0), named: "gridElements")"#
        ), source)
        XCTAssertTrue(source.contains("import SwiftTestCommonsXCUI"), source)
        XCTAssertFalse(source.contains("func waitForSelectedCount("), source)
    }

    func testXCUITestBindsTheExistenceWaitButNeverTheCount() throws {
        let waits = StudioTestContext(waitBindings: ["waitForExistence": "expectExists({{element}}, {{timeout}})"])
        let source = try xcui([count(Self.noneInGrid)], context: waits)
        XCTAssertTrue(source.contains("expectExists(gridElements.firstMatch, 5.0)"), source)
        XCTAssertTrue(source.contains("waitForSelectedCount(gridElements, expected: 0"), source)

        let binding = StudioTestContext(assertionBindings: ["assert_selected_count": "expectCount({{element}})"])
        XCTAssertThrowsError(try xcui([count(Self.noneInGrid)], context: binding)) {
            guard case .invalidArgument(_, "assertionBindings", _)? = $0 as? TestCodeGeneratorError else {
                return XCTFail("\($0)")
            }
        }
    }

    // MARK: - Compose

    func testComposeWaitsForACandidateThenCountsInItsTree() throws {
        let source = try compose([count(Self.noneInGrid), count(Self.twoDays)])
        XCTAssertTrue(source.contains("""
                    composeTestRule.waitUntil(timeoutMillis = 5000L) {
                        anyTaggedNode(hasAnyAncestor(hasTestTag("calendar.grid")))
                    }
        """), source)
        XCTAssertTrue(source.contains("""
                    assertSelectedCount(
                        hasAnyAncestor(hasTestTag("calendar.grid")),
                        expected = 0,
                        timeoutMillis = 5000L,
                        useUnmergedTree = inUnmergedTreeOnly(hasAnyAncestor(hasTestTag("calendar.grid"))),
                    )
        """), source)
        XCTAssertTrue(source.contains("""
                    assertSelectedCount(
                        hasTestTag("day.cell"),
                        expected = 2,
                        timeoutMillis = 3000L,
                        useUnmergedTree = inUnmergedTreeOnly(hasTestTag("day.cell")),
                    )
        """), source)
        XCTAssertTrue(source.contains("    private fun assertSelectedCount(\n"), source)
        XCTAssertTrue(source.contains("SemanticsMatcher.expectValue(SemanticsProperties.Selected, true)"), source)
        XCTAssertTrue(source.contains("count(candidates) > 0 && count(selected) == expected"), source)
        XCTAssertTrue(source.contains("import androidx.compose.ui.test.hasAnyAncestor"), source)
    }

    func testComposeKeepsAnUntaggedCountInTheMergedTree() throws {
        let source = try compose([count(["label": "Tab", "expected": "1"])])
        XCTAssertTrue(source.contains(
            #"assertSelectedCount((hasText("Tab") or hasContentDescription("Tab")), expected = 1,"#
                + " timeoutMillis = 5000L)"
        ), source)
        XCTAssertFalse(source.contains("inUnmergedTreeOnly("), source)
    }

    func testComposeCallsTheLibraryWithItsDuration() throws {
        let source = try compose([count(Self.noneInGrid)], shared: true)
        XCTAssertTrue(source.contains("""
                    composeTestRule
                        .assertSelectedCount(
                            hasAnyAncestor(hasTestTag("calendar.grid")),
                            expected = 0,
                            timeout = 5000.milliseconds,
                            useUnmergedTree = inUnmergedTreeOnly(hasAnyAncestor(hasTestTag("calendar.grid"))),
                        )
        """), source)
        XCTAssertTrue(source.contains("import io.github.maniramezan.testcommons.compose.assertSelectedCount"), source)
        XCTAssertTrue(source.contains("import kotlin.time.Duration.Companion.milliseconds"), source)
        XCTAssertFalse(source.contains("private fun assertSelectedCount("), source)
    }

    // MARK: - Espresso Views

    func testEspressoExpressesZeroWithTheExistingWaits() throws {
        let grid = #"isDescendantOfA(anyOf(hasResourceEntryName("calendar.grid"),"#
            + #" withContentDescription("calendar.grid")))"#
        XCTAssertEqual(
            try EspressoEmitter.statement(for: count(Self.noneInGrid), context: nil),
            """
                    onView(isRoot()).perform(waitUntilDisplayed(\(grid), 5000L))
                    onView(isRoot()).perform(waitUntilNotDisplayed(allOf(\(grid), isSelected()), 5000L))
            """
        )
        XCTAssertEqual(
            try EspressoEmitter.statement(for: count(Self.noneInGrid), context: nil, useTestCommons: true),
            """
                    waitUntilDisplayed(\(grid), 5000.milliseconds)
                    waitUntilNotDisplayed(allOf(\(grid), isSelected()), 5000.milliseconds)
            """
        )
        let source = try espresso([count(Self.noneInGrid)])
        XCTAssertTrue(source.contains("import androidx.test.espresso.matcher.ViewMatchers.isSelected"), source)
        XCTAssertFalse(source.contains("withIndex("), source)
    }

    func testEspressoFlattensTheSelectedConstraintIntoTheCandidates() throws {
        let source = try espresso([count(["id": "day.cell", "parent_id": "calendar.grid", "expected": "0"])])
        let flat = source.filter { !$0.isWhitespace }
        XCTAssertTrue(flat.contains("waitUntilNotDisplayed(allOf(anyOf(hasResourceEntryName(\"day.cell\")"), source)
        XCTAssertFalse(flat.contains("allOf(allOf("), source)
    }

    func testEspressoRefusesACountAboveZero() {
        XCTAssertThrowsError(try espresso([count(Self.twoDays)])) {
            XCTAssertEqual(
                ($0 as? TestCodeGeneratorError)?.description,
                "The Espresso emitter cannot express 'assert_selected_count': View selection propagates to child"
                    + " views, so a count above zero is not the count the flow observed. Assert each element with"
                    + " assert_selected. Generation stops instead of substituting a weaker assertion."
            )
        }
        XCTAssertThrowsError(try espresso([count(Self.twoDays)], shared: true))
    }

    // MARK: - Never weaker

    func testAnUnreadableCountOrAPickIsRefusedEverywhere() {
        let invalid: [[String: String]] = [
            ["parent_id": "calendar.grid"],
            ["parent_id": "calendar.grid", "expected": "-1"],
            ["parent_id": "calendar.grid", "expected": "two"],
            ["parent_id": "calendar.grid", "expected": "0", "index": "1"],
            ["parent_id": "calendar.grid", "expected": "0", "first": "true"],
            ["expected": "0"]
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try xcui([count(arguments)]), "\(arguments)")
            XCTAssertThrowsError(try compose([count(arguments)]), "\(arguments)")
            XCTAssertThrowsError(try espresso([count(arguments)]), "\(arguments)")
        }
    }

    func testAHelperBoundToTheCountMustTakeTheExpectedCount() throws {
        let dropping = StudioTestContext(
            helpers: [.init(name: "countSelected", callTemplate: "countSelected({{parent_id}})")]
        )
        let operation = count(Self.noneInGrid).bindingHelper("countSelected")
        XCTAssertThrowsError(try xcui([operation], context: dropping)) {
            guard case .invalidArgument(_, "helper", _)? = $0 as? TestCodeGeneratorError else {
                return XCTFail("\($0)")
            }
        }
    }

    // MARK: - Real compilation

    private static let compiled: [StudioToolOperation] = [
        .init(id: "c1", tool: "assert_selected_count", arguments: noneInGrid),
        .init(id: "c2", tool: "assert_selected_count", arguments: twoDays),
        .init(id: "c3", tool: "assert_selected_count", arguments: dayInGrid),
        .init(id: "c4", tool: "assert_selected_count", arguments: ["label": "Tab", "expected": "1"])
    ]

    func testXCUITestCountsCompileUnderSwift6() throws {
        try CompileVerification.verifySwiftCompiles(xcui(Self.compiled), swiftVersion: 6)
    }

    /// Against a SwiftTestCommonsXCUI simulator build that has `waitForSelectedCount`, when one is given.
    func testXCUITestLibraryCountsCompileAgainstTheLibrary() throws {
        guard let modulePath = ProcessInfo.processInfo.environment["TESTCOMMONS_XCUI_MODULE_PATH"] else {
            throw XCTSkip(
                "Set TESTCOMMONS_XCUI_MODULE_PATH to an iOS Simulator build of SwiftTestCommonsXCUI 0.11.0 or later"
            )
        }
        try CompileVerification.verifySwiftCompiles(
            xcui(Self.compiled, shared: true), additionalImportPaths: [modulePath], swiftVersion: 6
        )
    }

    func testComposeCountsCompile() throws {
        try CompileVerification.verifyKotlinCompiles(compose(Self.compiled))
    }

    /// Against KotlinTestCommons 0.5.0, the first release with `assertSelectedCount`.
    func testComposeLibraryCountsCompileAgainstTheLibrary() throws {
        try CompileVerification.verifyKotlinCompiles(compose(Self.compiled, shared: true))
    }

    func testEspressoZeroCountsCompileInBothModes() throws {
        let zero = [Self.compiled[0], count(["id": "day.cell", "parent_id": "calendar.grid", "expected": "0"])]
        try CompileVerification.verifyKotlinCompiles(espresso(zero))
        try CompileVerification.verifyKotlinCompiles(espresso(zero, shared: true))
    }
}

// swiftlint:enable multiline_arguments
