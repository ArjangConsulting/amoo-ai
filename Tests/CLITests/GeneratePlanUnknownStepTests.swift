@testable import CLI
import XCTest

final class GeneratePlanUnknownStepTests: XCTestCase {
    func testNamesUnknownToolsAndArgumentsAndAcceptsKnownSteps() throws {
        let flow = try JSONDecoder().decode(TestFlow.self, from: Data("""
        {"platform": "ios", "steps": [
          {"tool": "tap_element", "arguments": {"id": "a"}},
          {"tool": "tap_elemnt", "arguments": {"id": "a"}},
          {"tool": "scroll_to_element", "arguments": {"id": "a", "timeout_ms": "20000"}}
        ]}
        """.utf8))

        let refusal = try XCTUnwrap(unknownFlowToolRefusal(flow))

        XCTAssertEqual(refusal.exitCode, 65)
        XCTAssertTrue(refusal.output.contains("Step 2: unknown tool 'tap_elemnt'"), refusal.output)
        XCTAssertTrue(refusal.output.contains("Step 3: "), refusal.output)
        XCTAssertFalse(refusal.output.contains("Step 1"), refusal.output)
    }
}
