import AmooCore
import AmooTools
@testable import CLI
import Foundation
import TestCommons
import XCTest

/// The flow-extension hook: `prefix.step` tools go to `amoo-ext-<prefix>`, which is described and
/// started before the first step, gets each of its steps, and is ended after the last one.
final class FlowExtensionTests: XCTestCase {
    private actor FakeInvoker: FlowExtensionInvoking {
        private(set) var calls: [(verb: String, request: Value)] = []
        private(set) var timeouts: [Swift.Duration] = []
        private let steps: Value
        private let failingSteps: Set<String>
        private let protocolVersion: Int
        private let endReply: Value
        private let startFailures: [String: String]
        private let stepReply: Value?

        init(
            steps: Value = describedSteps(["select_variant", "assert_request"]),
            failingSteps: Set<String> = [],
            protocolVersion: Int = 1,
            endReply: Value = .object(["protocol": .int(1), "ok": .bool(true)]),
            startFailures: [String: String] = [:],
            stepReply: Value? = nil
        ) {
            self.steps = steps
            self.failingSteps = failingSteps
            self.protocolVersion = protocolVersion
            self.endReply = endReply
            self.startFailures = startFailures
            self.stepReply = stepReply
        }

        func invoke(prefix: String, verb: String, request: Value, timeout: Swift.Duration) async throws -> Value {
            timeouts.append(timeout)
            calls.append((verb, request))
            let fields = request.objectValue ?? [:]
            switch verb {
            case "describe":
                return .object([
                    "protocol": .int(protocolVersion), "description": .string("A stub."), "steps": steps
                ])
            case "flow_start":
                if let message = startFailures[prefix] {
                    return .object(["protocol": .int(1), "ok": .bool(false), "message": .string(message)])
                }
                return .object([
                    "protocol": .int(1), "ok": .bool(true),
                    "state": .object(["session": .string("s-1")]),
                    "launch_environment": .object([
                        "MOQ_SESSION_ID": .string("s-1"),
                        "MOQ_BASE_URL": .string("http://m")
                    ]),
                    "vars": .object(["mock_user": .string("uid-7")])
                ])
            case "step":
                if let stepReply { return stepReply }
                let tool = fields["step"]?.objectValue?["tool"]?.stringValue ?? ""
                let failed = failingSteps.contains(tool)
                return .object([
                    "protocol": .int(1), "ok": .bool(!failed),
                    "message": .string(failed ? "\(tool) mismatch" : "\(tool) done"),
                    "result": .object(["seen": fields["state"] ?? .null])
                ])
            case "flow_end":
                return endReply
            default:
                return .object(["protocol": .int(1), "ok": .bool(true)])
            }
        }
    }

    private actor RecordingExecutor: ToolExecutor {
        private(set) var calls: [(tool: String, arguments: [String: String])] = []

        func execute(toolName: String, arguments: [String: String]) async -> ToolResult {
            calls.append((toolName, arguments))
            return .success("\(toolName) ok")
        }
    }

    private func context(_ invoker: FakeInvoker) -> FlowRunContext {
        var context = FlowRunContext(variables: [:], environment: [:])
        context.sleep = { _ in }
        context.extensions = FlowExtensionSession(
            invoker: invoker,
            run: FlowExtensionRun(id: "run-1", flowPath: "/f.amoo.json", platform: "ios", deviceID: "D1")
        )
        return context
    }

    private func decodeFlow(_ json: String) throws -> TestFlow {
        try JSONDecoder().decode(TestFlow.self, from: Data(json.utf8))
    }

    // MARK: - names and decoding

