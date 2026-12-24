import AmooTools
@testable import CLI
import Foundation
import StudioProtocol
import TestCommons
import TestSession
import XCTest

/// A plan drops a flow's `wait` steps. Before an `assert_absent`, or an extension step that says so, that changes
/// what the check proves: the flow looks after the pause, the generated test as soon as it can.
final class DroppedWaitWarningTests: XCTestCase {
    private let launch = #"{ "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } }"#
    private let tap = #"{ "tool": "tap_element", "arguments": { "id": "save" } }"#
    private let wait = #"{ "tool": "wait", "arguments": { "duration_ms": 2000 } }"#
    private let absent = #"{ "tool": "assert_absent", "arguments": { "id": "error.banner" } }"#
    private let visible = #"{ "tool": "assert_visible", "arguments": { "id": "home.title" } }"#

    private func plan(
        _ steps: [String],
        vars: String = "{}",
        describer: any FlowExtensionDescribing = Describer(steps: [])
    ) throws -> StudioAuthoredTest {
        let url = try makeScratchDirectory().url.appendingPathComponent("save.amoo.json")
        let json = #"{ "platform": "ios", "vars": \#(vars), "steps": [ \#(steps.joined(separator: ", ")) ] }"#
        try Data(json.utf8).write(to: url)
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(flowPath: url.path), describer: describer)
        XCTAssertEqual(result.exitCode, 0, result.output)
        return try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
    }

    private func planWarnings(_ test: StudioAuthoredTest) -> [StudioPlanWarning] {
        let categories = ["wait_before_absence_dropped", "exact_count_wait_dropped"]
        return (test.compiledPlan?.warnings ?? []).filter { categories.contains($0.category?.rawValue ?? "") }
    }

    func testAWaitBeforeAnAbsenceCheckIsNamedInThePlanAndByGenerateTest() throws {
        let test = try plan([launch, tap, wait, absent])
        XCTAssertEqual(test.compiledPlan?.toolOperations?.map(\.tool), ["tap_element", "assert_not_visible"])
        let warnings = planWarnings(test)
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
        let warning = try XCTUnwrap(warnings.first)
        XCTAssertEqual(warning.kind, .notApplicable)
        XCTAssertEqual(warning.actionIndex, 1)
        XCTAssertEqual(warning.toolName, "assert_absent")
        XCTAssertEqual(warning.category?.rawValue, "wait_before_absence_dropped")
        XCTAssertEqual(warning.selector, "id=error.banner")
        XCTAssertTrue(warning.reason.contains("wait at flow step 3 (duration_ms=2000)"), warning.reason)
        XCTAssertTrue(warning.reason.contains("assert_absent at flow step 4 (id=error.banner)"), warning.reason)

        let printed = try XCTUnwrap(generateWarnings(for: test))
        XCTAssertTrue(printed.contains("warning: the wait at flow step 3 (duration_ms=2000)"), printed)
        XCTAssertEqual(test.compiledPlan?.excludedWarnings, [])
    }

    /// Checks, screenshots, idle waits and extension steps leave the app as it was, so the pause still
    /// counts for the absence check after them.
    func testTheWaitCountsAcrossStepsThatDoNotDriveTheApp() throws {
        let mark = Describer(steps: [#"{ "name": "mark", "description": "Marks a point in time." }"#])
        let steps = [
            launch, tap, wait, #"{ "tool": "screenshot" }"#,
            #"{ "tool": "wait_for", "arguments": { "idle": true } }"#,
            #"{ "tool": "example.mark", "arguments": {} }"#, visible,
            #"{ "tool": "wait", "arguments": { "seconds": "${pause}" } }"#, absent
        ]
        let test = try plan(steps, vars: #"{ "pause": "1" }"#, describer: mark)
        let warnings = planWarnings(test)
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
        let reason = try XCTUnwrap(warnings.first?.reason)
        XCTAssertTrue(reason.contains("waits at flow steps 3 (duration_ms=2000), 8 (seconds=1)"), reason)
        XCTAssertTrue(reason.contains("assert_absent at flow step 9"), reason)
    }

    func testAWaitBeforeASelectedCountOfZeroIsNamed() throws {
        let count = { (expected: String) in
            #"{ "tool": "assert_selected_count", "arguments": "#
                + #"{ "parent_id": "calendar.grid", "expected": "\#(expected)" } }"#
        }
        let warnings = try planWarnings(plan([launch, tap, wait, count("0")]))
        XCTAssertEqual(warnings.map(\.toolName), ["assert_selected_count"], "\(warnings)")
        XCTAssertEqual(warnings.first?.category?.rawValue, "wait_before_absence_dropped")
        XCTAssertEqual(try planWarnings(plan([launch, tap, wait, count("2")])), [])
    }

    func testOtherWaitsAreDroppedWithoutAWarning() throws {
        XCTAssertEqual(try planWarnings(plan([launch, wait, tap, absent])), [], "a tap follows the wait")
        XCTAssertEqual(try planWarnings(plan([launch, tap, wait, visible])), [], "a presence check waits by itself")
        XCTAssertEqual(try planWarnings(plan([launch, tap, absent, wait])), [], "the wait comes after the check")
        XCTAssertEqual(try planWarnings(plan([wait, launch, absent])), [], "the launch follows the wait")
    }

    func testRepeatedStepsAreNamedOnce() throws {
        let twice = { (step: String) in String(step.dropLast()) + #", "repeat": 2 }"# }
        let warnings = try planWarnings(plan([launch, tap, twice(wait), twice(absent)]))
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
        XCTAssertTrue(
            warnings.first?.reason.contains("flow step 3 (duration_ms=2000, repeat=2)") == true,
            "\(warnings)"
        )
        XCTAssertTrue(
            warnings.first?.reason.contains("assert_absent at flow step 4 (id=error.banner, repeat=2)") == true,
            "\(warnings)"
        )
    }

    // MARK: - Extension steps

    private func plan(
        _ steps: [String],
        vars: String = "{}",
        describing declared: String...
    ) throws -> (test: StudioAuthoredTest, describer: Describer) {
        let describer = Describer(steps: declared)
        return try (plan(steps, vars: vars, describer: describer), describer)
    }

    private func request(_ arguments: String, tool: String = "example.expect_calls") -> String {
        #"{ "tool": "\#(tool)", "arguments": { \#(arguments) } }"#
    }

    private func declaration(_ properties: String, name: String = "expect_calls") -> String {
        #"{ "name": "\#(name)", "description": "Checks calls, SECRETLY.", \#(properties) }"#
    }

    private var exactCount: String {
        declaration(#""check": { "kind": "exact_count", "argument": "count" }"#)
    }

    private var settling: String {
        declaration(#""needs_settle_when": ["distinct", "increasing"]"#)
    }

    func testAWaitBeforeADeclaredExactCountIsNamed() throws {
        for count in ["0", "2", #""2""#] {
            let (test, describer) = try plan(
                [launch, tap, wait, request("\"count\": \(count)")], describing: exactCount
            )
            let number = count.replacingOccurrences(of: "\"", with: "")
            let warnings = planWarnings(test)
            XCTAssertEqual(warnings.count, 1, "\(warnings)")
            let warning = try XCTUnwrap(warnings.first)
            XCTAssertEqual(warning.kind, .notApplicable)
            XCTAssertEqual(warning.actionIndex, 1)
            XCTAssertEqual(warning.toolName, "example.expect_calls")
            XCTAssertEqual(warning.category, .exactCountWaitDropped)
            XCTAssertTrue(warning.reason.contains("wait at flow step 3 (duration_ms=2000)"), warning.reason)
            XCTAssertTrue(
                warning.reason.contains("example.expect_calls at flow step 4 (count=\(number))"), warning.reason
            )
            XCTAssertFalse(warning.reason.contains("SECRETLY"), warning.reason)
            let printed = try XCTUnwrap(generateWarnings(for: test))
            XCTAssertTrue(printed.contains("warning: \(warning.reason)"), printed)
            XCTAssertEqual(describer.asked, ["example"])
        }
    }

    func testACountFromAFlowVariableIsRead() throws {
        let (test, _) = try plan(
            [launch, tap, wait, request(#""count": "${n}""#)], vars: #"{ "n": "0" }"#, describing: exactCount
        )
        XCTAssertEqual(planWarnings(test).count, 1)
    }

    func testAnArgumentThatIsNoWholeNumberIsNoExactCount() throws {
        for arguments in [
            #""method": "GET""#,
            #""count": { "min": 1 }"#,
            #""times": 1"#,
            #""count": true"#,
            #""count": -1"#,
            #""count": "-1""#,
            #""count": "+2""#,
            #""count": """#
        ] {
            let (test, _) = try plan([launch, tap, wait, request(arguments)], describing: exactCount)
            XCTAssertEqual(planWarnings(test), [], arguments)
        }
    }

    /// Each run has the same arguments, so the one warning, at the first run's action, is about all of them.
    func testARepeatedExtensionStepIsNamedOnceWithItsRepeat() throws {
        let repeated = String(request(#""count": 1"#).dropLast()) + #", "repeat": 3 }"#
        let (test, _) = try plan([launch, tap, wait, repeated], describing: exactCount)
        XCTAssertEqual(test.compiledPlan?.toolOperations?.count, 4)
        XCTAssertEqual(planWarnings(test).map(\.actionIndex), [1])
        let reason = try XCTUnwrap(planWarnings(test).first?.reason)
        XCTAssertTrue(reason.contains("example.expect_calls at flow step 4 (count=1, repeat=3)"), reason)
    }

    func testAWaitBeforeADeclaredAbsenceIsNamed() throws {
        let absence = declaration(#""check": { "kind": "absence" }"#, name: "no_errors")
        let (test, _) = try plan([launch, tap, wait, request("", tool: "example.no_errors")], describing: absence)
        XCTAssertEqual(planWarnings(test).map(\.category), [.waitBeforeAbsenceDropped])
        XCTAssertEqual(planWarnings(test).map(\.toolName), ["example.no_errors"])
    }

    /// Only the declaration counts: neither a step's name nor its arguments' names mean anything.
    func testAStepThatDeclaresNothingStaysQuietWhateverItIsCalled() throws {
        let plain = #"{ "name": "assert_request", "description": "Checks requests." }"#
        let later = declaration(#""check": { "kind": "at_most", "limit": "times" }"#, name: "assert_later")
        for tool in ["example.assert_request", "example.assert_later"] {
            let (test, _) = try plan(
                [launch, tap, wait, request(#""times": 1"#, tool: tool)], describing: plain, later
            )
            XCTAssertEqual(planWarnings(test), [], tool)
        }
    }

    func testAWaitMattersWhenAnArgumentTheStepSettlesForIsGiven() throws {
        for value in ["true", "0", #""false""#, #""""#, "[]"] {
            let (test, _) = try plan(
                [launch, tap, wait, request("\"increasing\": \(value)")], describing: settling
            )
            XCTAssertEqual(planWarnings(test).map(\.category), [.waitBeforeAbsenceDropped], value)
            let reason = try XCTUnwrap(planWarnings(test).first?.reason)
            XCTAssertTrue(reason.contains("example.expect_calls at flow step 4 (increasing)"), reason)
            XCTAssertEqual(generateWarnings(for: test)?.contains(reason), true)
        }
        for arguments in [#""distinct": false"#, #""increasing": null"#, #""count": 1"#, ""] {
            let (test, _) = try plan([launch, tap, wait, request(arguments)], describing: settling)
            XCTAssertEqual(planWarnings(test), [], arguments)
        }
    }

    func testAnOptionalStepIsWarnedAboutToo() throws {
        let optional = String(request(#""count": 1"#).dropLast()) + #", "optional": true }"#
        let (test, _) = try plan([launch, tap, wait, optional], describing: exactCount)
        XCTAssertEqual(planWarnings(test).map(\.category), [.exactCountWaitDropped])
        XCTAssertEqual(test.compiledPlan?.toolOperations?.last?.isOptional, true)
    }

    /// A step with both properties gets one warning, for its check when that applies.
    func testACheckComesBeforeNeedsSettleWhen() throws {
        let both = declaration(
            #""check": { "kind": "exact_count", "argument": "count" }, "needs_settle_when": ["distinct"]"#
        )
        let (test, _) = try plan(
            [
                launch, tap, wait, request(#""count": 1, "distinct": true"#),
                request(#""count": { "min": 1 }, "distinct": true"#)
            ],
            describing: both
        )
        XCTAssertEqual(planWarnings(test).map(\.category), [.exactCountWaitDropped, .waitBeforeAbsenceDropped])
    }

    /// One pause serves every check after it, until a step drives the app. The extension is asked once.
    func testAPauseCountsForEachCheckAfterIt() throws {
        let (test, describer) = try plan(
            [
                launch, tap, wait, request(#""count": 1"#), absent, request(#""count": 2"#), tap,
                request(#""count": 0"#)
            ],
            describing: exactCount
        )
        XCTAssertEqual(planWarnings(test).map(\.actionIndex), [1, 2, 3])
        XCTAssertEqual(
            planWarnings(test).map(\.category),
            [.exactCountWaitDropped, .waitBeforeAbsenceDropped, .exactCountWaitDropped]
        )
        XCTAssertEqual(describer.asked, ["example"])
    }

    func testTheExtensionIsNotAskedWhenNoPausePrecedesItsSteps() throws {
        let count = request(#""count": 1"#)
        for steps in [[launch, tap, count], [launch, wait, tap, count], [launch, tap, count, wait]] {
            let (test, describer) = try plan(steps, describing: exactCount)
            XCTAssertEqual(planWarnings(test), [])
            XCTAssertEqual(describer.asked, [])
        }
    }
}

/// Plans that cannot say whether a pause matters.
extension DroppedWaitWarningTests {
    private func refusal(
        _ step: String,
        describer: any FlowExtensionDescribing,
        vars: String = "{}"
    ) throws -> String {
        let scratch = try makeScratchDirectory().url
        let url = scratch.appendingPathComponent("save.amoo.json")
        let json = #"{ "platform": "ios", "vars": \#(vars), "steps": [ \#(launch), \#(tap), \#(wait), \#(step) ] }"#
        try Data(json.utf8).write(to: url)
        let out = scratch.appending(path: "out")
        let result = try runGeneratePlanCommand(
            options: GeneratePlanOptions(flowPath: url.path, outputDirectory: out.path), describer: describer
        )
        XCTAssertEqual(result.exitCode, 65, result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), "no plan is written")
        XCTAssertTrue(result.output.contains("example.expect_calls at flow step 4"), result.output)
        XCTAssertTrue(result.output.contains("the wait at flow step 3 (duration_ms=2000)"), result.output)
        return result.output
    }

    func testAnExtensionThatCannotBeAskedRefusesThePlan() throws {
        let step = request(#""count": 1"#)
        let missing = try refusal(step, describer: ProcessFlowExtensionDescriber(environment: [:]))
        XCTAssertTrue(missing.contains("amoo-ext-example is not installed"), missing)
        XCTAssertTrue(missing.contains("AMOO_EXTENSION_PATH"), missing)

        let names = try refusal(step, describer: Describer(steps: [#""expect_calls""#]))
        XCTAssertTrue(names.contains(#"steps[0] must be an object with "name" and "description""#), names)

        let other = try refusal(step, describer: Describer(steps: [declaration(#""x_a": 1"#, name: "mark")]))
        XCTAssertTrue(other.contains("example.expect_calls is not a step its extension offers"), other)
    }

    /// The plan cannot say whether the check is an exact count, and does not look in the environment.
    func testACountTheFlowDoesNotSetRefusesThePlan() throws {
        let describer = Describer(steps: [exactCount])
        for (count, vars) in [
            ("${EXPECTED_CALLS}", "{}"), ("1${EXPECTED_CALLS}", "{}"), ("${n}", #"{ "n": "${EXPECTED_CALLS}" }"#),
            // Always set in the environment.
            ("${PATH}", "{}")
        ] {
            let output = try refusal(request("\"count\": \"\(count)\""), describer: describer, vars: vars)
            let name = count == "${PATH}" ? count : "${EXPECTED_CALLS}"
            XCTAssertTrue(output.contains("takes its count, count, from \(name), which the flow's vars"), output)
            XCTAssertTrue(output.contains("No plan was written."), output)
        }
    }

    /// Where the count cannot be a whole number, or no pause precedes the step, there is nothing to decide.
    func testAnUnsetVariableThatDecidesNothingIsLeftAlone() throws {
        for arguments in [
            #""count": "about ${EXPECTED_CALLS}""#,
            #""count": "-${EXPECTED_CALLS}""#,
            #""count": { "min": "${EXPECTED_CALLS}" }"#,
            #""count": 1, "path": "${EXPECTED_CALLS}""#
        ] {
            let (test, _) = try plan([launch, tap, wait, request(arguments)], describing: exactCount)
            XCTAssertEqual(planWarnings(test).count, arguments.contains("path") ? 1 : 0, arguments)
        }
        let count = request(#""count": "${EXPECTED_CALLS}""#)
        XCTAssertEqual(try planWarnings(plan([launch, wait, tap, count], describing: exactCount).test), [])
        let (settled, _) = try plan(
            [launch, tap, wait, request(#""distinct": "${EXPECTED_CALLS}""#)], describing: settling
        )
        XCTAssertEqual(planWarnings(settled).map(\.category), [.waitBeforeAbsenceDropped])
    }

    /// A program that runs `script` for the describe request.
    private func program(_ script: String, timeout: Swift.Duration = .seconds(20)) throws
        -> ProcessFlowExtensionDescriber {
        let directory = try makeScratchDirectory().url
        let program = directory.appending(path: "amoo-ext-example")
        try "#!/bin/sh\n\(script)\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return ProcessFlowExtensionDescriber(
            environment: ["AMOO_EXTENSION_PATH": directory.path], timeout: timeout
        )
    }

    func testTheProgramIsAskedThroughItsDescribeVerb() throws {
        let describer = try program("""
        [ "$1" = describe ] || exit 9
        grep -q '"verb":"describe"' || exit 8
        echo '{ "protocol": 1, "description": "A stub.", "steps": [ \(exactCount) ] }'
        """)
        let test = try plan([launch, tap, wait, request(#""count": 1"#)], describer: describer)
        XCTAssertEqual(planWarnings(test).map(\.category), [.exactCountWaitDropped])
    }

    func testAFailingProgramRefusesThePlanWithItsMaskedStderr() throws {
        let step = request(#""count": 1"#)
        let vars = #"{ "api_token": "hunter2-token" }"#
        let failed = try refusal(step, describer: program("echo 'bad hunter2-token' >&2; exit 3"), vars: vars)
        XCTAssertTrue(failed.contains("amoo-ext-example describe exited 3: bad <redacted>"), failed)

        let version = try refusal(step, describer: program(#"echo '{ "protocol": 7 }'"#))
        XCTAssertTrue(version.contains("protocol 7"), version)
    }

    /// The second script waits for a child that holds its output open.
    func testAProgramThatDoesNotAnswerInTimeRefusesThePlan() throws {
        for script in ["exec sleep 30", "sleep 30; exit 0"] {
            let started = ContinuousClock.now
            let hung = try refusal(
                request(#""count": 1"#), describer: program(script, timeout: .milliseconds(300))
            )
            XCTAssertTrue(hung.contains("no reply in time"), hung)
            XCTAssertLessThan(started.duration(to: .now), .seconds(20), script)
        }
    }

    /// The child writes for 20 seconds unless it is ended with the script that started it.
    func testWhatAProgramThatDoesNotAnswerStartedIsEndedToo() async throws {
        let log = try makeScratchDirectory().url.appending(path: "child.log")
        let script = """
        (i=0; while [ $i -lt 200 ]; do echo tick >> '\(log.path)'; sleep 0.1; i=$((i+1)); done) &
        wait
        """
        let hung = try refusal(request(#""count": 1"#), describer: program(script, timeout: .seconds(2)))
        XCTAssertTrue(hung.contains("no reply in time"), hung)
        let written = try Data(contentsOf: log)
        XCTAssertFalse(written.isEmpty, "the child ran")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(try Data(contentsOf: log), written)
    }
}

/// Answers `describe` with `steps`, each written as JSON.
private final class Describer: FlowExtensionDescribing {
    private(set) var asked: [String] = []
    private let steps: [String]

    init(steps: [String]) {
        self.steps = steps
    }

    func describe(prefix: String, run _: FlowExtensionRun, secrets: ArtifactRedactor) throws
        -> FlowExtensionDescription {
        asked.append(prefix)
        let json = #"{ "description": "A stub.", "steps": [ \#(steps.joined(separator: ", ")) ] }"#
        let reply = try JSONDecoder().decode(Value.self, from: Data(json.utf8))
        return try FlowExtensionDescription(reply: reply, prefix: prefix, secrets: secrets)
    }
}
