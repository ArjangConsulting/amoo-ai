@testable import CLI
import Foundation
import StudioProtocol
import TestCommons
import XCTest

/// `generate plan --from-flow --types-from` lends a flow run's recorded element types to the plan,
/// and refuses a report from another version of the flow.
final class GeneratePlanTypesFromTests: XCTestCase {
    private let flow = """
    {
      "platform": "ios",
      "steps": [
        { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
        { "tool": "tap_element", "arguments": { "id": "app.toolbar.search" } },
        { "tool": "set_text", "arguments": { "id": "app.search.query", "value": "milk" } },
        { "tool": "assert_visible", "arguments": { "label": "Results" } },
        { "tool": "fill_field", "arguments": { "id": "app.search.filter", "value": "fresh" } }
      ]
    }
    """

    private func report(_ steps: String) -> String {
        #"{"format_version": 1, "flow": "f.amoo.json", "steps": [\#(steps)]}"#
    }

    private let matching = """
    {"number": 1, "tool": "device_launch_app", "status": "passed"},
    {"number": 2, "tool": "tap_element", "selector": {"id": "app.toolbar.search"}, "element_type": "button",
     "toolkit_type": "link"},
    {"number": 3, "tool": "set_text", "selector": {"id": "app.search.query"}, "element_type": "textField"},
    {"number": 4, "tool": "assert_visible", "selector": {"label": "Results"}},
    {"number": 5, "tool": "fill_field", "selector": {"id": "app.search.filter"}, "element_type": "searchField"}
    """

    private func generate(report json: String) throws -> CLIResult {
        let scratch = try makeScratchDirectory().url
        let flowURL = scratch.appendingPathComponent("search.amoo.json")
        let reportURL = scratch.appendingPathComponent("report.json")
        try Data(flow.utf8).write(to: flowURL)
        try Data(json.utf8).write(to: reportURL)
        return try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: flowURL.path, testName: "Search", typesFromPath: reportURL.path
        ))
    }

    func testRecordedTypesBecomeEachStepsElementType() throws {
        let result = try generate(report: report(matching))
        XCTAssertEqual(result.exitCode, 0, result.output)
        let test = try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
        let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(operations.map { $0.arguments["element_type"] }, ["button", "textField", nil, "searchField"])
        XCTAssertEqual(operations.map { $0.arguments["toolkit_type"] }, ["link", nil, nil, nil])
    }

    func testAStepFromAnotherVersionOfTheFlowIsRefusedByNumber() throws {
        let stale = matching.replacingOccurrences(of: #""id": "app.search.query""#, with: #""id": "app.search.old""#)
        let result = try generate(report: report(stale))
        XCTAssertEqual(result.exitCode, 65, result.output)
        XCTAssertTrue(result.output.contains("Step 3 of"), result.output)
        XCTAssertTrue(result.output.contains("id=app.search.old"), result.output)

        let extra = try generate(report: report(matching + #", {"number": 9, "tool": "press_back"}"#))
        XCTAssertEqual(extra.exitCode, 65, extra.output)
        XCTAssertTrue(extra.output.contains("Step 9 of"), extra.output)
    }

    func testAReportWithoutSelectorsIsRefused() throws {
        let old = #"{"number": 2, "tool": "tap_element", "element_type": "button"}"#
        let result = try generate(report: report(old))
        XCTAssertEqual(result.exitCode, 65, result.output)
        XCTAssertTrue(result.output.contains("records no step selectors"), result.output)
    }

    func testTypesFromNeedsAFlow() {
        XCTAssertThrowsError(try parseGeneratePlanOptions(args: ["--report", "r.json", "--types-from", "x.json"]))
    }
}
