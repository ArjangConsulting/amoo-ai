// swiftlint:disable multiline_arguments
import AmooCore
@testable import AmooTools
import Foundation
@testable import SessionCompiler
import StudioProtocol
import TestSession
import XCTest

/// `assert_selected_count`: waits for its scope, then counts selected candidates exactly as the
/// device reports them.
final class AssertSelectedCountTests: XCTestCase {
    private static let gridID = "calendar.grid"

    private func day(_ number: Int, selected: Bool?) -> ElementInfo {
        ElementInfo(
            id: "day.\(number)", label: "\(number)", type: .button,
            frame: Rect(x: Double(number) * 50, y: 100, width: 40, height: 40), isSelected: selected
        )
    }

    private func grid(
        selected: Set<Int> = [],
        days: Int = 4,
        appearAfterQueries: Int = 0,
        unreported: Set<Int> = []
    ) -> GridDriver {
        let elements = (1 ... days).map { day($0, selected: unreported.contains($0) ? nil : selected.contains($0)) }
        return GridDriver(elements, parentID: Self.gridID, appearAfterQueries: appearAfterQueries)
    }

    private func run(
        _ arguments: [String: String],
        driver: GridDriver,
        timeoutMS: String = "50"
    ) async -> ToolResult {
        await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_selected_count",
            arguments: arguments.merging(["timeout_ms": timeoutMS]) { current, _ in current }
        )
    }

    private func fields(_ result: ToolResult) -> [String: Value] {
        result.structuredContent?.objectValue ?? [:]
    }

    // MARK: - Counting

    func testZeroSelectedPassesWhenTheScopeIsPresentAndNothingIsSelected() async {
        let result = await run(["parent_id": Self.gridID, "expected": "0"], driver: grid())
        XCTAssertFalse(result.isError, result.content)
        let values = fields(result)
        XCTAssertEqual(values["passed"], .bool(true))
        XCTAssertEqual(values["observed_count"], .int(0))
        XCTAssertEqual(values["candidates"], .int(4))
    }

    func testANonZeroCountPassesAndListsTheSelectedElements() async {
        let result = await run(["parent_id": Self.gridID, "expected": "2"], driver: grid(selected: [1, 3]))
        XCTAssertFalse(result.isError, result.content)
        let values = fields(result)
        XCTAssertEqual(values["observed_count"], .int(2))
        XCTAssertEqual(values["selected_truncated"], .bool(false))
        XCTAssertEqual(values["decided_by"], .array([.string("selected")]))
        XCTAssertEqual(
            values["selected"],
            .array([
                .object(["id": .string("day.1"), "label": .string("1")]),
                .object(["id": .string("day.3"), "label": .string("3")])
            ])
        )
    }

    func testAMismatchFailsNamingBothCountsAndTheSelectedElements() async {
        let result = await run(["parent_id": Self.gridID, "expected": "0"], driver: grid(selected: [2]))
        XCTAssertTrue(result.isError)
        let values = fields(result)
        XCTAssertEqual(values["passed"], .bool(false))
        XCTAssertEqual(values["failure_kind"], .string("assertion_mismatch"))
        XCTAssertEqual(values["expected"], .int(0))
        XCTAssertEqual(values["observed_count"], .int(1))
        XCTAssertEqual(values["candidates"], .int(4))
        XCTAssertEqual(values["selector"], .string("parent_id=\(Self.gridID)"))
        XCTAssertTrue(result.content.contains("expected 0 selected"), result.content)
        XCTAssertTrue(result.content.contains("observed 1 selected of 4 candidates"), result.content)
    }

    func testTheSelectedListIsCappedButTheCountIsExact() async {
        let all = Set(1 ... 15)
        let result = await run(["parent_id": Self.gridID, "expected": "15"], driver: grid(selected: all, days: 15))
        XCTAssertFalse(result.isError, result.content)
        let values = fields(result)
        XCTAssertEqual(values["observed_count"], .int(15))
        XCTAssertEqual(values["selected_truncated"], .bool(true))
        XCTAssertEqual(values["selected"]?.arrayValue?.count, DriverToolExecutor.selectedCountListLimit)
    }

    func testConstraintsNarrowTheCandidatesAndMustAllMatch() async {
        let driver = grid(selected: [1, 2])
        let one = await run(["contains_text": "1", "expected": "1"], driver: driver)
        XCTAssertFalse(one.isError, one.content)
        let none = await run(["id": "day.1", "label": "2", "expected": "0"], driver: driver)
        XCTAssertTrue(none.isError, "id and label disagree, so no element is a candidate")
        XCTAssertEqual(fields(none)["observed"], .string("no_candidates"))
    }

    func testItKeepsCountingUntilALateSelectionMakesTheCountMatch() async {
        let driver = grid(selected: [1], appearAfterQueries: 0)
        await driver.select(day: 2, afterQueries: 3)
        let result = await run(["parent_id": Self.gridID, "expected": "2"], driver: driver, timeoutMS: "3000")
        XCTAssertFalse(result.isError, result.content)
    }

    // MARK: - Waiting for the scope

    func testItWaitsForTheScopeToAppearAndThenCounts() async {
        let driver = grid(selected: [2], appearAfterQueries: 3)
        let result = await run(["parent_id": Self.gridID, "expected": "1"], driver: driver, timeoutMS: "3000")
        XCTAssertFalse(result.isError, result.content)
        let queries = await driver.queryCount
        XCTAssertGreaterThanOrEqual(queries, 3, "it must have polled while the scope was missing")
    }

    func testAScopeThatNeverAppearsFailsEvenForZero() async {
        let driver = grid(appearAfterQueries: .max)
        let result = await run(["parent_id": Self.gridID, "expected": "0"], driver: driver)
        XCTAssertTrue(result.isError, "an unloaded screen must not satisfy a count of zero")
        let values = fields(result)
        XCTAssertEqual(values["failure_kind"], .string("selector_miss"))
        XCTAssertEqual(values["observed"], .string("no_candidates"))
        XCTAssertEqual(values["resolution_failed"], .bool(true))
        XCTAssertEqual(values["scope_status"], .string("parent_not_found"))
        XCTAssertTrue(result.content.contains("never appeared"), result.content)
        XCTAssertTrue(result.content.contains("parent_id=\(Self.gridID)"), result.content)
    }

    func testASelectorThatMatchesNothingFailsAsAMissingScope() async {
        let result = await run(["id": "day.99", "expected": "0"], driver: grid())
        XCTAssertTrue(result.isError)
        let values = fields(result)
        XCTAssertEqual(values["failure_kind"], .string("selector_miss"))
        XCTAssertEqual(values["scope_status"], .string("no_candidates"))
        XCTAssertTrue(result.content.contains("nothing to count"), result.content)
    }

    func testAParentWithNoDescendantsFailsAsAMissingScopeNotAsZero() async {
        let driver = GridDriver([], parentID: Self.gridID, appearAfterQueries: 0)
        let result = await run(["parent_id": Self.gridID, "expected": "0"], driver: driver)
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields(result)["observed"], .string("no_candidates"))
    }

    func testATinyTimeoutStillQueriesTheDeviceOnce() async {
        let result = await run(["parent_id": Self.gridID, "expected": "0"], driver: grid(), timeoutMS: "1")
        XCTAssertFalse(result.isError, "a 1ms deadline must not expire before the device was asked: \(result.content)")
    }

    // MARK: - Unreported state and ambiguity

    func testACandidateWithNoReportedStateIsAnErrorNotAnUnselectedElement() async {
        let driver = grid(selected: [], unreported: [3])
        let result = await run(["parent_id": Self.gridID, "expected": "0"], driver: driver)
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields(result)["code"], .string("selected_state_unsupported"))
        XCTAssertTrue(result.content.contains("day.3"), result.content)
        XCTAssertTrue(result.content.contains("never counted as unselected"), result.content)
    }

    func testAParentMatchingSeveralElementsIsAmbiguousNotMerged() async {
        let driver = GridDriver(
            [day(1, selected: true)], parentID: Self.gridID, appearAfterQueries: 0, duplicateParent: true
        )
        let result = await run(["parent_id": Self.gridID, "expected": "1"], driver: driver)
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields(result)["code"], .string("ambiguous_selector"))
    }

    func testRepeatedElementsAreCountedAsTheDeviceReportsThem() async {
        let twin = day(1, selected: true)
        let driver = GridDriver([twin, twin, day(2, selected: false)], parentID: Self.gridID, appearAfterQueries: 0)
        let result = await run(["parent_id": Self.gridID, "expected": "2"], driver: driver)
        XCTAssertFalse(result.isError, "no de-duplication: both reports of the day count. \(result.content)")
        XCTAssertEqual(fields(result)["candidates"], .int(3))
    }

    func testAScopeThatCannotBeAppliedIsAnErrorNotAnUnscopedCount() async {
        let driver = GridDriver([day(1, selected: true)], parentID: nil, appearAfterQueries: 0)
        let result = await run(["parent_id": Self.gridID, "expected": "1"], driver: driver)
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields(result)["code"], .string("scope_unavailable"))
    }

    // MARK: - Arguments

    func testInvalidArgumentsAreRejectedBeforeTheDeviceIsAsked() async {
        let driver = grid()
        let cases: [([String: String], String)] = [
            (["expected": "0"], "parent_id"),
            (["parent_id": Self.gridID], "expected"),
            (["parent_id": Self.gridID, "expected": "-1"], "expected"),
            (["parent_id": Self.gridID, "expected": "two"], "expected"),
            (["parent_id": Self.gridID, "expected": "true"], "expected"),
            (["parent_id": Self.gridID, "expected": "1", "description": "the days"], "description"),
            (["parent_id": Self.gridID, "expected": "1", "index": "0"], "index"),
            (["parent_id": Self.gridID, "expected": "1", "first": "true"], "first")
        ]
        for (arguments, argument) in cases {
            let result = await run(arguments, driver: driver)
            XCTAssertTrue(result.isError, "\(arguments)")
            XCTAssertEqual(fields(result)["code"], .string("invalid_argument"), "\(arguments)")
            XCTAssertEqual(fields(result)["argument"], .string(argument), "\(arguments)")
        }
        let queries = await driver.queryCount
        XCTAssertEqual(queries, 0)
    }

    func testTheToolIsAdvertisedWithoutTheGuessingAndPickingArguments() throws {
        let definitions = Dictionary(uniqueKeysWithValues: ToolCatalog().toolDefinitions().map { ($0.name, $0) })
        let tool = try XCTUnwrap(definitions["assert_selected_count"])
        for property in [
            "id", "label", "contains_text", "parent_id", "expected", "timeout_ms", "precondition"
        ] {
            XCTAssertNotNil(tool.properties[property], property)
        }
        for property in ["description", "index", "first", "session_id"] {
            XCTAssertNil(tool.properties[property], property)
        }
        XCTAssertEqual(tool.required, ["expected"])
        XCTAssertEqual(tool.properties["expected"]?.type, "integer")
    }

    // MARK: - Code generation

    private func compile(_ arguments: [String: String]) throws -> CompileSessionToPlanResult {
        let action = SessionAction(
            timestamp: Date(), toolName: "assert_selected_count",
            arguments: arguments, result: "ok", isError: false, intent: .assertion
        )
        let report = SessionReport(
            sessionID: "s", appID: "com.example", deviceID: "d", platform: "ios",
            startedAt: Date(), endedAt: Date(), durationSeconds: 1, actionCount: 1, errorCount: 0,
            isActive: false, actions: [action]
        )
        return try SessionPlanCompiler.compile(report: report, testName: "Count", testDescription: nil)
    }

    func testTheCountCompilesIntoAPlanStepWithEveryConstraintAndItsWait() throws {
        let compiled = try compile([
            "parent_id": Self.gridID, "contains_text": "Day", "expected": " 02", "timeout_ms": "3000"
        ])
        let operation = try XCTUnwrap(compiled.studioTest.compiledPlan?.toolOperations?.first)
        XCTAssertEqual(operation.tool, "assert_selected_count")
        XCTAssertEqual(
            operation.arguments,
            ["parent_id": Self.gridID, "contains_text": "Day", "expected": "2", "timeout_ms": "3000"]
        )
        XCTAssertTrue(compiled.studioTest.compiledPlan?.excludedWarnings.isEmpty ?? false, "generation is not blocked")
        let preserved = try XCTUnwrap(compiled.warnings.first { $0.category == .assertionPreserved })
        XCTAssertEqual(preserved.kind, .preserved)
        XCTAssertEqual(preserved.state, "expected selected_count=2")
        XCTAssertEqual(preserved.selector, "contains_text=Day, parent_id=\(Self.gridID)")
        XCTAssertEqual(
            preserved.reason,
            "explicit assertion carried into the plan as 'assert_selected_count' (expected selected_count=2)"
                + " with every selector constraint"
        )
        let step = try XCTUnwrap(compiled.studioTest.steps.first)
        XCTAssertEqual(step.instruction, "Assert 2 element(s) matching 'Day' inside '\(Self.gridID)' are selected.")
    }

    func testAParentAloneIsAScopeAndZeroIsKept() throws {
        let compiled = try compile(["parent_id": Self.gridID, "expected": "0"])
        let operation = try XCTUnwrap(compiled.studioTest.compiledPlan?.toolOperations?.first)
        XCTAssertEqual(operation.arguments, ["parent_id": Self.gridID, "expected": "0"])
    }

    /// Nothing that would make the count mean something else reaches the plan: it is reported as an
    /// unsupported assertion, which blocks generation, never weakened.
    func testAnUnreadableCountOrAGuessIsReportedAssertionUnsupported() throws {
        let invalid: [[String: String]] = [
            ["parent_id": Self.gridID],
            ["parent_id": Self.gridID, "expected": "-1"],
            ["parent_id": Self.gridID, "expected": "two"],
            ["parent_id": Self.gridID, "expected": "0", "description": "days"],
            ["parent_id": Self.gridID, "expected": "0", "index": "1"],
            ["parent_id": Self.gridID, "expected": "0", "first": "true"],
            ["expected": "0"]
        ]
        for arguments in invalid {
            let compiled = try compile(arguments)
            XCTAssertTrue(
                (compiled.studioTest.compiledPlan?.toolOperations ?? []).isEmpty,
                "never a weaker operation: \(arguments)"
            )
            let warning = try XCTUnwrap(compiled.warnings.first, "\(arguments)")
            XCTAssertEqual(warning.kind, .excluded, "\(arguments)")
            XCTAssertEqual(warning.category, .assertionUnsupported, "\(arguments)")
            XCTAssertTrue(warning.reason.contains("assert_selected_count"), warning.reason)
            XCTAssertFalse(compiled.studioTest.compiledPlan?.excludedWarnings.isEmpty ?? true, "blocks generation")
        }
    }
}

