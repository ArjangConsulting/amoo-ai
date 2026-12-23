@testable import CLI
import Foundation
import StudioProtocol
import TestCodeGenerator
import TestCommons
import XCTest

/// The step key `warm_relaunch_ok`: a flow accepts that one relaunch keeps the app's process in a
/// generated Android test, and `amoo generate test` stops warning about that relaunch only.
final class WarmRelaunchFlowTests: XCTestCase {
    private static let acknowledged = #", "warm_relaunch_ok": true"#

    private func launch(_ environment: String? = nil, extra: String = "") -> String {
        let environment = environment.map { #", "environment": "\#($0)""# } ?? ""
        return #"{ "tool": "device_launch_app", "arguments": { "app_id": "com.example.app"\#(environment) }\#(extra) }"#
    }

    private let terminate = #"{ "tool": "device_terminate_app", "arguments": { "app_id": "com.example.app" } }"#
    private let mark = #"{ "tool": "example.mark", "arguments": { "label": "again" } }"#
    private let check = #"{ "tool": "example.assert_request", "arguments": { "count": 1 } }"#
    private let visible = #"{ "tool": "assert_visible", "arguments": { "id": "home.title" } }"#

    private func flow(_ steps: [String], platform: String = "android") -> String {
        #"{ "platform": "\#(platform)", "steps": [ \#(steps.joined(separator: ", ")) ] }"#
    }

    private func write(_ json: String, to directory: URL) throws -> String {
        let url = directory.appendingPathComponent("main.amoo.json")
        try Data(json.utf8).write(to: url)
        return url.path
    }

    private func generatePlan(_ json: String, in directory: URL? = nil, out: String? = nil) throws -> CLIResult {
        try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: write(json, to: directory ?? makeScratchDirectory().url),
            outputDirectory: out,
            testName: "Relaunch"
        ))
    }

    private func plan(_ json: String) throws -> StudioAuthoredTest {
        let result = try generatePlan(json)
        XCTAssertEqual(result.exitCode, 0, result.output)
        return try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
    }

    private func findings(_ json: String) async -> [FlowCheckFinding] {
        await checkFlow(Data(json.utf8), context: FlowCheckContext(variables: ["device": "booted"], environment: [:]))
    }

    // MARK: - The warning

    func testOnlyTheUnacknowledgedOfTwoRelaunchesIsNamed() async throws {
        let json = flow([
            launch(), visible,
            terminate, launch(extra: Self.acknowledged), check,
            terminate, launch(), visible
        ])
        let found = await findings(json)
        XCTAssertEqual(found, [])
        let test = try plan(json)
        XCTAssertEqual(
            test.compiledPlan?.toolOperations?.map(\.tool),
            [
                "assert_visible",
                "relaunch_application",
                "example.assert_request",
                "relaunch_application",
                "assert_visible"
            ]
        )
        XCTAssertEqual(test.compiledPlan?.excludedWarnings, [])
        let warning = try XCTUnwrap(WarmRelaunchWarning.warning(for: test))
        XCTAssertTrue(warning.contains("relaunch at step 4"), warning)
        XCTAssertFalse(warning.contains("relaunch at step 2"), warning)
        XCTAssertFalse(warning.contains("example.assert_request"), warning)
    }

    func testAnAcknowledgedPairAcrossExtensionStepsIsNotNamed() throws {
        let test = try plan(flow([launch(), terminate, mark, launch(extra: Self.acknowledged), check]))
        XCTAssertEqual(
            test.compiledPlan?.toolOperations?.map(\.tool),
            ["example.mark", "relaunch_application", "example.assert_request"]
        )
        XCTAssertNil(WarmRelaunchWarning.warning(for: test))
    }

    func testAnAcknowledgedRelaunchKeepsItsChangedOrDroppedEnvironment() throws {
        let test = try plan(flow([
            launch("RESET=1,FEATURE_X=0"),
            terminate, launch("FEATURE_X=1", extra: Self.acknowledged),
            terminate, launch("FEATURE_X=0", extra: Self.acknowledged)
        ]))
        let relaunches = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(relaunches.map(\.tool), ["relaunch_application", "relaunch_application"])
        XCTAssertEqual(RelaunchConfiguration(of: relaunches[0])?.environment, ["FEATURE_X": "1"])
        XCTAssertEqual(relaunches[1].arguments, ["without_environment": "RESET", "warm_relaunch_ok": "true"])
        XCTAssertNil(WarmRelaunchWarning.warning(for: test))
    }

    // MARK: - What it does not change

    func testTheGeneratedKotlinIsTheSameWithAndWithoutTheKey() throws {
        let context = StudioTestContext(relaunchHelper: "relaunchApp(extras = mapOf({{extras}}))")
        let sources = try [Self.acknowledged, ""].map { extra -> [String] in
            let test = try plan(flow([
                launch("FEATURE_X=0"), terminate, launch("FEATURE_X=1", extra: extra), visible
            ])).replacingTestContext(context)
            return try [EspressoEmitter().generate(test).source, ComposeEspressoEmitter().generate(test).source]
        }
        XCTAssertEqual(sources[0], sources[1])
        XCTAssertTrue(sources[0].allSatisfy { $0.contains("relaunchApp(") }, "\(sources[0])")
    }

    func testIOSAcceptsTheKeyWithTheSameGeneratedCode() async throws {
        let sources = try [Self.acknowledged, ""].map { extra in
            let test = try plan(flow([launch(), visible, launch(extra: extra), visible], platform: "ios"))
            XCTAssertNil(WarmRelaunchWarning.warning(for: test))
            return try XCUITestEmitter().generate(test).source
        }
        XCTAssertEqual(sources[0], sources[1])
        let found = await findings(flow([launch(), launch(extra: Self.acknowledged)], platform: "ios"))
        XCTAssertEqual(found, [])
    }

    /// `flow.json` is a flow the live tools run, and `device_launch_app` takes no such argument.
    func testTheCompiledFlowDoesNotPassTheKeyToTheLaunchTool() throws {
        let out = try makeScratchDirectory().url
        let json = flow([launch(), visible, terminate, launch(extra: Self.acknowledged), visible])
        let result = try generatePlan(json, out: out.path)
        XCTAssertEqual(result.exitCode, 0, result.output)
        let compiled = try String(contentsOf: out.appendingPathComponent("flow.json"), encoding: .utf8)
        XCTAssertTrue(compiled.contains("device_launch_app"), compiled)
        XCTAssertFalse(compiled.contains("warm_relaunch_ok"), compiled)
    }

    func testAWrittenFlowCarriesTheKeyOnlyWhenSet() throws {
        let json = flow([launch(), launch(extra: Self.acknowledged)])
        let decoded = try JSONDecoder().decode(TestFlow.self, from: Data(json.utf8))
        let written = try decoded.steps.map { try String(bytes: JSONEncoder().encode($0), encoding: .utf8) ?? "" }
        XCTAssertFalse(written[0].contains("warm_relaunch_ok"), written[0])
        XCTAssertTrue(written[1].contains(#""warm_relaunch_ok":true"#), written[1])
        XCTAssertEqual(try JSONDecoder().decode(TestFlow.self, from: JSONEncoder().encode(decoded)), decoded)
    }

    // MARK: - Misplaced

    private struct Misplaced {
        var steps: [String]
        var step: Int
        var message: String
    }

    func testTheKeyIsRefusedOnTheFirstLaunchAndOnOtherSteps() async throws {
        let tap = #"{ "tool": "tap_element", "arguments": { "id": "go" }"# + Self.acknowledged + " }"
        let cases = [
            Misplaced(steps: [launch(extra: Self.acknowledged), visible], step: 1, message: "the flow's first launch"),
            Misplaced(steps: [launch(), tap], step: 2, message: "device_launch_app step, not tap_element"),
            Misplaced(steps: [tap, launch()], step: 1, message: "device_launch_app step, not tap_element")
        ]
        for misplaced in cases {
            let (steps, step) = (misplaced.steps, misplaced.step)
            let message = misplaced.message
            let found = await findings(flow(steps))
            XCTAssertEqual(found.map(\.code), ["misplaced_step_key"], "\(found)")
            XCTAssertEqual(found.first?.step, step)
            XCTAssertEqual(found.first?.key, "warm_relaunch_ok")
            XCTAssertEqual(found.first?.severity, .error)
            XCTAssertTrue(found.first?.message.contains(message) == true, "\(found)")

            let refused = try generatePlan(flow(steps))
            XCTAssertEqual(refused.exitCode, 65, refused.output)
            XCTAssertTrue(refused.output.contains("step \(step) "), refused.output)
            XCTAssertTrue(refused.output.contains(message), refused.output)
        }
    }

    func testTheKeyIsRefusedOnACall() async throws {
        let directory = try makeScratchDirectory().url
        try Data(flow([visible]).utf8).write(to: directory.appendingPathComponent("home.amoo.json"))
        let call = #"{ "tool": "call", "arguments": { "flow": "home.amoo.json" }"# + Self.acknowledged + " }"
        let json = flow([launch(), call])
        let refused = try generatePlan(json, in: directory)
        XCTAssertEqual(refused.exitCode, 65, refused.output)
        XCTAssertTrue(refused.output.contains("warm_relaunch_ok belongs on a device_launch_app step"), refused.output)

        var context = FlowCheckContext(variables: ["device": "booted"], environment: [:])
        context.fileURL = directory.appendingPathComponent("main.amoo.json")
        let found = await checkFlow(Data(json.utf8), context: context)
        XCTAssertEqual(found.map(\.code), ["invalid_call"], "\(found)")
    }
}
