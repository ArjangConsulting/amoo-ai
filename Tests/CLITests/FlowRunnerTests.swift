import AmooTools

// swiftlint:disable multiline_arguments
@testable import CLI
import Foundation
import StudioProtocol
import XCTest

/// The flow runner's own behaviour — waits, screenshots, `on_error`, variables, multi-device
/// parsing — driven through a fake executor so none of it needs a device.
final class FlowRunnerTests: XCTestCase {
    private actor RecordingExecutor: ToolExecutor {
        private(set) var calls: [(tool: String, arguments: [String: String])] = []
        private var failing: Set<String>
        private var screenSummaries: [String]
        /// How long `take_screenshot` takes, as a capture of an app that is not idle can.
        private let screenshotDelay: Duration

        init(failing: Set<String> = [], screenSummaries: [String] = ["home"], screenshotDelay: Duration = .zero) {
            self.failing = failing
            self.screenSummaries = screenSummaries
            self.screenshotDelay = screenshotDelay
        }

        func execute(toolName: String, arguments: [String: String]) async -> ToolResult {
            calls.append((toolName, arguments))
            if toolName == "take_screenshot", screenshotDelay > .zero {
                try? await Task.sleep(for: screenshotDelay)
            }
            if toolName == "get_screen_context" {
                let summary = screenSummaries.count > 1 ? screenSummaries.removeFirst() : screenSummaries[0]
                return .success(summary)
            }
            return failing.contains(toolName) ? .error("\(toolName) boom") : .success("\(toolName) ok")
        }
    }

    private func flow(_ steps: [TestFlow.Step], onError: TestFlow.OnError = .stop) -> TestFlow {
        TestFlow(platform: "ios", onError: onError, steps: steps)
    }

    private func context(
        variables: [String: String] = [:], output: URL? = nil, environment: [String: String] = [:]
    ) -> FlowRunContext {
        var context = FlowRunContext(variables: variables, environment: environment, outputDirectory: output)
        context.sleep = { _ in }
        return context
    }

    // MARK: - decoding

    func testArgumentsMayBeJSONNumbersAndBooleans() throws {
        let decoded = try JSONDecoder().decode(TestFlow.self, from: Data("""
        { "platform": "ios", "vars": { "n": 3 }, "on_error": "continue", "steps": [
          { "tool": "assert_visible", "on_error": "stop", "repeat": 2,
            "arguments": { "id": "x", "timeout_ms": 5000, "first": true, "scale": 0.5 } } ] }
        """.utf8))

        let step = decoded.steps[0]
        XCTAssertEqual(step.arguments["timeout_ms"], "5000")
        XCTAssertEqual(step.arguments["first"], "true")
        XCTAssertEqual(step.arguments["scale"], "0.5")
        XCTAssertEqual(step.onError, .stop)
        XCTAssertEqual(step.repeatCount, 2)
        XCTAssertEqual(decoded.onError, .continue)
        XCTAssertEqual(decoded.vars["n"], "3")
    }

    // MARK: - on_error

    func testStopsAtTheFirstFailureByDefault() async {
        let executor = RecordingExecutor(failing: ["tap_element"])
        let result = await runFlowSteps(
            flow([.init(tool: "tap_element"), .init(tool: "press_back")]), executor: executor, context: context()
        )

        XCTAssertEqual(result.failed, 1)
        XCTAssertTrue(result.stopped)
        let calls = await executor.calls
        XCTAssertEqual(
            calls.map(\.tool), ["tap_element", "take_screenshot", "get_view_hierarchy"],
            "the failure's screen, then stop"
        )
    }

    /// Every failed step keeps the screen as it left it, next to report.json.
    func testAFailedStepSavesTheScreenItLeft() async throws {
        let executor = RecordingExecutor(failing: ["tap_element"])
        let output = try makeScratchDirectory().url
        let result = await runFlowSteps(
            flow([.init(name: "Sign in", tool: "tap_element")]), executor: executor, context: context(output: output)
        )

        let expected = output.appending(path: "01-sign-in-failure.png").path
        XCTAssertEqual(result.steps.first?.failureScreenshot, expected)
        XCTAssertTrue(result.lines[0].contains("screenshot: \(expected)"), result.lines[0])
        let screenshot = await executor.calls.first { $0.tool == "take_screenshot" }
        XCTAssertEqual(screenshot?.arguments["output"], expected)
        let tree = output.appending(path: "01-sign-in-failure.tree.txt").path
        XCTAssertTrue(result.lines[0].contains("view tree: \(tree)"), result.lines[0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: tree))
    }