    func testOnlyADottedLowercaseNameIsAnExtensionTool() {
        XCTAssertEqual(
            FlowExtensionTool(toolName: "moq.select_variant"),
            FlowExtensionTool(toolName: "moq.select_variant")
        )
        XCTAssertEqual(FlowExtensionTool(toolName: "moq.select_variant")?.executableName, "amoo-ext-moq")
        XCTAssertNil(FlowExtensionTool(toolName: "tap_element"))
        XCTAssertNil(FlowExtensionTool(toolName: "Moq.select"))
        XCTAssertNil(FlowExtensionTool(toolName: "moq.a.b"))
        XCTAssertNil(FlowExtensionTool(toolName: "moq."))
        XCTAssertNil(FlowExtensionTool(toolName: "1moq.step"))
    }

    func testExtensionStepsKeepObjectArgumentsAndDeviceToolsStillRejectThem() throws {
        let flow = try decodeFlow("""
        { "platform": "ios", "steps": [
          { "tool": "moq.assert_request",
            "arguments": { "endpoint": "GET /v1/me", "times": 1,
                           "headers": { "authorization": { "scheme": "Bearer" } } } } ] }
        """)
        let step = flow.steps[0]
        XCTAssertEqual(
            step.extensionArguments?["headers"],
            .object(["authorization": .object(["scheme": .string("Bearer")])])
        )
        XCTAssertEqual(step.arguments["times"], "1")
        XCTAssertEqual(step.arguments["headers"], #"{"authorization":{"scheme":"Bearer"}}"#)

        let reencoded = try decodeFlow(String(bytes: JSONEncoder().encode(flow), encoding: .utf8) ?? "")
        XCTAssertEqual(reencoded.steps[0].extensionArguments, step.extensionArguments)

        XCTAssertThrowsError(try decodeFlow("""
        { "platform": "ios", "steps": [ { "tool": "tap_element", "arguments": { "id": { "x": 1 } } } ] }
        """))
    }

    // MARK: - lifecycle

    func testDescribesStartsRunsAndEndsAroundTheSteps() async throws {
        let invoker = FakeInvoker()
        let executor = RecordingExecutor()
        let flow = try decodeFlow("""
        { "platform": "ios", "steps": [
          { "tool": "start_session",
            "arguments": { "app_id": "com.app", "environment": "MOQ_BASE_URL=http://flow,X=1" } },
          { "tool": "moq.select_variant", "arguments": { "endpoint": "GET /v1/me", "variant": "error" } },
          { "tool": "moq.assert_request", "arguments": { "claims": { "sub": "${mock_user}" } } } ] }
        """)

        let result = await runFlowSteps(flow, executor: executor, context: context(invoker))

        XCTAssertTrue(result.succeeded, result.lines.joined(separator: "\n"))
        let calls = await invoker.calls
        XCTAssertEqual(calls.map(\.verb), ["describe", "flow_start", "step", "step", "flow_end"])
        XCTAssertEqual(calls[1].request.objectValue?["run"]?.objectValue?["device_id"], .string("D1"))
        XCTAssertEqual(calls[2].request.objectValue?["state"], .object(["session": .string("s-1")]))
        let claims = calls[3].request.objectValue?["step"]?.objectValue?["arguments"]?.objectValue?["claims"]
        XCTAssertEqual(claims, .object(["sub": .string("uid-7")]))
        XCTAssertEqual(calls[4].request.objectValue?["passed"], .bool(true))
        XCTAssertEqual(calls[4].request.objectValue?["verdict"], .string("pass"))
        XCTAssertEqual(result.steps[1].tool, "moq.select_variant")
        XCTAssertEqual(result.steps[1].result, .object(["seen": .object(["session": .string("s-1")])]))

        let launch = await executor.calls[0]
        let environment = AppLaunchEnvironment.parse(launch.arguments["environment"])
        XCTAssertEqual(environment, ["MOQ_BASE_URL": "http://flow", "MOQ_SESSION_ID": "s-1", "X": "1"])
    }

    func testAFailedExtensionStepFailsTheRunAndStillEndsTheExtension() async throws {
        let invoker = FakeInvoker(failingSteps: ["assert_request"])
        let flow = try decodeFlow("""
        { "platform": "ios", "steps": [ { "tool": "moq.assert_request" }, { "tool": "press_back" } ] }
        """)

        let result = await runFlowSteps(flow, executor: RecordingExecutor(), context: context(invoker))

        XCTAssertEqual(result.failed, 1)
        XCTAssertTrue(result.stopped)
        XCTAssertTrue(result.lines[0].contains("assert_request mismatch"))
        let calls = await invoker.calls
        XCTAssertEqual(calls.last?.verb, "flow_end")
        XCTAssertEqual(calls.last?.request.objectValue?["passed"], .bool(false))
        XCTAssertEqual(calls.last?.request.objectValue?["verdict"], .string("fail"))
    }

    func testAStepTheExtensionDoesNotOfferFailsBeforeAnyStepRuns() async throws {
        let invoker = FakeInvoker(steps: describedSteps(["select_variant"]))
        let executor = RecordingExecutor()
        let flow = try decodeFlow("""
        { "platform": "ios", "steps": [ { "tool": "press_back" }, { "tool": "moq.reset_everything" } ] }
        """)

        let result = await runFlowSteps(flow, executor: executor, context: context(invoker))

        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.lines[0].contains("moq.reset_everything is not a step"), result.lines[0])
        XCTAssertTrue(result.lines[0].contains("It offers: select_variant (Does select_variant.)."), result.lines[0])
        let deviceCalls = await executor.calls
        XCTAssertTrue(deviceCalls.isEmpty)
        let verbs = await invoker.calls.map(\.verb)
        XCTAssertEqual(verbs, ["describe"])
    }

