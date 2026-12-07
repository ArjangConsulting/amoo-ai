import AmooTools
@testable import CLI
import Foundation
import StudioProtocol
import TestCommons
import XCTest

// Compact inline fixtures keep each scenario's input beside its expectation.

/// A `call` step runs another flow file's steps in place. Expansion happens once, when the flow
/// loads: the called flow reads only its `with` and its own `vars`, and its steps carry their group.
final class FlowCallTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try makeScratchDirectory().url
        try FileManager.default.createDirectory(at: directory.appending(path: "lib"), withIntermediateDirectories: true)
        try write("lib/sign-in.amoo.json", """
        { "platform": "ios", "vars": { "password": "default-pass", "field": "email" }, "steps": [
          { "tool": "set_text", "arguments": { "id": "${field}", "value": "${email}" } },
          { "tool": "set_text", "arguments": { "id": "password", "value": "${password}" } },
          { "name": "Submit", "tool": "tap_element", "arguments": { "id": "submit-${device}" } } ] }
        """)
    }

    @discardableResult
    private func write(_ path: String, _ json: String) throws -> URL {
        let url = directory.appending(path: path)
        try Data(json.utf8).write(to: url)
        return url
    }

    private func expand(_ json: String, callerVariables: Set<String> = []) throws -> TestFlow {
        let url = try write("main.amoo.json", json)
        return try FlowCall.expand(
            JSONDecoder().decode(TestFlow.self, from: Data(json.utf8)), at: url, callerVariables: callerVariables
        )
    }

    private func expansionError(_ json: String, callerVariables: Set<String> = []) -> String {
        do {
            _ = try expand(json, callerVariables: callerVariables)
            return "no error"
        } catch {
            return "\(error)"
        }
    }

    func testACallExpandsInPlaceWithParametersAndItsGroup() throws {
        let flow = try expand("""
        { "platform": "ios", "vars": { "account_email": "user@example.com" }, "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
          { "tool": "call", "on_error": "continue",
            "arguments": { "flow": "lib/sign-in.amoo.json", "with": { "email": "${account_email}" } } },
          { "tool": "assert_visible", "arguments": { "id": "home" } } ] }
        """)

        XCTAssertEqual(
            flow.steps.map(\.tool),
            ["device_launch_app", "set_text", "set_text", "tap_element", "assert_visible"]
        )
        XCTAssertEqual(flow.steps.map(\.group), [nil, "sign-in", "sign-in", "sign-in", nil])
        // A passed value is inserted as written, for the caller's scope to resolve when it runs.
        XCTAssertEqual(flow.steps[1].arguments, ["id": "email", "value": "${account_email}"])
        XCTAssertEqual(flow.steps[2].arguments["value"], "default-pass")
        // Built-ins stay for the run to fill in.
        XCTAssertEqual(flow.steps[3].arguments["id"], "submit-${device}")
        XCTAssertEqual(flow.steps[1].onError, .continue)
        XCTAssertNil(flow.steps[4].onError)
    }

    func testRepeatAndNestingNameTheGroupPath() throws {
        try write("lib/checkout.amoo.json", """
        { "platform": "ios", "steps": [
          { "tool": "call", "arguments": { "flow": "sign-in.amoo.json", "with": { "email": "${buyer}" } } },
          { "tool": "tap_element", "arguments": { "id": "pay" } } ] }
        """)
        let flow = try expand("""
        { "platform": "ios", "steps": [
          { "tool": "call", "repeat": 2,
            "arguments": { "flow": "lib/checkout.amoo.json", "with": { "buyer": "a@example.com" } } } ] }
        """)

        XCTAssertEqual(flow.steps.count, 8)
        XCTAssertEqual(flow.steps.first?.group, "checkout/sign-in")
        XCTAssertEqual(flow.steps[3].group, "checkout")
        XCTAssertEqual(flow.steps.first?.arguments["value"], "a@example.com")
    }

    func testAFlowWithoutCallsIsUnchanged() throws {
        let json = #"{ "platform": "ios", "steps": [ { "tool": "tap_element", "arguments": { "id": "x" } } ] }"#
        XCTAssertEqual(try expand(json), try JSONDecoder().decode(TestFlow.self, from: Data(json.utf8)))
    }

    func testRefusals() throws {
        try write(
            "lib/loop.amoo.json",
            #"{ "platform": "ios", "steps": [ { "tool": "call", "arguments": { "flow": "loop.amoo.json" } } ] }"#
        )
        try write("lib/android.amoo.json", #"{ "platform": "android", "steps": [ { "tool": "press_back" } ] }"#)
        try write(
            "lib/reads-caller.amoo.json",
            #"{ "platform": "ios", "steps": [ { "tool": "tap_element", "arguments": { "id": "${secret_id}" } } ] }"#
        )
        let cases: [(String, String)] = [
            (
                #"{ "tool": "call", "optional": true, "arguments": { "flow": "lib/sign-in.amoo.json" } }"#,
                "cannot be optional"
            ),
            (
                #"{ "tool": "call", "arguments": { "flow": "lib/loop.amoo.json" } }"#,
                "cycle: main.amoo.json -> loop.amoo.json -> loop.amoo.json"
            ),
            (#"{ "tool": "call", "arguments": { "flow": "lib/android.amoo.json" } }"#, "is a android flow, not ios"),
            (#"{ "tool": "call", "arguments": { "flow": "lib/missing.amoo.json" } }"#, "cannot read"),
            (#"{ "tool": "call", "arguments": { "flow": "/tmp/x.amoo.json" } }"#, "relative to this file"),
            (
                #"{ "tool": "call", "arguments": { "flow": "lib/sign-in.amoo.json", "with": { "emial": "x" } } }"#,
                "takes no parameter emial. It accepts: device, email, field, password"
            ),
            (#"{ "tool": "call", "arguments": { "flow": "lib/reads-caller.amoo.json" } }"#, "pass it in with")
        ]
        for (step, expected) in cases {
            let message =
                expansionError(#"{ "platform": "ios", "vars": { "secret_id": "s" }, "steps": [ "# + step + " ] }")
            XCTAssertTrue(message.contains(expected), "\(step)\n\(message)")
        }
        // A name the run defines with --var is the caller's too.
        let viaOverride = expansionError(
            #"{ "platform": "ios", "steps": [ "#
                + #"{ "tool": "call", "arguments": { "flow": "lib/reads-caller.amoo.json" } } ] }"#,
            callerVariables: ["secret_id"]
        )
        XCTAssertTrue(viaOverride.contains("pass it in with"), viaOverride)
    }

    func testCallArgumentsAreCheckedWhenDecoded() {
        for (arguments, expected) in [
            (#"{ "flow": "a.amoo.json", "with": { "x": [1] } }"#, "with.x must be a string, number or boolean"),
            (#"{ "flow": "a.amoo.json", "params": {} }"#, "Unknown argument for call: params"),
            (#"{ "with": {} }"#, "call needs flow")
        ] {
            let json = #"{ "platform": "ios", "steps": [ { "tool": "call", "arguments": "# + arguments + " } ] }"
            XCTAssertThrowsError(try JSONDecoder().decode(TestFlow.self, from: Data(json.utf8))) { error in
                XCTAssertTrue(flowDecodingMessage(error).contains(expected), "\(error)")
            }
        }
    }

    func testFlowCheckReportsACallProblemAndChecksTheExpandedSteps() async throws {
        let url = try write("main.amoo.json", """
        { "platform": "ios", "steps": [
          { "tool": "call",
            "arguments": { "flow": "lib/sign-in.amoo.json", "with": { "email": "${undefined_name}" } } } ] }
        """)
        let findings = try await checkFlow(Data(contentsOf: url), context: FlowCheckContext(
            variables: ["device": "booted", "output_dir": "<out>"], environment: [:], fileURL: url
        ))
        XCTAssertEqual(findings.map(\.code), ["undefined_variable"], findings.map(\.line).joined(separator: "\n"))
        XCTAssertEqual(findings.first?.step, 1)

        let broken = try write("broken.amoo.json", """
        { "platform": "ios", "steps": [ { "tool": "call", "arguments": { "flow": "lib/none.amoo.json" } } ] }
        """)
        let refused = try await checkFlow(Data(contentsOf: broken), context: FlowCheckContext(
            variables: [:], environment: [:], fileURL: broken
        ))
        XCTAssertEqual(refused.map(\.code), ["invalid_call"])
    }

    func testFlowCheckJSONCarriesTheExpandedFlowNumberedAsFindingsAre() async throws {
        let signIn = try String(contentsOf: directory.appending(path: "lib/sign-in.amoo.json"), encoding: .utf8)
        try write("lib/sign-in.amoo.json", signIn.replacingOccurrences(
            of: #"{ "platform": "ios","#, with: #"{ "platform": "ios", "extensions": ["example"],"#
        ))
        let url = try write("main.amoo.json", """
        { "platform": "ios", "vars": { "account_email": "user@example.com" }, "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
          { "tool": "call", "arguments": { "flow": "lib/sign-in.amoo.json", "with": { "email": "${account_email}" } } },
          { "tool": "tap_element", "arguments": { "id": "${undefined_name}" } } ] }
        """)
        let result = await runFlowCheckCommand([url.path, "--var", "account_email=other@example.com", "--json"])
        let report = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any], result.output
        )
        let findings = try XCTUnwrap(report["findings"] as? [[String: Any]])
        XCTAssertEqual(findings.compactMap { $0["step"] as? Int }, [5])

        let expanded = try XCTUnwrap(report["expanded"] as? [String: Any])
        XCTAssertEqual(expanded["vars"] as? [String: String], ["account_email": "<redacted>"])
        XCTAssertEqual(expanded["extensions"] as? [String], ["example"])
        let steps = try XCTUnwrap(expanded["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.compactMap { $0["step"] as? Int }, [1, 2, 3, 4, 5])
        XCTAssertEqual(steps.map { $0["tool"] as? String }, [
            "device_launch_app", "set_text", "set_text", "tap_element", "tap_element"
        ])
        XCTAssertEqual(steps.map { $0["group"] as? String }, [nil, "sign-in", "sign-in", "sign-in", nil])
        XCTAssertEqual(steps[1]["arguments"] as? [String: String], ["id": "email", "value": "${account_email}"])
        XCTAssertEqual(steps[1]["groups"] as? [Int], [0])
        XCTAssertNil(steps[0]["groups"])
        let groups = try XCTUnwrap(expanded["groups"] as? [[String: Any]])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?["flow"] as? String, "lib/sign-in.amoo.json")
        XCTAssertEqual(groups.first?["with"] as? [String: String], ["email": "${account_email}"])
        XCTAssertEqual(groups.first?["defaults"] as? [String: String], ["password": "<redacted>", "field": "email"])
        XCTAssertFalse(result.output.contains("other@example.com"), "a --var value is never printed")
        XCTAssertFalse(result.output.contains("default-pass"), "a secret-named value is never printed")
        XCTAssertNil(groups.first?["parent"])

        let broken = try write("broken.amoo.json", """
        { "platform": "ios", "steps": [ { "tool": "call", "arguments": { "flow": "lib/none.amoo.json" } } ] }
        """)
        let refused = await runFlowCheckCommand([broken.path, "--json"])
        let refusedReport = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(refused.output.utf8)) as? [String: Any]
        )
        XCTAssertNil(refusedReport["expanded"])
    }

    func testGeneratePlanCompilesTheExpandedStepsAndRefusesALaunchInsideACall() throws {
        let url = try write("main.amoo.json", """
        { "platform": "ios", "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
          { "tool": "call",
            "arguments": { "flow": "lib/sign-in.amoo.json", "with": { "email": "user@example.com" } } } ] }
        """)
        let options = GeneratePlanOptions(
            flowPath: url.path, outputDirectory: nil, contextPath: nil, testName: nil, testDescription: nil
        )
        let result = try runGeneratePlanCommand(options: options)
        XCTAssertEqual(result.exitCode, 0, result.output)
        let test = try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
        XCTAssertEqual(test.compiledPlan?.toolOperations?.map(\.tool), ["set_text", "set_text", "tap_element"])
        XCTAssertEqual(test.compiledPlan?.groups, [StudioPlanGroup(
            id: "group-1",
            name: "sign-in",
            flow: "lib/sign-in.amoo.json",
            arguments: ["email": "user@example.com"],
            defaults: ["field": "email", "password": "default-pass"],
            firstAction: 0,
            lastAction: 2
        )])
        XCTAssertEqual(test.compiledPlan?.toolOperations?.map(\.id), ["step-0", "step-1", "step-2"])

        try write("lib/launches.amoo.json", """
        { "platform": "ios", "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } } ] }
        """)
        let launching = try write("launching.amoo.json", """
        { "platform": "ios", "steps": [ { "tool": "call", "arguments": { "flow": "lib/launches.amoo.json" } } ] }
        """)
        let refused = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: launching.path, outputDirectory: nil, contextPath: nil, testName: nil, testDescription: nil
        ))
        XCTAssertEqual(refused.exitCode, 65)
        XCTAssertTrue(refused.output.contains("move it out of the called flow"), refused.output)
    }

    /// Nested and repeated calls are separate groups with parents; one that produced no action sits
    /// before the next action.
    func testPlanGroupsForNestedRepeatedAndEmptyCalls() throws {
        try write("lib/pause.amoo.json", """
        { "platform": "ios", "steps": [ { "tool": "wait", "arguments": { "duration_ms": 10 } } ] }
        """)
        try write("lib/checkout.amoo.json", """
        { "platform": "ios", "steps": [
          { "tool": "call", "arguments": { "flow": "sign-in.amoo.json", "with": { "email": "${buyer}" } } },
          { "tool": "tap_element", "arguments": { "id": "pay" } } ] }
        """)
        let url = try write("main.amoo.json", """
        { "platform": "ios", "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
          { "tool": "call", "repeat": 2,
            "arguments": { "flow": "lib/checkout.amoo.json", "with": { "buyer": "a@example.com" } } },
          { "tool": "call", "arguments": { "flow": "lib/pause.amoo.json" } },
          { "tool": "assert_visible", "arguments": { "id": "done" } } ] }
        """)
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: url.path, outputDirectory: nil, contextPath: nil, testName: nil, testDescription: nil
        ))
        XCTAssertEqual(result.exitCode, 0, result.output)
        let test = try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
        let groups = try XCTUnwrap(test.compiledPlan?.groups)
        XCTAssertEqual(groups.map(\.name), ["checkout", "sign-in", "checkout", "sign-in", "pause"])
        XCTAssertEqual(groups.map(\.parent), [nil, "group-1", nil, "group-3", nil])
        XCTAssertEqual(groups.map(\.firstAction), [0, 0, 4, 4, 8])
        XCTAssertEqual(groups.map(\.lastAction), [3, 2, 7, 6, 7])
        XCTAssertEqual(groups[1].arguments, ["email": "a@example.com"])
    }

    func testAPlanWithoutGroupsEncodesWithoutTheKey() throws {
        let plan = StudioCompiledPlan(compiler: "c", compilerVersion: "1", toolOperations: [])
        let json = try XCTUnwrap(String(bytes: JSONEncoder().encode(plan), encoding: .utf8))
        XCTAssertFalse(json.contains("groups"), json)
        XCTAssertNil(try JSONDecoder().decode(StudioCompiledPlan.self, from: Data(json.utf8)).groups)
    }

    func testRunOutputNamesTheGroupAndTheReportCarriesIt() async throws {
        let flow = try expand("""
        { "platform": "ios", "steps": [
          { "tool": "call",
            "arguments": { "flow": "lib/sign-in.amoo.json", "with": { "email": "user@example.com" } } } ] }
        """)
        var context = FlowRunContext(variables: ["device": "booted"], environment: [:], outputDirectory: nil)
        context.sleep = { _ in }
        let result = await runFlowSteps(flow, executor: PassingExecutor(), context: context)
        XCTAssertTrue(result.lines[2].hasPrefix("✓ 3. sign-in › Submit: "), result.lines.joined(separator: "\n"))
        XCTAssertEqual(result.steps.map(\.group), ["sign-in", "sign-in", "sign-in"])
    }
}

private struct PassingExecutor: ToolExecutor {
    func execute(toolName: String, arguments _: [String: String]) async -> ToolResult {
        .success("\(toolName) ok")
    }
}