    /// A step's `elapsed_ms` is its own time; a slow failure screenshot after it is not counted.
    func testAFailedStepsElapsedTimeLeavesOutItsScreenshot() async {
        let executor = RecordingExecutor(failing: ["tap_element"], screenshotDelay: .milliseconds(800))
        let result = await runFlowSteps(flow([.init(tool: "tap_element")]), executor: executor, context: context())

        XCTAssertNotNil(result.steps.first?.failureScreenshot)
        XCTAssertLessThan(result.steps.first?.elapsedMilliseconds ?? .max, 500)
    }

    func testAFailedOptionalStepTakesNoScreenshot() async {
        let executor = RecordingExecutor(failing: ["tap_element"])
        let result = await runFlowSteps(
            flow([.init(tool: "tap_element", optional: true)]), executor: executor, context: context()
        )

        XCTAssertNil(result.steps.first?.failureScreenshot)
        let calls = await executor.calls
        XCTAssertEqual(calls.map(\.tool), ["tap_element"])
    }

    func testContinuesPastAFailedStepWhenTheStepSaysSo() async {
        let executor = RecordingExecutor(failing: ["tap_element"])
        let result = await runFlowSteps(
            flow([.init(tool: "tap_element", onError: .continue), .init(tool: "press_back")]),
            executor: executor, context: context()
        )

        XCTAssertEqual(result.passed, 1)
        XCTAssertEqual(result.failed, 1)
        XCTAssertFalse(result.stopped)
        XCTAssertFalse(result.succeeded, "a continued failure still fails the run")
    }