    func testAnotherProtocolVersionIsRejected() async throws {
        let invoker = FakeInvoker(protocolVersion: 2)
        let flow = try decodeFlow(#"{ "platform": "ios", "steps": [ { "tool": "moq.select_variant" } ] }"#)

        let result = await runFlowSteps(flow, executor: RecordingExecutor(), context: context(invoker))

        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.lines[0].contains("protocol 2"), result.lines[0])
    }

    func testALaunchEnvironmentWrittenAsAVariableKeepsTheFlowsKeys() async throws {
        let invoker = FakeInvoker()
        let executor = RecordingExecutor()
        let flow = try decodeFlow("""
        { "platform": "ios", "vars": { "launch_env": "MOQ_BASE_URL=http://flow,X=1" }, "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.app", "environment": "${launch_env}" } },
          { "tool": "moq.select_variant" } ] }
        """)
        var context = context(invoker)
        context.variables = flow.vars

        let result = await runFlowSteps(flow, executor: executor, context: context)

        XCTAssertTrue(result.succeeded, result.lines.joined(separator: "\n"))
        let launch = await executor.calls[0]
        let environment = AppLaunchEnvironment.parse(launch.arguments["environment"])
        XCTAssertEqual(environment, ["MOQ_BASE_URL": "http://flow", "MOQ_SESSION_ID": "s-1", "X": "1"])
    }

    func testADeclaredExtensionStartsWithoutAStepOfItsOwn() async throws {
        let invoker = FakeInvoker()
        let executor = RecordingExecutor()
        let flow = try decodeFlow("""
        { "platform": "ios", "extensions": ["moq"], "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.app" } } ] }
        """)

        let result = await runFlowSteps(flow, executor: executor, context: context(invoker))

        XCTAssertTrue(result.succeeded, result.lines.joined(separator: "\n"))
        let verbs = await invoker.calls.map(\.verb)
        XCTAssertEqual(verbs, ["describe", "flow_start", "flow_end"])
        let launch = await executor.calls[0]
        XCTAssertEqual(AppLaunchEnvironment.parse(launch.arguments["environment"])["MOQ_SESSION_ID"], "s-1")
        XCTAssertEqual(flow.extensionPrefixes, ["moq"])
    }

