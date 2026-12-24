import AmooTools
@testable import CLI
import XCTest

/// A flow's report.json records the type of the element each single-target step resolved to.
final class FlowElementTypeRecordTests: XCTestCase {
    private actor TypedExecutor: ToolExecutor {
        func execute(toolName: String, arguments _: [String: String]) async -> ToolResult {
            var result = ToolResult.success("\(toolName) done")
            result.targetElementType = toolName == "tap_element" ? "button" : nil
            result.targetToolkitType = toolName == "tap_element" ? "link" : nil
            return result
        }
    }

    func testAStepRecordsItsTargetTypeAsElementType() async throws {
        var context = FlowRunContext(variables: [:], environment: [:], outputDirectory: nil)
        context.sleep = { _ in }
        let flow = TestFlow(platform: "ios", steps: [
            .init(tool: "tap_element", arguments: ["id": "app.toolbar.search"]), .init(tool: "press_back")
        ])

        let result = await runFlowSteps(flow, executor: TypedExecutor(), context: context)

        XCTAssertEqual(result.steps.map(\.elementType), ["button", nil])
        XCTAssertEqual(result.steps.map(\.selector), [["id": "app.toolbar.search"], nil])
        let encoded = try XCTUnwrap(String(bytes: JSONEncoder().encode(result.steps[0]), encoding: .utf8))
        XCTAssertTrue(encoded.contains(#""element_type":"button""#), encoded)
        XCTAssertTrue(encoded.contains(#""toolkit_type":"link""#), encoded)
        let untyped = try XCTUnwrap(String(bytes: JSONEncoder().encode(result.steps[1]), encoding: .utf8))
        XCTAssertFalse(untyped.contains("element_type"), untyped)
    }
}
