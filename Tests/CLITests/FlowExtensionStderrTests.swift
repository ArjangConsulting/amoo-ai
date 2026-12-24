import AmooCore
import AmooTools
@testable import CLI
import Foundation
import TestCommons
import XCTest

/// An extension that exited non-zero was reported by its exit status alone, without what it wrote to stderr.
final class FlowExtensionStderrTests: XCTestCase {
    private struct Executor: ToolExecutor {
        func execute(toolName _: String, arguments _: [String: String]) async -> ToolResult {
            .success("ok")
        }
    }

    /// An invoker for a real program that runs `script` for `verb` and answers every other verb.
    private func invoker(failingAt verb: String, _ script: String) throws -> ProcessFlowExtensionInvoker {
        let directory = try makeScratchDirectory().url
        let program = directory.appending(path: "amoo-ext-mock")
        try """
        #!/bin/sh
        cat > /dev/null
        if [ "$1" = \(verb) ]; then
          \(script)
          exit 3
        fi
        echo '{"protocol":1,"ok":true,"description":"A stub.","steps":[{"name":"check","description":"Checks."}]}'
        """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return ProcessFlowExtensionInvoker(environment: ["AMOO_EXTENSION_PATH": directory.path])
    }

    private func run(_ invoker: ProcessFlowExtensionInvoker) async throws -> FlowRunResult {
        var context = FlowRunContext(environment: [:])
        context.secrets.register("hunter2")
        context.screenshotCapture = .off
        context.extensions = FlowExtensionSession(invoker: invoker, run: FlowExtensionRun(id: "run-1", platform: "ios"))
        let flow = #"{ "platform": "ios", "steps": [ { "tool": "mock.check" } ] }"#
        return try await runFlowSteps(
            JSONDecoder().decode(TestFlow.self, from: Data(flow.utf8)), executor: Executor(), context: context
        )
    }

    func testEveryVerbsFailureQuotesTheMaskedStderr() async throws {
        for verb in ["describe", "flow_start", "step", "flow_end"] {
            let result = try await run(invoker(failingAt: verb, "echo 'no session for hunter2' >&2"))

            let expected = "amoo-ext-mock \(verb) exited 3: no session for <redacted>"
            let message = verb == "step" ? result.steps.first?.message : result.teardown.first?.message
            XCTAssertEqual(message, expected, verb)
            XCTAssertTrue(result.lines.contains { $0.contains(expected) }, "\(verb): \(result.lines)")
            XCTAssertFalse(result.lines.joined().contains("hunter2"), "\(verb): \(result.lines)")
        }
    }

    /// The secret straddles the cut, so masking after it would leave its end in the message.
    func testALongStderrKeepsItsEndAndIsMaskedBeforeItIsCut() async throws {
        let tail = String(repeating: "x", count: ProcessFlowExtensionInvoker.quotedStderrLength - 4)
        var failing = try invoker(failingAt: "describe", "echo 'start hunter2\(tail)' >&2")
        failing.secrets.register("hunter2")

        do {
            _ = try await failing.invoke(prefix: "mock", verb: "describe", request: .object([:]), timeout: .seconds(10))
            XCTFail("It exited 3.")
        } catch let FlowExtensionError.failed(_, _, exitCode, stderr) {
            XCTAssertEqual(exitCode, 3)
            XCTAssertEqual(stderr, "…ted>" + tail)
        }
    }

    func testASilentFailureStillNamesTheExitCode() async throws {
        let result = try await run(invoker(failingAt: "flow_end", ":"))

        XCTAssertEqual(result.teardown.first?.message, "amoo-ext-mock flow_end exited 3.")
    }
}
