import AmooTools
@testable import CLI
import Foundation
import TestCommons
import TestSession
import XCTest

/// `amoo flow check` lists every problem a run would refuse a flow for or fail a step on, without a
/// device, and a run refuses the same problems before step 1. Agent-written flows reached a device
/// with an argument a tool does not take, and learned it only after the launch and every step before.
final class FlowCheckTests: XCTestCase {
    private func check(
        _ json: String,
        variables: [String: String] = ["device": "booted", "output_dir": "<output-dir>"],
        environment: [String: String] = [:],
        describe: (@Sendable (String, ArtifactRedactor) async throws -> FlowExtensionDescription)? = nil
    ) async -> [FlowCheckFinding] {
        await checkFlow(Data(json.utf8), context: FlowCheckContext(
            variables: variables, environment: environment, describe: describe
        ))
    }

    func testEveryKindOfMistakeIsListedInStepOrder() async {
        let findings = await check("""
        { "platform": "android", "name": "login", "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
          { "tool": "fill_field", "arguments": { "id": "email", "text": "a" }, "expect_id": "next" },
          { "tool": "wait", "arguments": { "duration_ms": 300, "until": "idle" } },
          { "tool": "wait_for", "arguments": { "idle": true, "id": "home" } },
          { "tool": "screenshot", "arguments": { "scale": 0.5 } },
          { "tool": "tapp", "arguments": {} },
          { "tool": "set_text", "arguments": { "id": "password", "value": "${password}" } } ] }
        """)

        let expected = [
            "unknown_flow_key", "unknown_step_key", "unknown_argument", "unknown_argument", "unknown_argument",
            "unknown_argument", "unknown_tool", "undefined_variable"
        ]
        XCTAssertEqual(findings.map(\.code), expected, findings.map(\.line).joined(separator: "\n"))
        XCTAssertEqual(findings.map(\.step), [nil, 2, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(findings.compactMap(\.key), ["name", "expect_id", "text", "until", "id", "scale", "value"])
        XCTAssertTrue(findings.allSatisfy { $0.severity == .error })
        XCTAssertTrue(findings[2].message.contains("Unknown argument for fill_field: text."), findings[2].message)
    }

    func testValuesAToolRejectsAreFoundAsTheRunWouldRefuseThem() async {
        let findings = await check("""
        { "platform": "ios", "steps": [
          { "tool": "device_launch_app", "arguments": {} },
          { "tool": "tap_element", "arguments": { "id": "go", "timeout_ms": "soon" } },
          { "tool": "wait", "arguments": {} } ] }
        """)

        XCTAssertEqual(findings.map(\.code), ["invalid_argument", "invalid_argument", "invalid_argument"])
        XCTAssertTrue(findings[0].message.contains("Missing required argument: app_id"), findings[0].message)
        XCTAssertEqual(findings[1].key, "timeout_ms")
        XCTAssertEqual(findings[2].message, "wait needs duration_ms (0-600000) or seconds.")
    }

    func testVariablesComeFromVarsTheCommandLineTheEnvironmentAndBuiltIns() async {
        let flow = """
        { "platform": "ios", "vars": { "user": "${USER_NAME}" }, "steps": [
          { "tool": "set_text", "arguments": { "id": "u", "value": "${user}" } },
          { "tool": "set_text", "arguments": { "id": "p", "value": "${password}" } },
          { "tool": "screenshot", "arguments": { "name": "${device}-${output_dir}" } } ] }
        """
        let missing = await check(flow, variables: ["device": "booted"])
        XCTAssertEqual(missing.map(\.message), [
            "value: ${USER_NAME} is not defined by vars, --var or the environment.",
            "value: ${password} is not defined by vars, --var or the environment.",
            "name: ${output_dir} is set only by --output-dir."
        ])

        let defined = await check(
            flow,
            variables: ["device": "booted", "output_dir": "/tmp/out", "password": "x"],
            environment: ["USER_NAME": "a"]
        )
        XCTAssertEqual(defined, [])
    }

    /// An extension may set variables at flow_start, which only a run learns; its steps are checked
    /// against what it offers, as a run checks before step 1.
    func testExtensionsAreAskedWhatTheyOfferAndMaySetVariables() async {
        let findings = await check("""
        { "platform": "ios", "steps": [
          { "tool": "moq.select_variant", "arguments": { "session": "${moq_session}" } },
          { "tool": "moq.reset_all", "arguments": {} },
          { "tool": "auth.sign_in", "arguments": {} } ] }
        """, describe: { prefix, secrets in
            guard prefix == "moq" else {
                throw FlowExtensionError.notFound(executable: "amoo-ext-\(prefix)", searched: [])
            }
            return try FlowExtensionDescription(
                reply: .object(["description": .string("A stub."), "steps": describedSteps(["select_variant"])]),
                prefix: prefix,
                secrets: secrets
            )
        })

        XCTAssertEqual(findings.map(\.code), ["extension_unavailable", "undefined_variable", "unknown_extension_step"])
        XCTAssertEqual(findings[1].severity, .warning)
        XCTAssertTrue(findings[2].message.contains("does not offer reset_all"), findings[2].message)
        XCTAssertTrue(findings[2].message.contains("select_variant (Does select_variant.)"), findings[2].message)
    }

    func testAFileThatIsNotAFlowSaysWhere() async {
        let notJSON = await check("{ nope")
        XCTAssertEqual(notJSON.map(\.code), ["invalid_flow"])
        let wrongType = await check(#"{ "platform": "ios", "steps": [ { "tool": "wait", "repeat": "twice" } ] }"#)
        XCTAssertEqual(wrongType.map(\.code), ["invalid_flow"])
        XCTAssertTrue(wrongType[0].message.hasPrefix("steps[1].repeat:"), wrongType[0].message)
    }

    func testTheCommandExitsOneWithProblemsAndPrintsJSON() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let bad = scratch.url.appending(path: "bad.amoo.json")
        try #"{ "platform": "ios", "steps": [ { "tool": "wait", "arguments": { "ms": 1 } } ] }"#
            .write(to: bad, atomically: true, encoding: .utf8)
        let good = scratch.url.appending(path: "good.amoo.json")
        try #"{ "platform": "ios", "steps": [ { "tool": "wait", "arguments": { "ms": "${pause}" } } ] }"#
            .replacingOccurrences(of: "ms", with: "duration_ms")
            .write(to: good, atomically: true, encoding: .utf8)

        let failed = await CLIApp().run(args: ["flow", "check", bad.path, "--json"])
        XCTAssertEqual(failed.exitCode, 1)
        let report = try JSONSerialization.jsonObject(with: Data(failed.output.utf8)) as? [String: Any]
        XCTAssertEqual(report?["ok"] as? Bool, false)
        XCTAssertEqual(((report?["findings"] as? [[String: Any]])?.first)?["code"] as? String, "unknown_argument")

        let passed = await CLIApp().run(args: ["flow", "check", good.path, "--var", "pause=10"])
        XCTAssertEqual(passed.exitCode, 0, passed.output)
        let usage = await CLIApp().run(args: ["flow", "check"])
        XCTAssertEqual(usage.exitCode, 64)
        let help = await CLIApp().run(args: ["flow", "check", "help"])
        XCTAssertEqual(help.exitCode, 0)
        XCTAssertTrue(help.output.hasPrefix("Usage: amoo flow check"), help.output)
    }

    /// A flow file named `help` is checked, not taken for a help request.
    func testAFlowFileNamedHelpIsChecked() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try #"{ "platform": "ios", "steps": [ { "tool": "wait", "arguments": { "ms": 1 } } ] }"#
            .write(to: scratch.url.appending(path: "help"), atomically: true, encoding: .utf8)
        let previous = FileManager.default.currentDirectoryPath
        XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(scratch.url.path))
        defer { XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(previous)) }

