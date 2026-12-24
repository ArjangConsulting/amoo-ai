import AmooCore
import AmooTools
@testable import CLI
import Foundation
import TestSession
import XCTest

/// What an extension says is masked for every verb where its reply arrives, before anything can log it.
/// What it hands to the run is not.
final class FlowExtensionMaskingTests: XCTestCase {
    /// Quotes `hunter2` in every field of every reply, and refuses `refusing`.
    private actor QuotingInvoker: FlowExtensionInvoking {
        private(set) var states: [Value?] = []
        private let refusing: String

        init(refusing verb: String) {
            refusing = verb
        }

        func invoke(prefix _: String, verb: String, request: Value, timeout _: Swift.Duration) async throws -> Value {
            states.append(request.objectValue?["state"])
            return .object([
                "protocol": .int(1),
                "ok": .bool(verb != refusing),
                "description": .string("Knows hunter2."),
                "steps": describedSteps(["check"]),
                "message": .string("\(verb) got hunter2"),
                "result": .object(["failure_kind": .string("hunter2_rejected"), "seen": .array([.string("hunter2")])]),
                "state": .object(["key": .string("hunter2")]),
                "vars": .object(["key": .string("hunter2")]),
                "launch_environment": .object(["KEY": .string("hunter2")])
            ])
        }
    }

    private func session(refusing verb: String) async -> (FlowExtensionSession, QuotingInvoker) {
        let invoker = QuotingInvoker(refusing: verb)
        let session = FlowExtensionSession(invoker: invoker, run: FlowExtensionRun(id: "run-1", platform: "ios"))
        var secrets = ArtifactRedactor()
        secrets.register("hunter2")
        await session.maskReplies(with: secrets)
        return (session, invoker)
    }

    /// The error is logged as it is thrown.
    func testARefusedFlowStartDoesNotQuoteTheValueInItsError() async {
        let (session, _) = await session(refusing: "flow_start")
        do {
            try await session.start(prefixes: ["mock"], steps: [], variables: [:], interruption: FlowInterruption())
            XCTFail("It refused.")
        } catch {
            XCTAssertTrue("\(error)".contains("flow_start got <redacted>"), "\(error)")
            XCTAssertFalse(String(reflecting: error.underlying).contains("hunter2"))
        }
    }

    func testStepAndEndAreMaskedButWhatTheRunUsesIsNot() async throws {
        let (session, invoker) = await session(refusing: "flow_end")
        try await session.start(prefixes: ["mock"], steps: [], variables: [:], interruption: FlowInterruption())

        let tool = try XCTUnwrap(FlowExtensionTool(toolName: "mock.check"))
        let step = await session.runStep(tool, name: nil, number: 1, arguments: .object([:]))
        XCTAssertEqual(step.content, "step got <redacted>")
        XCTAssertEqual(step.structuredContent?.objectValue?["seen"], .array([.string("<redacted>")]))
        let notes = await session.end(verdict: .pass, interruption: FlowInterruption())
        XCTAssertEqual(notes.map(\.message), ["flow_end got <redacted>"])

        let variables = await session.variables
        XCTAssertEqual(variables, ["key": "hunter2"])
        let environment = await session.launchEnvironment
        XCTAssertEqual(environment, ["KEY": "hunter2"])
        let states = await invoker.states
        XCTAssertEqual(states.last, .object(["key": .string("hunter2")]))
    }
}