    /// A step whose outcome does not matter to the check neither stops nor fails the run.
    func testAFailedOptionalStepIsReportedButDoesNotFailTheRun() async throws {
        let executor = RecordingExecutor(failing: ["dismiss_keyboard"])
        let result = await runFlowSteps(
            flow([.init(tool: "dismiss_keyboard", optional: true), .init(tool: "press_back")]),
            executor: executor, context: context()
        )

        XCTAssertEqual(result.passed, 1)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(result.optionalFailed, 1)
        XCTAssertTrue(result.succeeded)
        XCTAssertTrue(result.lines.first?.contains("(optional)") == true, "\(result.lines)")

        let decoded = try JSONDecoder().decode(TestFlow.Step.self, from: Data(#"{"tool": "x", "optional": true}"#.utf8))
        XCTAssertTrue(decoded.optional)
        let written = try String(bytes: JSONEncoder().encode(TestFlow.Step(tool: "x")), encoding: .utf8)
        XCTAssertFalse(written?.contains("optional") == true, "only steps that set it carry it")
    }

    /// A tap whose outcome the next step asserts skips its own after-tap read; any other tap, or one
    /// that chose a check, keeps it.
    func testATapFollowedByAnAssertionLeavesTheEffectCheckToTheAssertion() async {
        let executor = RecordingExecutor()
        _ = await runFlowSteps(
            flow([
                .init(tool: "tap_element", arguments: ["id": "a"]),
                .init(tool: "assert_visible", arguments: ["id": "b"]),
                .init(tool: "tap_element", arguments: ["id": "c"]),
                .init(tool: "press_back"),
                .init(tool: "tap_element", arguments: ["id": "d", "check_effect": "true"]),
                .init(tool: "wait_for", arguments: ["id": "e"]),
                .init(tool: "tap_element", arguments: ["id": "f"]),
                .init(tool: "wait_for", arguments: ["idle": "true"]),
                .init(tool: "tap_element", arguments: ["id": "g"]),
                .init(tool: "scroll_to_element", arguments: ["id": "h"])
            ]),
            executor: executor, context: context()
        )
        let taps = await executor.calls.filter { $0.tool == "tap_element" }
        XCTAssertEqual(taps.map { $0.arguments["check_effect"] }, ["false", nil, "true", nil, "false"])
    }

    func testFlowLevelContinueAppliesToEveryStep() async {
        let executor = RecordingExecutor(failing: ["tap_element"])
        let result = await runFlowSteps(
            flow([.init(tool: "tap_element"), .init(tool: "press_back")], onError: .continue),
            executor: executor, context: context()
        )

        XCTAssertEqual(result.passed, 1)
        XCTAssertEqual(result.failed, 1)
    }

    func testContinueOnErrorFlagOverridesAnExplicitStepStop() async {
        var context = context()
        context.continueOnError = true
        let result = await runFlowSteps(
            flow([.init(tool: "tap_element", onError: .stop), .init(tool: "press_back")]),
            executor: RecordingExecutor(failing: ["tap_element"]),
            context: context
        )

        XCTAssertEqual(result.passed, 1)
        XCTAssertEqual(result.failed, 1)
        XCTAssertFalse(result.stopped)
    }

    func testRepeatRunsAStepThatManyTimes() async {
        let executor = RecordingExecutor()
        let result = await runFlowSteps(
            flow([.init(tool: "press_back", repeatCount: 3)]), executor: executor, context: context()
        )

        XCTAssertEqual(result.passed, 3)
        XCTAssertTrue(result.lines[2].contains("[3/3]"), result.lines.joined(separator: "\n"))
    }

    // MARK: - variables

    func testVariablesInterpolateInsideLongerValuesAndFallBackToTheEnvironment() async {
        let executor = RecordingExecutor()
        _ = await runFlowSteps(
            flow([.init(tool: "set_text", arguments: ["value": "user-${n}@${HOST}"])]),
            executor: executor,
            context: context(variables: ["n": "7"], environment: ["HOST": "example.com"])
        )

        let calls = await executor.calls
        XCTAssertEqual(calls.first?.arguments["value"], "user-7@example.com")
    }

    func testAMissingVariableFailsTheStepWithoutRunningIt() async {
        let executor = RecordingExecutor()
        let result = await runFlowSteps(
            flow([.init(tool: "set_text", arguments: ["value": "${nope}"])]), executor: executor, context: context()
        )

        XCTAssertEqual(result.failed, 1)
        XCTAssertTrue(result.lines[0].contains("nope"), result.lines[0])
        let calls = await executor.calls
        XCTAssertEqual(
            calls.map(\.tool), ["take_screenshot", "get_view_hierarchy"],
            "only the failure's capture reaches the device"
        )
    }

    // MARK: - flow-only steps

    func testWaitForAnElementBecomesATimedVisibilityAssertion() async {
        let executor = RecordingExecutor()
        _ = await runFlowSteps(
            flow([.init(tool: "wait_for", arguments: ["id": "home.title"])]), executor: executor, context: context()
        )

        let calls = await executor.calls
        XCTAssertEqual(calls.first?.tool, "assert_visible")
        XCTAssertEqual(calls.first?.arguments["id"], "home.title")
        XCTAssertEqual(calls.first?.arguments["timeout_ms"], "10000")
    }

    func testWaitForIdleReturnsOnceTheScreenStopsChanging() async {
        let executor = RecordingExecutor(screenSummaries: ["blank", "loading", "home", "home", "home"])
        let result = await runFlowSteps(
            flow([.init(tool: "wait_for", arguments: ["idle": "true", "stable_ms": "500"])]),
            executor: executor, context: context()
        )

        XCTAssertTrue(result.succeeded, result.lines.joined(separator: "\n"))
        let calls = await executor.calls
        XCTAssertEqual(calls.count, 5)
    }

    func testWaitForIdleTimesOutWhileTheScreenKeepsChanging() async {
        let executor = RecordingExecutor(screenSummaries: (0 ..< 100).map(String.init))
        let result = await runFlowSteps(
            flow([.init(tool: "wait_for", arguments: ["idle": "true", "timeout_ms": "1000"])]),
            executor: executor, context: context()
        )

        XCTAssertEqual(result.failed, 1)
        XCTAssertTrue(result.lines[0].contains("still changing"), result.lines[0])
    }

    func testWaitNeedsADuration() async {
        let result = await runFlowSteps(
            flow([.init(tool: "wait")]), executor: RecordingExecutor(), context: context()
        )
        XCTAssertEqual(result.failed, 1)
    }

    func testWaitRejectsUnrepresentableSeconds() async {
        let steps = ["nan", "inf", "1e40"].map {
            TestFlow.Step(tool: "wait", arguments: ["seconds": $0], onError: .continue)
        }
        let result = await runFlowSteps(flow(steps), executor: RecordingExecutor(), context: context())
        XCTAssertEqual(result.failed, steps.count)
    }

    func testScreenshotIsNumberedByStepAndNamedFromTheStep() async throws {
        let scratch = try makeScratchDirectory()
        let executor = RecordingExecutor()
        let result = await runFlowSteps(
            flow([.init(tool: "press_back"), .init(name: "Task Detail: sheet", tool: "screenshot")]),
            executor: executor, context: context(output: scratch.url.appending(path: "shots"))
        )

        XCTAssertTrue(result.succeeded, result.lines.joined(separator: "\n"))
        let calls = await executor.calls
        let shot = try XCTUnwrap(calls.last)
        XCTAssertEqual(shot.tool, "take_screenshot")
        XCTAssertEqual(shot.arguments["return_image"], "false")
        XCTAssertTrue(shot.arguments["output"]?.hasSuffix("/shots/02-task-detail-sheet.png") == true, "\(shot)")
    }

    /// Flow captures kept native pixels even when the project asked for smaller ones, so an agent
    /// viewing a flow screenshot paid full-resolution image tokens.
    func testScreenshotScaleFollowsTheProjectAndTheStep() async throws {
        let scratch = try makeScratchDirectory()
        func scale(policy: ScreenshotPolicy, step: [String: String] = [:]) async throws -> String? {
            let executor = RecordingExecutor()
            var context = context(output: scratch.url)
            context.screenshotPolicy = policy
            _ = await runFlowSteps(
                flow([.init(tool: "screenshot", arguments: step)]),
                executor: executor,
                context: context
            )
            let calls = await executor.calls
            return try XCTUnwrap(calls.last).arguments["scale"]
        }
        let native = try await scale(policy: .standard)
        XCTAssertEqual(native, "1", "no project setting keeps native pixels for baselines")
        let projectScaled = try await scale(policy: ScreenshotPolicy(scale: 0.33))
        XCTAssertNil(projectScaled, "the project's scale is left to take_screenshot to apply")
        let stepScaled = try await scale(policy: ScreenshotPolicy(scale: 0.33), step: ["scale": "0.5"])
        XCTAssertEqual(stepScaled, "0.5")
    }

    func testScreenshotWithoutAnOutputDirectoryExplainsWhatToPass() async {
        let result = await runFlowSteps(
            flow([.init(tool: "screenshot")]), executor: RecordingExecutor(), context: context()
        )
        XCTAssertTrue(result.lines[0].contains("--output-dir"), result.lines[0])
    }

    func testFileStemsAreSafe() {
        XCTAssertEqual(flowFileStem("  Reports / Custom!! "), "reports-custom")
        XCTAssertEqual(flowFileStem("***"), "screen")
    }

    // MARK: - plans and parsing

    func testPlanGenerationDropsWaitsAndTurnsWaitForIntoAnAssertion() {
        XCTAssertNil(flowStepForPlan(.init(tool: "wait", arguments: ["duration_ms": "500"])))
        XCTAssertNil(flowStepForPlan(.init(tool: "screenshot")))
        XCTAssertNil(flowStepForPlan(.init(tool: "wait_for", arguments: ["idle": "true"])))
        XCTAssertEqual(flowStepForPlan(.init(tool: "wait_for", arguments: ["id": "x"]))?.tool, "assert_visible")
        let explicitSelector = flowStepForPlan(.init(tool: "wait_for", arguments: ["idle": "false", "id": "x"]))
        XCTAssertEqual(explicitSelector?.tool, "assert_visible")
        XCTAssertEqual(explicitSelector?.arguments, ["id": "x", "timeout_ms": "10000"])
        XCTAssertEqual(flowStepForPlan(.init(tool: "tap_element", arguments: ["id": "x"]))?.tool, "tap_element")
    }

    func testDevicesListParsesPortsAndRejectsGarbage() throws {
        let targets = try flowDeviceTargets(from: "AAA,BBB:22112")
        XCTAssertEqual(targets, [
            FlowDeviceTarget(parsing: "AAA"), FlowDeviceTarget(parsing: "BBB:22112")
        ].compactMap(\.self))
        XCTAssertEqual(targets[1].port, 22112)
        XCTAssertThrowsError(try flowDeviceTargets(from: "AAA:notaport"))
        XCTAssertEqual(try flowDeviceTargets(from: nil), [])
    }

    func testCLIParsesTheNewFlowFlagsBeforeTouchingADevice() async {
        let result = await CLIApp().run(args: ["flow", "/no/such.amoo.json", "--var", "badvalue"])
        XCTAssertEqual(result.exitCode, 64)
        XCTAssertTrue(result.output.contains("--var expects name=value"), result.output)
    }
}

/// Which flow steps save the screen.
extension FlowRunnerTests {
    /// With `screenshots=actions`, each action saves the screen it starts from, and a read does not.
    func testActionsSaveTheScreenBeforeEachAction() async throws {
        let executor = RecordingExecutor()
        let output = try makeScratchDirectory().url
        var context = context(output: output)
        context.screenshotCapture = .actions
        let result = await runFlowSteps(
            flow([.init(name: "Open settings", tool: "tap_element"), .init(tool: "assert_visible")]),
            executor: executor, context: context
        )

        let expected = output.appending(path: "01-open-settings-before.png").path
        XCTAssertEqual(result.steps.first?.beforeScreenshot, expected)
        XCTAssertNil(result.steps.last?.beforeScreenshot)
        let calls = await executor.calls
        XCTAssertEqual(calls.map(\.tool), ["take_screenshot", "tap_element", "assert_visible"])
        XCTAssertEqual(calls.first?.arguments["output"], expected)
        XCTAssertEqual(calls.first?.arguments["settle_timeout_ms"], "0", "one frame, not a settled capture")
    }

    func testOffSavesNoScreenEvenForAFailedStep() async {
        let executor = RecordingExecutor(failing: ["tap_element"])
        var context = context()
        context.screenshotCapture = .off
        let result = await runFlowSteps(flow([.init(tool: "tap_element")]), executor: executor, context: context)

        XCTAssertNil(result.steps.first?.failureScreenshot)
        let calls = await executor.calls
        XCTAssertEqual(calls.map(\.tool), ["tap_element"])
    }

    /// Without `--output-dir`, a flow on a runtime saves its screens in the runtime's run folder.
    func testAFlowOnARuntimeSavesItsScreensInTheRunsFolder() async throws {
        let executor = RecordingExecutor(failing: ["tap_element"])
        let run = try makeScratchDirectory().url
        var context = context()
        context.runDirectory = run
        let result = await runFlowSteps(
            flow([.init(name: "Sign in", tool: "tap_element")]), executor: executor, context: context
        )

        XCTAssertEqual(result.steps.first?.failureScreenshot, run.appending(path: "01-sign-in-failure.png").path)
    }
}

// swiftlint:enable multiline_arguments

final class FlowSystemDialogSwitchTests: XCTestCase {
    func testAFlowCanAnswerSystemDialogsForEveryStep() throws {
        let json = #"{"platform": "ios", "dismiss_system_dialogs": true, "steps": [{"tool": "current_app"}]}"#
        let flow = try JSONDecoder().decode(TestFlow.self, from: Data(json.utf8))
        XCTAssertTrue(flow.dismissSystemDialogs)
        let plain = try JSONDecoder().decode(TestFlow.self, from: Data(#"{"platform": "ios", "steps": []}"#.utf8))
        XCTAssertFalse(plain.dismissSystemDialogs)
    }
}