    func testADeclaredExtensionMustBeAPrefixName() {
        XCTAssertThrowsError(try decodeFlow("""
        { "platform": "ios", "extensions": ["Moq.x"], "steps": [ { "tool": "press_back" } ] }
        """))
    }

    func testTheAppEndsBeforeTheExtensionEndsEvenWhenAStepFailed() async throws {
        for failing in [Set<String>(), ["assert_request"]] {
            let invoker = FakeInvoker(failingSteps: failing)
            let executor = RecordingExecutor()
            let flow = try decodeFlow("""
            { "platform": "ios", "terminate_app_at_end": true, "steps": [
              { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
              { "tool": "moq.assert_request" }, { "tool": "press_back" } ] }
            """)

            let result = await runFlowSteps(flow, executor: executor, context: context(invoker))

            let calls = await executor.calls
            XCTAssertEqual(calls.last?.tool, "device_terminate_app", "\(failing)")
            XCTAssertEqual(calls.last?.arguments["app_id"], "com.example.app")
            let end = await invoker.calls.last
            XCTAssertEqual(end?.verb, "flow_end")
            XCTAssertEqual(end?.request.objectValue?["app_terminated"], .bool(true))
            XCTAssertEqual(end?.request.objectValue?["apps_launched"], .int(1))
            XCTAssertEqual(end?.request.objectValue?["passed"], .bool(failing.isEmpty))
            XCTAssertEqual(result.succeeded, failing.isEmpty)
        }
    }

    func testWithoutTheOptionNothingIsEndedAndTheExtensionIsTold() async throws {
        let invoker = FakeInvoker()
        let executor = RecordingExecutor()
        let flow = try decodeFlow("""
        { "platform": "ios", "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
          { "tool": "moq.select_variant" } ] }
        """)

        _ = await runFlowSteps(flow, executor: executor, context: context(invoker))

        let tools = await executor.calls.map(\.tool)
        XCTAssertFalse(tools.contains("device_terminate_app"))
        let end = await invoker.calls.last
        XCTAssertEqual(end?.request.objectValue?["app_terminated"], .bool(false))
        XCTAssertEqual(end?.request.objectValue?["apps_launched"], .int(1))
    }

    func testAFlowThatLaunchedNothingTellsTheExtensionSo() async throws {
        let invoker = FakeInvoker()
        let flow = try decodeFlow("""
        { "platform": "ios", "terminate_app_at_end": true, "steps": [ { "tool": "moq.select_variant" } ] }
        """)

        _ = await runFlowSteps(flow, executor: RecordingExecutor(), context: context(invoker))

        let end = await invoker.calls.last?.request.objectValue
        XCTAssertEqual(end?["apps_launched"], .int(0))
        XCTAssertEqual(end?["app_terminated"], .bool(false))
    }

    func testATeardownProblemIsShownAsAWarningAndKeepsTheResult() async throws {
        let invoker = FakeInvoker(endReply: .object([
            "protocol": .int(1), "ok": .bool(false), "message": .string("2 expected requests never arrived")
        ]))
        let flow = try decodeFlow("""
        { "platform": "ios", "steps": [ { "tool": "moq.select_variant" } ] }
        """)

        let result = await runFlowSteps(flow, executor: RecordingExecutor(), context: context(invoker))

        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.teardown, [
            FlowTeardownNote(extension: "moq", ok: false, message: "2 expected requests never arrived")
        ])
        XCTAssertEqual(result.lines.last, "⚠ flow_end moq teardown warning: 2 expected requests never arrived")
    }

    func testATeardownMessageIsShownAndASilentEndAddsNothing() async throws {
        let flow = try decodeFlow("""
        { "platform": "ios", "steps": [ { "tool": "moq.select_variant" } ] }
        """)
        let chatty = FakeInvoker(endReply: .object([
            "protocol": .int(1), "ok": .bool(true), "message": .string("released session s-1")
        ]))

        let said = await runFlowSteps(flow, executor: RecordingExecutor(), context: context(chatty))
        let silent = await runFlowSteps(flow, executor: RecordingExecutor(), context: context(FakeInvoker()))

        XCTAssertEqual(said.lines.last, "• flow_end moq: released session s-1")
        XCTAssertEqual(silent.teardown, [])
        XCTAssertFalse(silent.lines.contains { $0.contains("flow_end") })
    }
}

