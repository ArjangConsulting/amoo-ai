import AmooTools
@testable import CLI
import Foundation
import StudioProtocol
import XCTest

/// Variables that refer to other variables, and how an optional step's failure is printed.
final class FlowVariableTests: XCTestCase {
    func testEvidenceDefaultDoesNotHideBrokenFlowVariable() async {
        let data = Data("""
        { "platform": "ios", "vars": { "evidence_dir": "${missing_directory}/images" },
          "steps": [{ "tool": "take_screenshot", "arguments": { "output": "${evidence_dir}/home.png" } }] }
        """.utf8)
        var overrides = FlowOverrides()
        overrides.outputDirectory = "/tmp/run"
        let refusal = await flowRunRefusal(data, overrides: overrides)
        XCTAssertTrue(refusal?.output.contains("missing_directory") == true)
        overrides.variables["evidence_dir"] = "/tmp/given"
        let allowed = await flowRunRefusal(data, overrides: overrides)
        XCTAssertNil(allowed)
    }

    private actor RecordingExecutor: ToolExecutor {
        private(set) var calls: [(tool: String, arguments: [String: String])] = []

        func execute(toolName: String, arguments: [String: String]) async -> ToolResult {
            calls.append((toolName, arguments))
            return .success("\(toolName) ok")
        }
    }

    /// Echoes every argument back in its result, as a tool reporting what it was given would.
    private struct EchoingExecutor: ToolExecutor {
        func execute(toolName: String, arguments: [String: String]) async -> ToolResult {
            let text = arguments.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            return toolName == "assert_visible" ? .error("not found: \(text)") : .success("\(toolName) \(text)")
        }
    }

    func testValuesFromVarEnvironmentOrSecretNamedVarsNeverReachTheOutput() async {
        let flow = TestFlow(platform: "ios", vars: ["password": "file-secret-1", "greeting": "hello-there"], steps: [
            .init(tool: "set_text", arguments: ["id": "password", "value": "${password}"]),
            .init(tool: "set_text", arguments: ["id": "email", "value": "${account_email}"]),
            .init(tool: "set_text", arguments: ["id": "token", "value": "${API_TOKEN}"]),
            .init(tool: "assert_visible", arguments: ["label": "${greeting} ${account_email}"], onError: .continue)
        ])
        var overrides = FlowOverrides()
        overrides.variables = ["account_email": "user@example.com"]
        let environment = ["API_TOKEN": "env-token-123", "UNUSED_SECRET": "never-read-1"]
        var context = FlowRunContext(
            variables: flow.vars.merging(overrides.variables) { _, given in given },
            environment: environment
        )
        context.sleep = { _ in }
        context.screenshotCapture = .off
        for value in flowSecretValues(flow, overrides: overrides.variables, environment: environment) {
            context.secrets.register(value)
        }

        let result = await runFlowSteps(flow, executor: EchoingExecutor(), context: context)

        let output = result.lines.joined(separator: "\n") + result.steps.map(\.message).joined(separator: "\n")
        for secret in ["file-secret-1", "user@example.com", "env-token-123"] {
            XCTAssertFalse(output.contains(secret), "\(secret) leaked:\n\(output)")
        }
        XCTAssertTrue(output.contains("hello-there"), "an ordinary flow var is not masked")
        XCTAssertEqual(
            Set(flowSecretValues(flow, overrides: overrides.variables, environment: environment)),
            ["file-secret-1", "user@example.com", "env-token-123"],
            "only environment values the flow reads are collected"
        )
    }

    func testEvidenceDirDefaultsToTheOutputDirectoryAndVarOrVarsWin() {
        let steps = [TestFlow.Step(tool: "take_screenshot", arguments: ["output": "${evidence_dir}/home.png"])]
        var overrides = FlowOverrides()
        XCTAssertNil(FlowRunContext(flow: flow(steps), overrides: overrides).variables["evidence_dir"])
        overrides.outputDirectory = "/tmp/run"
        XCTAssertEqual(FlowRunContext(flow: flow(steps), overrides: overrides).variables["evidence_dir"], "/tmp/run")

        let own = TestFlow(platform: "ios", vars: ["evidence_dir": "/tmp/own"], steps: steps)
        XCTAssertEqual(FlowRunContext(flow: own, overrides: overrides).variables["evidence_dir"], "/tmp/own")
        overrides.variables = ["evidence_dir": "/tmp/given"]
        XCTAssertEqual(FlowRunContext(flow: own, overrides: overrides).variables["evidence_dir"], "/tmp/given")
    }

    func testARunWithAnOutputDirectoryDoesNotRefuseEvidenceDir() async {
        let flow = Data("""
        { "platform": "ios", "steps": [
          { "tool": "take_screenshot", "arguments": { "output": "${evidence_dir}/home.png" } } ] }
        """.utf8)
        var overrides = FlowOverrides()
        let refused = await flowRunRefusal(flow, overrides: overrides)
        XCTAssertNotNil(refused)
        overrides.outputDirectory = "/tmp/run"
        let accepted = await flowRunRefusal(flow, overrides: overrides)
        XCTAssertNil(accepted)
    }

