import AmooCore
@testable import AmooTools
import Foundation
import SessionCompiler
import TestCommons
import TestSession
import XCTest

/// A step's resolved target type is recorded beside it, so a flow authored by id still tells the
/// generated test what each element is.
final class TargetElementTypeRecordingTests: XCTestCase {
    func testATapRecordsItsTargetTypeAndThePlanCarriesIt() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let store = FileSessionStore(root: scratch.url.appending(path: "sessions"))
        let manager = SessionManager(bootstrapper: MockSessionBootstrapper(), store: store)
        let session = try await manager.startSession(appID: "com.example.app", platform: .ios)
        let driver = try XCTUnwrap(session.driver as? MockDriver)
        await driver.setElementTypes(["app.toolbar.search": .button, "app.search.query": .textField])
        await driver.setElementToolkitTypes(["app.toolbar.search": "link", "app.search.query": "searchField"])
        await driver.setElementFrames([
            "app.toolbar.search": Rect(x: 10, y: 10, width: 80, height: 40),
            "app.search.query": Rect(x: 10, y: 60, width: 200, height: 40)
        ])
        let executor = DriverToolExecutor(driver: MockDriver(), sessionManager: manager)

        let tap = await executor.execute(toolName: "tap_element", arguments: [
            "session_id": session.id, "id": "app.toolbar.search"
        ])
        XCTAssertFalse(tap.isError, tap.content)
        for tool in ["set_text", "fill_field"] {
            let fill = await executor.execute(toolName: tool, arguments: [
                "session_id": session.id, "id": "app.search.query", "value": "milk"
            ])
            XCTAssertFalse(fill.isError, "\(tool): \(fill.content)")
            XCTAssertEqual(fill.targetElementType, "textField", tool)
            XCTAssertEqual(fill.targetToolkitType, "searchField", tool)
        }
        let back = await executor.execute(toolName: "press_back", arguments: ["session_id": session.id])
        XCTAssertFalse(back.isError, back.content)
        try await manager.endSession(session.id)

        let reloaded = await SessionManager(bootstrapper: MockSessionBootstrapper(), store: store)
            .report(for: session.id)
        let report = try XCTUnwrap(reloaded)
        let recorded = try XCTUnwrap(report.actions.first { $0.toolName == "tap_element" })
        XCTAssertEqual(recorded.targetElementType, "button")
        XCTAssertEqual(recorded.targetToolkitType, "link")
        XCTAssertNil(report.actions.first { $0.toolName == "press_back" }?.targetElementType)
        XCTAssertEqual(report.actions.first { $0.toolName == "fill_field" }?.targetElementType, "textField")

        let plan = try SessionPlanCompiler.compile(report: report, testName: "Typed", testDescription: nil)
        let operation = try XCTUnwrap(plan.studioTest.compiledPlan?.toolOperations?.first { $0.tool == "tap_element" })
        XCTAssertEqual(operation.arguments["element_type"], "button")
        XCTAssertEqual(operation.arguments["toolkit_type"], "link")
    }
}
