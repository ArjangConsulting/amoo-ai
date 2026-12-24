import AmooCore
import AmooTools
@testable import CLI
import Foundation
import XCTest

/// A step's result had its secrets masked, but what an extension said at `flow_end` was reported and
/// printed as it came.
final class FlowTeardownSecretTests: XCTestCase {
    private let secret = "hunter2"

    private struct Invoker: FlowExtensionInvoking {
        var endReply: [String: Value]
        var endError: FlowExtensionError?

        func invoke(prefix _: String, verb: String, request _: Value, timeout _: Swift.Duration) async throws -> Value {
            guard verb == "flow_end" else {
                return .object([
                    "protocol": .int(1), "ok": .bool(true), "description": .string("A stub."),
                    "steps": describedSteps([])
                ])
            }
            if let endError { throw endError }
            return .object(endReply)
        }
    }

    private struct Executor: ToolExecutor {
        func execute(toolName _: String, arguments _: [String: String]) async -> ToolResult {
            .success("ok")
        }
    }

    /// The teardown note as `report.json` holds it, once neither the report nor the output has the secret.
    private func maskedNote(_ invoker: any FlowExtensionInvoking) async throws -> [String: Any] {
        var context = FlowRunContext(environment: [:])
        context.secrets.register(secret)
        context.extensions = FlowExtensionSession(invoker: invoker, run: FlowExtensionRun(id: "run-1", platform: "ios"))
        let flow = try JSONDecoder().decode(
            TestFlow.self,
            from: Data(#"{ "platform": "ios", "extensions": ["mock"], "steps": [ { "tool": "press_back" } ] }"#.utf8)
        )

        let result = await runFlowSteps(flow, executor: Executor(), context: context)

        let report = FlowReport(
            flow: "/f.amoo.json",
            platform: "ios",
            deviceID: "D1",
            port: 1,
            result: result,
            elapsedMilliseconds: 1
        )
        let data = try JSONEncoder().encode(report)
        let text = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        XCTAssertFalse(text.contains(secret), text)
        XCTAssertFalse(result.lines.joined().contains(secret), "\(result.lines)")
        XCTAssertTrue(result.lines.last?.contains("<redacted>") == true, "\(result.lines)")
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap((written["teardown"] as? [[String: Any]])?.first)
    }

    func testAFailedEndsMessageAndFailureKindAreMasked() async throws {
        let note = try await maskedNote(Invoker(endReply: [
            "protocol": .int(1),
            "ok": .bool(false),
            "message": .string("hunter2 is signed in"),
            "result": .object(["failure_kind": .string("open_for_hunter2")])
        ]))

        XCTAssertEqual(note["message"] as? String, "<redacted> is signed in")
        XCTAssertEqual(note["failure_kind"] as? String, "open_for_<redacted>")
    }

    func testANoteFromACleanEndIsMasked() async throws {
        let note = try await maskedNote(Invoker(endReply: [
            "protocol": .int(1), "ok": .bool(true), "message": .string("released hunter2")
        ]))

        XCTAssertEqual(note["message"] as? String, "released <redacted>")
    }

    /// An extension that fails to answer leaves amoo's own error, which can quote its stderr.
    func testTheErrorOfAnExtensionThatFailsToEndIsMasked() async throws {
        let note = try await maskedNote(Invoker(endReply: [:], endError: .failed(
            executable: "amoo-ext-mock", verb: "flow_end", exitCode: 3, stderr: "cannot sign out hunter2"
        )))

        XCTAssertEqual(note["message"] as? String, "amoo-ext-mock flow_end exited 3: cannot sign out <redacted>")
    }
}
