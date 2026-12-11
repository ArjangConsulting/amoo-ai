import AmooCore
@testable import AmooTools
import XCTest

/// A step that acts on an element found by text, or taps a screen point, says it will break when the
/// copy, language or layout changes: it names the element's id when it has one, and otherwise asks
/// for one to be added.
final class StableSelectorAdviceTests: XCTestCase {
    private func advice(_ tool: String, _ arguments: [String: String], matchedID: String? = nil) -> String? {
        DriverToolExecutor.stableSelectorAdvice(tool: tool, arguments: arguments, matchedID: matchedID)?.kind
    }

    func testATextSelectorOnAnElementWithAnIDNamesTheID() throws {
        let found = try XCTUnwrap(DriverToolExecutor.stableSelectorAdvice(
            tool: "tap_element", arguments: ["label": "Sign in"], matchedID: "login.submit"
        ))
        XCTAssertEqual(found.kind, "use_id")
        XCTAssertEqual(found.elementID, "login.submit")
        XCTAssertTrue(found.message.contains("id=login.submit"), found.message)
    }

    func testATextSelectorOnAnElementWithoutAnIDAsksForOne() {
        XCTAssertEqual(advice("set_text", ["contains_text": "Email", "value": "a"]), "add_id")
        XCTAssertEqual(advice("scroll_to_element", ["label": "Row 9"]), "add_id")
        XCTAssertEqual(advice("fill_field", ["description": "the email field", "value": "a"]), "add_id")
    }

    func testAScreenPointTapIsFlagged() {
        XCTAssertEqual(advice("tap", ["x": "10", "y": "20"]), "screen_point")
    }

    func testAnIDSelectorAndAnAssertionOnTextAreLeftAlone() {
        XCTAssertNil(advice("tap_element", ["id": "login.submit", "label": "Sign in"], matchedID: "login.submit"))
        XCTAssertNil(advice("assert_visible", ["label": "Results"]))
        XCTAssertNil(advice("wait_for_element", ["label": "Results"]))
    }

    func testTheWarningReachesTheToolResult() async {
        let driver = MockDriver()
        let result = await ToolCatalog(executor: DriverToolExecutor(driver: driver))
            .execute(toolName: "tap", arguments: ["x": "10", "y": "20"])
        XCTAssertFalse(result.isError, result.content)
        XCTAssertTrue(result.content.contains("Tapped a screen point"), result.content)
        XCTAssertEqual(
            result.structuredContent?.objectValue?["selector_advice"]?.objectValue?["kind"],
            .string("screen_point")
        )
    }
}
