import AmooCore
import AmooTools
@testable import CLI
import Foundation
import XCTest

/// A failed call or flow step says when the companion that served it is older than its sources.
final class StaleCompanionNoteTests: XCTestCase {
    private struct FailingExecutor: ToolExecutor {
        func execute(toolName: String, arguments _: [String: String]) async -> ToolResult {
            guard toolName == "assert_selected" else { return .success("ok") }
            return ToolResult(
                content: "Expected selected.",
                isError: true,
                structuredContent: .object(["failure_kind": .string("assertion_mismatch")])
            )
        }
    }

    private func registry(staleBuild: Bool?) throws -> CompanionRegistry {
        let registry = try CompanionRegistry(directory: makeScratchDirectory().url)
        registry.register(CompanionRegistration(
            pid: getpid(),
            platform: "android",
            deviceID: "emulator-5554",
            port: 22188,
            startedAt: Date(),
            staleBuild: staleBuild
        ))
        return registry
    }

    func testOnlyACompanionStartedStaleHasANote() throws {
        let stale = try registry(staleBuild: true)
        let note = try XCTUnwrap(staleCompanionNote(platform: .android, port: 22188, registry: stale))
        XCTAssertTrue(note.contains("older than its sources"), note)
        XCTAssertTrue(note.contains("amoo companion build --platform android"), note)
        XCTAssertNil(staleCompanionNote(platform: .android, port: 22189, registry: stale), "another companion")
        XCTAssertNil(staleCompanionNote(platform: .ios, port: 22188, registry: stale), "another platform")
        for known in [false, nil] {
            XCTAssertNil(try staleCompanionNote(platform: .android, port: 22188, registry: registry(staleBuild: known)))
        }
    }

    func testAStartRecordsWhetherItsBuildIsStale() throws {
        let registry = try CompanionRegistry(directory: makeScratchDirectory().url)
        let record = registerCompanionProcess(
            platform: .android,
            deviceID: "emulator-5554",
            port: 22188,
            appID: nil,
            registry: registry
        )
        XCTAssertNil(staleCompanionNote(platform: .android, port: 22188, registry: registry), "none launched yet")
        record.noteLaunchedBuild(stale: true)
        XCTAssertNotNil(staleCompanionNote(platform: .android, port: 22188, registry: registry))
        record.remove()
        XCTAssertNil(staleCompanionNote(platform: .android, port: 22188, registry: registry))
    }

    func testTheNoteIsAWarningOnlyOnFailuresTheCompanionServed() {
        let failure = ToolResult(content: "Expected selected.", isError: true)
        let noted = failure.notingStaleCompanion("old", tool: "assert_selected")
        XCTAssertEqual(noted.content, "Expected selected.\n⚠️ old")
        XCTAssertEqual(noted.structuredContent?.objectValue?["warnings"], .array([.string("old")]))
        XCTAssertTrue(noted.isError)

        XCTAssertEqual(failure.notingStaleCompanion(nil, tool: "assert_selected"), failure)
        XCTAssertEqual(failure.notingStaleCompanion("old", tool: "webview_eval"), failure)
        XCTAssertEqual(failure.notingStaleCompanion("old", tool: "mock.start"), failure)
        let passed = ToolResult.success("ok")
        XCTAssertEqual(passed.notingStaleCompanion("old", tool: "assert_selected"), passed)
        let refused = ToolResult(
            content: "Bad argument.",
            isError: true,
            structuredContent: .object(["code": .string("invalid_argument")])
        )
        XCTAssertEqual(refused.notingStaleCompanion("old", tool: "assert_selected"), refused)
        for field in [["verdict": "unknown"], ["dispatch_status": "not_dispatched"]] {
            let unjudged = ToolResult(
                content: "No.", isError: true, structuredContent: .object(field.mapValues(Value.string))
            )
            XCTAssertEqual(unjudged.notingStaleCompanion("old", tool: "tap_element"), unjudged)
        }
    }

    /// Neither step reaches the executor, let alone the companion.
    func testAFlowStepThatFailsBeforeItIsSentDoesNotSayIt() async {
        var context = FlowRunContext(environment: [:])
        context.staleCompanionNote = "The running android companion is older than its sources."
        for step in [
            TestFlow.Step(tool: "assert_selected", arguments: ["id": "${undefined}"]),
            TestFlow.Step(tool: "screenshot", arguments: ["name": "home"])
        ] {
            let result = await runFlowSteps(
                TestFlow(platform: "android", steps: [step]), executor: FailingExecutor(), context: context
            )
            XCTAssertEqual(result.failed, 1)
            XCTAssertFalse(result.lines.joined().contains("older than its sources"), "\(result.lines)")
        }
    }

    /// The executor's own refusal: nothing was launched here to activate.
    func testARefusalByTheExecutorDoesNotSayIt() async {
        struct NoDevice: PlatformDriver {}
        var context = FlowRunContext(environment: [:])
        context.staleCompanionNote = "The running android companion is older than its sources."
        let result = await runFlowSteps(
            TestFlow(platform: "android", steps: [TestFlow.Step(tool: "activate_application")]),
            executor: DriverToolExecutor(driver: NoDevice(), defaultPlatform: .android),
            context: context
        )
        XCTAssertEqual(result.failed, 1)
        XCTAssertFalse(result.lines.joined().contains("older than its sources"), "\(result.lines)")
    }

    func testAFailedFlowStepSaysItAndKeepsItsReason() async {
        var context = FlowRunContext(environment: [:])
        context.staleCompanionNote = "The running android companion is older than its sources."
        let steps = [
            TestFlow.Step(tool: "tap_element", arguments: ["id": "chip"]),
            TestFlow.Step(tool: "assert_selected", arguments: ["id": "chip"])
        ]
        let result = await runFlowSteps(
            TestFlow(platform: "android", steps: steps), executor: FailingExecutor(), context: context
        )

        XCTAssertFalse(result.steps[0].message.contains("older than its sources"))
        XCTAssertTrue(result.steps[1].message.hasPrefix("Expected selected."))
        XCTAssertTrue(result.steps[1].message.contains("older than its sources"))
        XCTAssertTrue(result.lines.contains { $0.contains("✗") && $0.contains("older than its sources") })
        XCTAssertEqual(result.verdictReason, "assertion_mismatch")
    }
}