/// Protocol versions and the timeout an extension step asks for.
extension FlowExtensionTests {
    /// Each request lists the protocol versions amoo reads, so an extension that speaks several can pick one.
    func testRequestsListTheProtocolsAmooReads() async throws {
        let invoker = FakeInvoker()
        let flow = try decodeFlow(#"{ "platform": "ios", "steps": [ { "tool": "moq.select_variant" } ] }"#)

        _ = await runFlowSteps(flow, executor: RecordingExecutor(), context: context(invoker))

        let first = await invoker.calls.first
        XCTAssertEqual(first?.request.objectValue?["protocols"], .array([.int(1)]))
    }

    /// An extension's own step arguments may be camelCase; its timeoutMs extends the call like timeout_ms.
    func testACamelCaseTimeoutExtendsTheExtensionCall() async throws {
        let invoker = FakeInvoker()
        let flow = try decodeFlow("""
        { "platform": "ios", "steps": [ { "tool": "moq.select_variant", "arguments": { "timeoutMs": 90000 } } ] }
        """)

        _ = await runFlowSteps(flow, executor: RecordingExecutor(), context: context(invoker))

        let longest = await invoker.timeouts.max()
        XCTAssertGreaterThanOrEqual(longest ?? .zero, .seconds(100))
    }
}

/// The invoker that runs the real program.
extension FlowExtensionTests {
    func testTheProcessInvokerFindsTheProgramOnTheExtensionPathAndSendsTheRequest() async throws {
        let scratch = try makeScratchDirectory()
        let program = scratch.url.appending(path: "amoo-ext-echo")
        try """
        #!/bin/sh
        input=$(cat)
        printf '{"protocol":1,"ok":true,"message":"%s","verb":"%s"}' "$(printf '%s' "$input" | wc -c | tr -d ' ')" "$1"
        """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let invoker = ProcessFlowExtensionInvoker(environment: [
            "AMOO_EXTENSION_PATH": scratch.url.path,
            "PATH": "/usr/bin:/bin"
        ])

        let reply = try await invoker.invoke(
            prefix: "echo",
            verb: "describe",
            request: .object(["a": .int(1)]),
            timeout: .seconds(10)
        )

        XCTAssertEqual(reply.objectValue?["verb"], .string("describe"))
        XCTAssertEqual(reply.objectValue?["message"], .string("7"))
        XCTAssertThrowsError(try invoker.executablePath(for: "missing")) { error in
            XCTAssertTrue("\(error)".contains("amoo-ext-missing is not installed"))
        }
    }
}

/// What a failed start and a failed step leave in `report.json`.
extension FlowExtensionTests {
    private func report(_ result: FlowRunResult) throws -> [String: Any] {
        let report = FlowReport(
            flow: "/f.amoo.json",
            platform: "ios",
            deviceID: "D1",
            port: 1,
            result: result,
            elapsedMilliseconds: 1
        )
        return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
    }

