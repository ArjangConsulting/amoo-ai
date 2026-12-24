import AmooTools
@testable import CLI
import Foundation
import StudioProtocol
import TestCommons
import XCTest

/// `activate_application` in a flow: checked before the run, and compiled to the plan's own operation.
final class ActivateApplicationFlowTests: XCTestCase {
    private func flow(_ steps: [String], platform: String = "ios") -> String {
        #"{ "platform": "\#(platform)", "steps": [ \#(steps.joined(separator: ", ")) ] }"#
    }

    private let launch = #"{ "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } }"#
    private let home = #"{ "tool": "press_home" }"#
    private let activate = #"{ "tool": "activate_application" }"#

    private func activating(_ appID: String) -> String {
        #"{ "tool": "activate_application", "arguments": { "app_id": "\#(appID)", "timeout_ms": "9000" } }"#
    }

    private func check(_ steps: [String]) async -> [FlowCheckFinding] {
        await checkFlow(
            Data(flow(steps).utf8),
            context: FlowCheckContext(variables: ["device": "booted"], environment: [:])
        )
    }

    private func plan(_ steps: [String], platform: String = "ios") throws -> StudioAuthoredTest {
        let url = try makeScratchDirectory().url.appendingPathComponent("flow.amoo.json")
        try Data(flow(steps, platform: platform).utf8).write(to: url)
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: url.path,
            outputDirectory: nil,
            contextPath: nil,
            testName: "Background",
            testDescription: nil
        ))
        XCTAssertEqual(result.exitCode, 0, result.output)
        return try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
    }

    func testCheckNeedsAnAppIDOnlyWithoutALaunchBefore() async {
        let missing = await check([home, activate])
        XCTAssertEqual(missing.map(\.code), ["invalid_argument"])
        XCTAssertEqual(missing.first?.step, 2)
        XCTAssertEqual(missing.first?.key, "app_id")
        let lateLaunch = await check([activate, launch])
        XCTAssertEqual(lateLaunch.map(\.step), [1])
        for steps in [[launch, home, activate], [home, activating("com.example.app")]] {
            let findings = await check(steps)
            XCTAssertEqual(findings, [])
        }
    }

    func testALaunchThatNamesNoAppIsNothingToDefaultTo() async {
        let findings = await check([#"{ "tool": "device_launch_app", "arguments": { "app_id": "" } }"#, activate])
        XCTAssertTrue(findings.contains { $0.step == 2 && $0.key == "app_id" }, "\(findings)")
    }

    /// The run's own check and the flow's step take the default from the same runtime.
    func testTheRuntimesLastLaunchIsTheDefaultOnItsOwnDevice() async throws {
        let store = try DeviceRuntimeStore(directory: makeScratchDirectory().url)
        var runtime = try store.start(platform: .ios, deviceID: "sim-1")
        let steps = Data(flow([home, activate]).utf8)
        var overrides = FlowOverrides(runtimeID: runtime.id, variables: ["device": "sim-1"])
        let before = await flowRunRefusal(steps, overrides: overrides, store: store)
        XCTAssertNotNil(before, "nothing launched on the runtime yet")

        runtime.launchedAppID = "com.example.app"
        runtime = try store.refresh(runtime)
        let after = await flowRunRefusal(steps, overrides: overrides, store: store)
        XCTAssertNil(after)
        overrides.deviceID = "sim-2"
        let elsewhere = await flowRunRefusal(steps, overrides: overrides, store: store)
        XCTAssertNotNil(elsewhere, "the app was launched on another device")
        XCTAssertEqual(
            runtimeLaunchedAppID(flag: nil, deviceID: nil, store: store, environment: ["AMOO_RUNTIME_ID": runtime.id]),
            "com.example.app"
        )
    }

    /// What `amoo flow` sends for a step that names no app.
    func testTheStepIsSentWithTheAppLaunchedLast() async throws {
        actor Recorder: ToolExecutor {
            private(set) var activated: [String?] = []

            func execute(toolName: String, arguments: [String: String]) async -> ToolResult {
                if toolName == "activate_application" {
                    activated.append(arguments["app_id"])
                }
                return toolName == "device_launch_app" ? .error("Not frontmost.") : .success("ok")
            }
        }
        let recorder = Recorder()
        var context = FlowRunContext(environment: [:], continueOnError: true)
        context.launchedApps = FlowLaunchedApps(lastAppID: "com.example.runtime")
        let steps = [activate, launch, activate, activating("com.example.other"), activate]
        let decoded = try JSONDecoder().decode(TestFlow.self, from: Data(flow(steps).utf8))
        _ = await runFlowSteps(decoded, executor: recorder, context: context)
        let activated = await recorder.activated
        // A launch that failed its check is still the app the flow is about.
        XCTAssertEqual(activated, ["com.example.runtime", "com.example.app", "com.example.other", "com.example.app"])
    }

    func testCheckRefusesAnUnknownArgument() async {
        let findings = await check([
            launch, #"{ "tool": "activate_application", "arguments": { "bundle": "com.example.app" } }"#
        ])
        XCTAssertEqual(findings.map(\.key), ["bundle"])
    }

    func testCompilesToThePlansArgumentlessOperation() throws {
        for platform in ["ios", "android"] {
            for step in [activate, activating("com.example.app")] {
                let test = try plan([launch, home, step], platform: platform)
                let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
                XCTAssertEqual(operations.map(\.tool), ["press_home", "activate_application"])
                XCTAssertEqual(operations.last?.arguments, [:])
            }
        }
    }

    func testAnActivationOfAnotherAppIsLeftOutOfThePlan() throws {
        let test = try plan([launch, home, activating("com.example.other")])
        XCTAssertEqual(test.compiledPlan?.toolOperations?.map(\.tool), ["press_home"])
    }
}