        let result = await CLIApp().run(args: ["flow", "check", "help"])

        XCTAssertEqual(result.exitCode, 1, result.output)
        XCTAssertTrue(result.output.contains("Unknown argument for wait: ms."), result.output)
    }

    /// A run refuses before it looks for a device, so a wrong argument costs no launch.
    func testARunRefusesTheFlowBeforeAnyDeviceWork() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let path = scratch.url.appending(path: "f.amoo.json")
        let flow = #"{ "platform": "ios", "steps": [ { "tool": "tap_element", "arguments": "#
            + #"{ "id": "a", "expect_id_x": "b" } } ] }"#
        try flow.write(to: path, atomically: true, encoding: .utf8)

        let overrides = FlowOverrides(deviceID: "NO-SUCH-DEVICE", port: 1)
        let result = await runFlowCommand(path: path.path, overrides: overrides)

        XCTAssertEqual(result.exitCode, 1)
        XCTAssertTrue(result.output.hasPrefix("Flow refused before any step ran:"), result.output)
        XCTAssertTrue(result.output.contains("expect_id_x"), result.output)
    }

    func testCapabilitiesDescribeFlowOnlyStepsAndNameAnUnknownTool() throws {
        let wait = runCapabilitiesCommand(["--tool", "wait_for"], store: .temporary())
        XCTAssertEqual(wait.exitCode, 0, wait.output)
        let fields = try JSONSerialization.jsonObject(with: Data(wait.output.utf8)) as? [String: Any]
        XCTAssertEqual(fields?["flow_only"] as? Bool, true)
        let properties = (fields?["arguments"] as? [String: Any])?["properties"] as? [String: Any]
        XCTAssertNotNil(properties?["idle"])
        XCTAssertNotNil(properties?["id"])

        let unknown = runCapabilitiesCommand(["--tool", "tapp"], store: .temporary())
        XCTAssertEqual(unknown.exitCode, 1)
        let error = try JSONSerialization.jsonObject(with: Data(unknown.output.utf8)) as? [String: Any]
        XCTAssertEqual(error?["code"] as? String, "unknown_tool")
    }
}