    /// The message was printed only, so a report said `extension_not_started` and nothing of why.
    func testAFailedStartKeepsTheExtensionsMessageInTheReport() async throws {
        let invoker = FakeInvoker(startFailures: ["flags": "no fixture for ${user} hunter2"])
        let flow = try decodeFlow("""
        { "platform": "ios", "extensions": ["moq", "flags"], "steps": [ { "tool": "press_back", "repeat": 2 } ] }
        """)
        var context = context(invoker)
        context.secrets.register("hunter2")

        let result = await runFlowSteps(flow, executor: RecordingExecutor(), context: context)

        let written = try report(result)
        XCTAssertEqual(written["verdict"] as? String, "fail")
        XCTAssertEqual(written["verdict_reason"] as? String, "extension_not_started")
        XCTAssertEqual(written["not_run"] as? Int, 2)
        let notes = try XCTUnwrap(written["teardown"] as? [[String: Any]])
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?["extension"] as? String, "flags")
        XCTAssertEqual(notes.first?["ok"] as? Bool, false)
        let message = try XCTUnwrap(notes.first?["message"] as? String)
        XCTAssertTrue(message.contains("amoo-ext-flags flow_start"), message)
        XCTAssertTrue(message.contains("no fixture for"), message)
        XCTAssertFalse(message.contains("hunter2"), message)
        XCTAssertEqual(result.lines, ["✗ Flow extensions did not start: \(message)"])
        XCTAssertEqual(written["message"] as? String, message)
        let verbs = await invoker.calls.map(\.verb)
        XCTAssertEqual(verbs, ["describe", "flow_start", "describe", "flow_start", "flow_end", "flow_end"])
    }

    func testATeardownsFailureKindIsKeptInTheReport() async throws {
        func note(_ reply: [String: Value]) async throws -> [String: Any] {
            let fields = reply.merging(["protocol": .int(1)]) { given, _ in given }
            let flow = try decodeFlow(#"{ "platform": "ios", "steps": [ { "tool": "moq.select_variant" } ] }"#)
            let result = await runFlowSteps(
                flow, executor: RecordingExecutor(), context: context(FakeInvoker(endReply: .object(fields)))
            )
            XCTAssertTrue(result.succeeded)
            let notes = try XCTUnwrap(report(result)["teardown"] as? [[String: Any]])
            return try XCTUnwrap(notes.first)
        }

        let kind: Value = .object(["failure_kind": .string("session_not_released")])
        let named = try await note(["ok": .bool(false), "message": .string("still open"), "result": kind])
        XCTAssertEqual(named["failure_kind"] as? String, "session_not_released")
        XCTAssertEqual(named["message"] as? String, "still open")
        XCTAssertEqual(named["ok"] as? Bool, false)

        let unnamed = try await note(["ok": .bool(false), "message": .string("still open")])
        XCTAssertEqual(Set(unnamed.keys), ["extension", "ok", "message"])
    }

    func testAStepsResultNamesTheRunsReasonAndClass() async throws {
        func run(_ fields: [String: Value]) async throws -> FlowRunResult {
            let reply = Value.object([
                "protocol": .int(1), "ok": .bool(false), "message": .string("no match"), "result": .object(fields)
            ])
            let flow = try decodeFlow("""
            { "platform": "ios", "on_error": "continue", "steps": [
              { "tool": "moq.assert_request" }, { "tool": "press_back" } ] }
            """)
            return await runFlowSteps(
                flow, executor: RecordingExecutor(), context: context(FakeInvoker(stepReply: reply))
            )
        }

        let coded = try await run(["code": .string("no_such_endpoint")])
        XCTAssertEqual(coded.verdictReason, "no_such_endpoint")
        XCTAssertEqual(coded.passed, 1, "an ordinary failure follows on_error")

        let kind = try await run(["code": .string("no_match"), "failure_kind": .string("request_missing")])
        XCTAssertEqual(kind.verdictReason, "request_missing", "failure_kind comes before code")

        let precondition = try await run(["failure_class": .string("precondition")])
        XCTAssertEqual(precondition.verdict, .fail)
        XCTAssertEqual(precondition.notRun, 1, "a failed precondition stops the run whatever on_error says")
        XCTAssertNil(precondition.verdictReason)

        let unknown = try await run(["verdict": .string("unknown"), "code": .string("server_unreachable")])
        XCTAssertEqual(unknown.verdict, .unknown)
        XCTAssertEqual(unknown.verdictReason, "server_unreachable")
        XCTAssertEqual(unknown.notRun, 1)
    }
}