    /// `timeout_ms` accepts only a number, so a numeric device id shows what `${device}` became.
    func testACheckFillsDeviceAsTheRunDoes() async {
        let data = Data("""
        { "platform": "ios", "device_id": "5000", "steps": [
          { "tool": "set_posture", "arguments": { "posture": "closed", "timeout_ms": "${device}" } } ] }
        """.utf8)
        var context = FlowCheckContext(variables: [:], environment: [:])

        let fromFile = await checkFlow(data, context: context)
        context.deviceID = "not-a-number"
        let fromFlag = await checkFlow(data, context: context)

        XCTAssertEqual(fromFile, [])
        XCTAssertEqual(fromFlag.map(\.key), ["timeout_ms"])
        let own = TestFlow(platform: "ios", deviceID: "5000", steps: [])
        XCTAssertEqual(FlowRunContext(flow: own, overrides: FlowOverrides()).variables["device"], "5000")
    }

    func testGenerationKeepsWhatItCannotFill() {
        let vars = ["a": "${b}-${kept}", "b": "x", "kept": "y", "loop": "${loop}"]

        let filled = FlowVariableText.filling("${a} ${loop} ${none} ${open", from: vars, keeping: ["kept"])

        XCTAssertEqual(filled, "x-${kept} ${loop} ${none} ${open")
    }

    func testAnEnvironmentValueUnderAnyReferencedNameIsSecret() {
        let steps = [TestFlow.Step(tool: "set_text", arguments: ["value": "${api-token}"])]

        let secrets = flowSecretValues(flow(steps), overrides: [:], environment: ["api-token": "env-value-1"])

        XCTAssertEqual(secrets, ["env-value-1"])
    }

    private func flow(_ steps: [TestFlow.Step]) -> TestFlow {
        TestFlow(platform: "ios", steps: steps)
    }

    private func context(variables: [String: String] = [:], environment: [String: String] = [:]) -> FlowRunContext {
        var context = FlowRunContext(variables: variables, environment: environment)
        context.sleep = { _ in }
        return context
    }

    func testAVariableInsideAnotherVariablesValueIsResolved() async {
        let executor = RecordingExecutor()
        _ = await runFlowSteps(
            flow([.init(tool: "device_launch_app", arguments: ["environment": "${launch_env}"])]),
            executor: executor,
            context: context(
                variables: ["launch_env": "MOCK_SESSION=${session},HOST=${HOST}", "session": "s-42"],
                environment: ["HOST": "h", "SECRET": "p${w}d"]
            )
        )

        let calls = await executor.calls
        XCTAssertEqual(calls.first?.arguments["environment"], "MOCK_SESSION=s-42,HOST=h")
    }

    func testAnEnvironmentValueIsTakenAsWritten() throws {
        let resolved = try FlowVariableResolver(variables: [:], environment: ["SECRET": "p${w}d"]).resolve("${SECRET}")

        XCTAssertEqual(resolved, "p${w}d")
    }

    func testAVariableThatRefersToItselfFailsTheStep() async {
        let executor = RecordingExecutor()
        let result = await runFlowSteps(
            flow([.init(tool: "set_text", arguments: ["value": "${a}"])]),
            executor: executor,
            context: context(variables: ["a": "x${b}", "b": "${a}"])
        )

        XCTAssertEqual(result.failed, 1)
        XCTAssertTrue(result.lines[0].contains("${a} -> ${b} -> ${a}"), result.lines[0])
        let calls = await executor.calls
        XCTAssertEqual(
            calls.map(\.tool),
            ["take_screenshot", "get_view_hierarchy"],
            "only the failure's capture reaches the device"
        )
    }

    func testPlanResolutionExpandsNestedFlowVariablesAndKeepsTheRest() {
        let variables = ["env": "S=${session},T=${TOKEN}", "session": "s-1", "loop": "${loop}"]

        XCTAssertEqual(FlowVariableText.filling("${env}", from: variables), "S=s-1,T=${TOKEN}")
        XCTAssertEqual(FlowVariableText.filling("${loop}", from: variables), "${loop}")
    }

    func testAnOptionalFailurePrintsOnlyItsFirstLine() {
        XCTAssertEqual(optionalFailureLine("one line", reported: true), "one line")
        XCTAssertEqual(
            optionalFailureLine("adb failed\njava.lang.SecurityException\n\tat a.b", reported: true),
            "adb failed (2 more line(s) in report.json)"
        )
        XCTAssertEqual(
            optionalFailureLine("adb failed\n\tat a.b", reported: false),
            "adb failed (1 more line(s); --output-dir keeps them in report.json)"
        )
    }
}
