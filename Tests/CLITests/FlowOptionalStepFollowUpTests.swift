import AmooTools
@testable import CLI
import XCTest

/// Nothing acts on an optional step's failure, so the flow runs it with the failure follow-up
/// (a system dialog answered and run again, the reads that explain a miss) skipped.
final class FlowOptionalStepFollowUpTests: XCTestCase {
    private actor FollowUpRecorder: ToolExecutor {
        private(set) var skipped: [String: Bool] = [:]

        func execute(toolName: String, arguments: [String: String]) async -> ToolResult {
            skipped[toolName] = FailureFollowUp.skipped
            return .error("\(toolName) missed")
        }
    }

    func testOnlyAnOptionalStepSkipsTheFailureFollowUp() async {
        let executor = FollowUpRecorder()
        var context = FlowRunContext(variables: [:], environment: [:], outputDirectory: nil)
        context.sleep = { _ in }
        let flow = TestFlow(platform: "ios", onError: .continue, steps: [
            .init(tool: "tap_element", optional: true), .init(tool: "assert_visible")
        ])

        _ = await runFlowSteps(flow, executor: executor, context: context)

        let skipped = await executor.skipped
        XCTAssertEqual(skipped["tap_element"], true)
        XCTAssertEqual(skipped["assert_visible"], false)
    }
}
