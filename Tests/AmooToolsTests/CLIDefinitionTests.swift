import AmooCore
@testable import AmooTools
import XCTest

/// `amoo device` and `amoo flow` run one call per process, so the arguments that name a session or a
/// check declared in one are hidden from their view of the catalog while in-process callers keep them.
final class CLIDefinitionTests: XCTestCase {
    func testTheCLICatalogHasNoSessionArguments() {
        for definition in ToolCatalog().cliToolDefinitions() where !definition.required.contains("session_id") {
            XCTAssertNil(definition.properties["session_id"], definition.name)
            XCTAssertNil(definition.properties["check_id"], definition.name)
        }
        let assertion = ToolCatalog().cliToolDefinition(named: "assert_visible")
        XCTAssertNotNil(assertion?.properties["label"])
        XCTAssertNil(assertion?.properties["check_id"])
    }

    func testTheInProcessCatalogKeepsThemForSessions() {
        let assertion = ToolCatalog().toolDefinitions().first { $0.name == "assert_visible" }
        XCTAssertNotNil(assertion?.properties["session_id"])
        XCTAssertNotNil(assertion?.properties["check_id"])
    }

    func testNoToolIsNamedCheckID() {
        XCTAssertFalse(ToolCatalog().toolNames().contains("check_id"))
        XCTAssertFalse(ToolCatalog().cliToolDefinitions().map(\.name).contains("check_id"))
    }

    func testCapabilitiesForAToolOmitSessionArguments() throws {
        let value = try CapabilityDiscovery.query(tool: "assert_visible")
        let properties = value.objectValue?["arguments"]?.objectValue?["properties"]?.objectValue ?? [:]
        XCTAssertNotNil(properties["label"])
        XCTAssertNil(properties["session_id"])
        XCTAssertNil(properties["check_id"])
        let catalog = ToolCatalog().cliToolDefinitions().first { $0.name == "get_capabilities" }
        XCTAssertNil(catalog?.properties["session_id"])
        XCTAssertFalse(catalog?.description.contains("session_id") ?? true)
    }

    func testCallingCheckIDIsAnUnknownToolWithAHint() async {
        let executor = DriverToolExecutor(driver: MockDriver())
        let result = await ToolCatalog(executor: executor).execute(toolName: "check_id", arguments: [:])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.hasPrefix("Unknown tool: check_id."), result.content)
        XCTAssertTrue(result.content.contains("assertion's own result"), result.content)
        XCTAssertFalse(result.content.contains("MCP"), result.content)
    }

    func testTheReworkedErrorsDoNotMentionMCP() async {
        let executor = DriverToolExecutor(driver: MockDriver())
        let result = await executor.execute(toolName: "tap", arguments: ["x": "1", "y": "2", "session_id": "gone"])
        XCTAssertEqual(result.structuredContent?.objectValue?["code"]?.stringValue, "session_not_found")
        XCTAssertFalse(result.content.contains("MCP"), result.content)
        XCTAssertTrue(result.content.contains("amoo env up"), result.content)

        for definition in ToolCatalog().toolDefinitions() {
            XCTAssertFalse(definition.description.contains("MCP"), definition.name)
        }
    }
}