/// A grid of cells under one container, answering queries the way the companions do. The cells can
/// be made to appear only after some queries, and one to become selected later, to model a screen
/// that is still loading.
actor GridDriver: PlatformDriver {
    private var elements: [ElementInfo]
    private let parentID: String?
    private let appearAfterQueries: Int
    private let duplicateParent: Bool
    private var selectLater: (id: String, queries: Int)?
    private(set) var queryCount = 0

    init(
        _ elements: [ElementInfo],
        parentID: String?,
        appearAfterQueries: Int,
        duplicateParent: Bool = false
    ) {
        self.elements = elements
        self.parentID = parentID
        self.appearAfterQueries = appearAfterQueries
        self.duplicateParent = duplicateParent
    }

    /// Makes `day.<day>` selected from query number `afterQueries` on.
    func select(day: Int, afterQueries: Int) {
        selectLater = ("day.\(day)", afterQueries)
    }

    private var present: Bool {
        queryCount >= appearAfterQueries
    }

    func getViewHierarchy(appID _: String?) async throws -> ViewNode {
        guard let parentID else { throw AmooError.notImplemented("getViewHierarchy") }
        queryCount += 1
        guard present else { return ViewNode(id: "root") }
        let children = elements.map {
            ViewNode(id: $0.id, label: $0.label, type: $0.type, frame: $0.frame)
        }
        let frame = Rect(x: 0, y: 0, width: 400, height: 800)
        var parents = [ViewNode(id: parentID, frame: frame, children: children)]
        if duplicateParent {
            parents.append(ViewNode(id: parentID, frame: frame))
        }
        return ViewNode(id: "root", children: parents)
    }

    func findElements(_ selector: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
        queryCount += 1
        guard present else { return [] }
        if let selectLater, queryCount >= selectLater.queries {
            elements = elements.map { element in
                var copy = element
                if copy.id == selectLater.id {
                    copy.isSelected = true
                }
                return copy
            }
        }
        return elements.filter { element in
            (selector.id.map { element.id == $0 } ?? true)
                && (selector.label.map { element.label == $0 } ?? true)
                && (selector.containsText.map { element.label.contains($0) } ?? true)
        }
    }
}

// swiftlint:enable multiline_arguments
