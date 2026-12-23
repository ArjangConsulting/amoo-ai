import AmooCore
@testable import AmooTools
import TestSession
import XCTest

/// `session_id` routes a call inside a process that holds sessions; it is not a tool argument, and
/// the verification-coverage arguments and tools are gone.
final class CLIDefinitionTests: XCTestCase {
    /// The tools that take a session id as a real argument: they act on a session itself.
    private let sessionTools: Set = ["end_session", "get_session_report", "compile_session_to_plan", "companion_status"]

    func testNoDeviceToolDeclaresSessionArguments() {
        for definition in ToolCatalog().toolDefinitions() where !sessionTools.contains(definition.name) {
            XCTAssertNil(definition.properties["session_id"], definition.name)
        }
        for definition in ToolCatalog().toolDefinitions() {
            XCTAssertNil(definition.properties["check_id"], definition.name)
        }
        XCTAssertNil(ToolCatalog().toolDefinitions().first { $0.name == "start_session" }?.properties["checks"])
    }

    func testTheCLICatalogIsThePlainCatalogWithoutLongLivedTools() {
        let all = ToolCatalog().toolDefinitions().map(\.name)
        XCTAssertEqual(
            ToolCatalog().cliToolDefinitions().map(\.name),
            all.filter { !ToolCatalog.longLivedOnlyTools.contains($0) }
        )
    }

    func testRemovedToolsAreGoneFromTheCatalog() {
        let names = Set(ToolCatalog().toolNames())
        for removed in ["run_steps", "get_verification_report", "check_id"] {
            XCTAssertFalse(names.contains(removed), removed)
            XCTAssertFalse(ToolCatalog.longLivedOnlyTools.contains(removed), removed)
        }
        XCTAssertTrue(names.contains("get_run_telemetry"))
    }

    func testPreconditionStaysAnAssertionArgument() throws {
        let assertion = try XCTUnwrap(ToolCatalog().toolDefinitions().first { $0.name == "assert_visible" })
        let precondition = try XCTUnwrap(assertion.properties["precondition"])
        XCTAssertEqual(precondition.type, "boolean")
        XCTAssertFalse(precondition.description.contains("coverage"), precondition.description)
        XCTAssertNotNil(ToolCatalog.validateArguments(tool: "assert_visible", arguments: [
            "label": "Done", "precondition": "maybe"
        ]))
        XCTAssertNil(ToolCatalog.validateArguments(tool: "assert_visible", arguments: [
            "label": "Done", "precondition": "true"
        ]))
    }

    func testDeviceSupportDoesNotPromiseAConnectedFoldable() throws {
        for platform in [Platform.ios, .android, .macos] {
            let result = try CapabilityDiscovery.query(platform: platform)
            let support = try XCTUnwrap(result.objectValue?["device_support"]?.objectValue)
            XCTAssertEqual(support["set_posture"], .string(platform == .macos ? "unsupported" : "conditional"))
            XCTAssertEqual(result.objectValue?["assertions"]?.objectValue?["assert_posture"], support["get_posture"])
            XCTAssertEqual(support["screen_state"], .string(platform == .android ? "supported" : "unsupported"))
        }
    }

    func testCapabilitiesForAToolOmitSessionArguments() throws {
        let value = try CapabilityDiscovery.query(tool: "assert_visible")
        let properties = value.objectValue?["arguments"]?.objectValue?["properties"]?.objectValue ?? [:]
        XCTAssertNotNil(properties["label"])
        XCTAssertNil(properties["session_id"])
        XCTAssertNil(properties["check_id"])
        let capabilities = ToolCatalog().toolDefinitions().first { $0.name == "get_capabilities" }
        XCTAssertNil(capabilities?.properties["session_id"])
        XCTAssertFalse(capabilities?.description.contains("session_id") ?? true)
    }

    func testCallingRemovedToolsIsAnUnknownTool() async {
        let executor = DriverToolExecutor(driver: MockDriver())
        for removed in ["check_id", "run_steps", "get_verification_report"] {
            let result = await ToolCatalog(executor: executor).execute(toolName: removed, arguments: [:])
            XCTAssertTrue(result.isError, removed)
            XCTAssertEqual(result.structuredContent?.objectValue?["code"]?.stringValue, "unknown_tool", removed)
            XCTAssertTrue(result.content.hasPrefix("Unknown tool: \(removed)."), result.content)
            XCTAssertFalse(result.content.contains("MCP"), result.content)
        }
    }

    func testRemovedArgumentsAreUnknownArguments() async {
        let driver = MockDriver()
        let executor = DriverToolExecutor(driver: driver)
        for key in ["check_id", "session_id"] {
            let result = await executor.execute(toolName: "assert_visible", arguments: ["label": "Done", key: "x"])
            XCTAssertEqual(result.structuredContent?.objectValue?["code"]?.stringValue, "invalid_argument", key)
            XCTAssertTrue(result.content.contains("Unknown argument for assert_visible: \(key)."), result.content)
        }
        let calls = await driver.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testStartSessionRefusesChecks() async {
        let executor = DriverToolExecutor(
            driver: MockDriver(), sessionManager: SessionManager(bootstrapper: MockSessionBootstrapper())
        )
        let result = await executor.execute(toolName: "start_session", arguments: [
            "app_id": "com.example.app", "checks": "[\"navigation\"]"
        ])
        XCTAssertEqual(result.structuredContent?.objectValue?["code"]?.stringValue, "invalid_argument")
        XCTAssertTrue(result.content.contains("Unknown argument for start_session: checks."), result.content)
    }

    func testAProcessThatHoldsSessionsRoutesBySessionID() async throws {
        let bootstrapper = MockSessionBootstrapper()
        let manager = SessionManager(bootstrapper: bootstrapper)
        let defaultDriver = MockDriver()
        let executor = DriverToolExecutor(driver: defaultDriver, sessionManager: manager)
        let started = await executor.execute(toolName: "start_session", arguments: ["app_id": "com.example.app"])
        let id = try XCTUnwrap(started.structuredContent?.objectValue?["session_id"]?.stringValue)

        let result = await executor.execute(toolName: "tap", arguments: ["x": "1", "y": "2", "session_id": id])

        XCTAssertFalse(result.isError, result.content)
        let defaultCalls = await defaultDriver.calls
        XCTAssertTrue(defaultCalls.isEmpty)
        let report = await manager.report(for: id)
        XCTAssertEqual(report?.actions.map(\.toolName), ["tap"])
    }

    func testTheReworkedErrorsDoNotMentionMCP() async {
        let executor = DriverToolExecutor(
            driver: MockDriver(), sessionManager: SessionManager(bootstrapper: MockSessionBootstrapper())
        )
        let result = await executor.execute(toolName: "tap", arguments: ["x": "1", "y": "2", "session_id": "gone"])
        XCTAssertEqual(result.structuredContent?.objectValue?["code"]?.stringValue, "session_not_found")
        XCTAssertFalse(result.content.contains("MCP"), result.content)
        XCTAssertTrue(result.content.contains("amoo env up"), result.content)

        for definition in ToolCatalog().toolDefinitions() {
            XCTAssertFalse(definition.description.contains("MCP"), definition.name)
        }
    }
}
