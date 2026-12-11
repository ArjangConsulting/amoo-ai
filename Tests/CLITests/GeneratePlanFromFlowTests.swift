import AmooTools
@testable import CLI
import Foundation
@testable import SessionCompiler
import StudioProtocol
import TestCodeGenerator
import TestCommons
import XCTest

// Compact inline fixtures keep each scenario's input beside its expectation.
// swiftlint:disable multiline_arguments

/// `amoo generate plan --from-flow` authors a plan from a hand-written `*.amoo.json`, so the
/// plan -> test pipeline works without ever running the MCP session recorder.
final class GeneratePlanFromFlowTests: XCTestCase {
    private let flowJSON = """
    {
      "platform": "ios",
      "steps": [
        { "name": "Launch", "tool": "device_launch_app",
          "arguments": { "app_id": "com.example.app", "launch_args": "-UITest,1",
                         "environment": "SKIP_ONBOARDING=1" } },
        { "tool": "tap_element", "arguments": { "id": "tab.reports", "index": "1" } },
        { "tool": "tap_element", "arguments": { "id": "tab.reports", "index": "1" } },
        { "tool": "set_text", "arguments": { "id": "email", "value": "user@example.com" } },
        { "tool": "assert_visible", "arguments": { "id": "reports.title" } }
      ]
    }
    """

    private func writeFlow(_ json: String) throws -> String {
        let url = try makeScratchDirectory().url.appendingPathComponent("flow.amoo.json")
        try Data(json.utf8).write(to: url)
        return url.path
    }

    private func plan(from json: String, testName: String? = "Reports Flow") throws -> StudioAuthoredTest {
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: writeFlow(json), outputDirectory: nil, contextPath: nil,
            testName: testName, testDescription: nil
        ))
        XCTAssertEqual(result.exitCode, 0, result.output)
        return try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
    }

    func testCompilesAnAuthoredFlowIntoAPlanWithoutALaunchStep() throws {
        let test = try plan(from: flowJSON)
        let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(operations.map(\.tool), ["tap_element", "tap_element", "set_text", "assert_visible"])
        XCTAssertEqual(test.requirements?.appId, "com.example.app")
        XCTAssertEqual(test.requirements?.launchArguments, ["-UITest", "1"])
        XCTAssertEqual(test.requirements?.launchEnvironment, ["SKIP_ONBOARDING": "1"])
        XCTAssertEqual(test.name, "Reports Flow")
    }

    /// Two deliberate identical taps stay two steps, and the pick survives into the generated test.
    func testDuplicateStepsAndPickArgumentsReachTheGeneratedXCUITest() throws {
        let test = try plan(from: flowJSON)
        let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(operations[0].arguments["index"], "1")
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(
            source.contains(#"matching(identifier: "tab.reports").element(boundBy: 1)"#),
            source
        )
    }

    /// A flow's own `vars` reach the plan as `amoo flow` would run them; environment-only names,
    /// where credentials live, stay as written and never land in generated code.
    func testFlowVarsResolveAndRepeatsExpandButEnvironmentNamesStayLiteral() throws {
        let test = try plan(from: """
        {
          "platform": "ios",
          "vars": { "app_id": "com.example.app", "theme": "Dark" },
          "steps": [
            { "tool": "device_launch_app", "arguments": { "app_id": "${app_id}" } },
            { "tool": "tap_element", "arguments": { "label": "${theme}", "first": "true" } },
            { "tool": "scroll", "arguments": { "direction": "down" }, "repeat": 2 },
            { "tool": "set_text", "arguments": { "id": "password", "value": "${AMOO_TEST_PASSWORD}" } }
          ]
        }
        """)
        let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(test.requirements?.appId, "com.example.app")
        XCTAssertEqual(operations.first?.arguments["label"], "Dark")
        XCTAssertEqual(operations.filter { $0.tool == "scroll" }.count, 2)
        XCTAssertEqual(operations.last?.arguments["value"], "${AMOO_TEST_PASSWORD}")
        let unresolved = test.compiledPlan?.warnings?.filter { $0.kind == .redacted } ?? []
        XCTAssertEqual(unresolved.count, 1, "\(unresolved)")
        XCTAssertEqual(unresolved.first?.toolName, "set_text")
        XCTAssertTrue(unresolved.first?.reason.contains("${AMOO_TEST_PASSWORD}") == true, "\(unresolved)")
    }

    func testAPlanKeepsTheWrittenFormOfEachReferencedArgumentBesideItsValue() throws {
        let test = try plan(from: """
        {
          "platform": "ios",
          "vars": { "account_email": "", "row": "7", "prefix": "Account" },
          "steps": [
            { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
            { "tool": "fill_field", "arguments": { "id": "email", "value": "${account_email}" } },
            { "tool": "tap_element", "arguments": { "id": "row.${row}", "label": "${prefix} ${missing}" } },
            { "tool": "tap_element", "arguments": { "id": "plain" } },
            { "tool": "example.seed", "arguments": { "user": { "email": "${account_email}" }, "count": 2 } }
          ]
        }
        """)
        let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(operations.map(\.tool), ["set_text", "tap_element", "tap_element", "example.seed"])
        // The plan still holds the filled-in values; the written form sits beside them.
        XCTAssertEqual(operations[0].arguments["value"], "")
        XCTAssertEqual(operations[0].references, ["value": "${account_email}"])
        XCTAssertEqual(operations[1].arguments["id"], "row.7")
        XCTAssertEqual(operations[1].references, ["id": "row.${row}", "label": "${prefix} ${missing}"])
        XCTAssertNil(operations[2].references)
        let written = try XCTUnwrap(operations[3].references?[StudioExtensionCode.argumentsJSONArgument])
        XCTAssertEqual(
            try JSONDecoder().decode(Value.self, from: Data(written.utf8)),
            .object(["user": .object(["email": .string("${account_email}")]), "count": .int(2)])
        )

        let plain = try plan(from: flowJSON)
        XCTAssertTrue(plain.compiledPlan?.toolOperations?.allSatisfy { $0.references == nil } == true)
        let encoded = try XCTUnwrap(String(bytes: JSONEncoder().encode(plain), encoding: .utf8))
        XCTAssertFalse(encoded.contains("references"), "a plan without references keeps today's shape")
    }

    func testAVarMappedToAnExpressionIsWrittenAsThatExpressionInBothLanguages() throws {
        let flow = """
        {
          "platform": "%@",
          "vars": { "account_email": "", "greeting": "Hello" },
          "steps": [
            { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
            { "tool": "set_text", "arguments": { "id": "email", "value": "${account_email}" } },
            { "tool": "assert_visible", "arguments": { "label": "${greeting}, ${account_email}! 100$" } },
            { "tool": "set_text", "arguments": { "id": "password", "value": "${ACCOUNT_PASSWORD}" } }
          ]
        }
        """
        let context = StudioTestContext(varExpressions: [
            "account_email": "account.email", "ACCOUNT_PASSWORD": "account.password"
        ])

        let ios = try plan(from: flow.replacingOccurrences(of: "%@", with: "ios"))
        XCTAssertEqual(ios.compiledPlan?.vars?["account_email"], "")
        XCTAssertTrue(ios.compiledPlan?.warnings?.contains { $0.kind == .redacted } ?? false)
        let swift = try XCUITestEmitter().generate(VarExpressions.applying(to: ios.replacingTestContext(context)))
            .source
        XCTAssertTrue(swift.contains("replaceText(in: emailField, with: account.email)"), swift)
        XCTAssertTrue(swift.contains(#""Hello, \(account.email)! 100$""#), swift)
        XCTAssertTrue(swift.contains("replaceText(in: passwordField, with: account.password)"), swift)
        XCTAssertFalse(swift.contains("${"), swift)

        let android = try plan(from: flow.replacingOccurrences(of: "%@", with: "android"))
        let kotlin = try EspressoEmitter().generate(
            VarExpressions.applying(to: android.replacingTestContext(context))
        ).source
        XCTAssertTrue(kotlin.contains("account.email"), kotlin)
        XCTAssertTrue(kotlin.contains(#""Hello, ${account.email}! 100\$""#), kotlin)

        let lifted = try VarExpressions.applying(to: ios.replacingTestContext(context))
        XCTAssertEqual(lifted.compiledPlan?.warnings?.filter { $0.kind == .redacted }, [], "every reference is mapped")
        let unmapped = try VarExpressions.applying(to: ios.replacingTestContext(
            StudioTestContext(varExpressions: ["account_email": "account.email"])
        ))
        XCTAssertEqual(unmapped.compiledPlan?.warnings?.filter { $0.kind == .redacted }.count, 1)
    }

    func testAMappedVarInANonTextArgumentStopsGeneration() throws {
        let test = try plan(from: """
        { "platform": "ios", "vars": { "wait": "500" }, "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
          { "tool": "assert_visible", "arguments": { "id": "home", "timeout_ms": "${wait}" } } ] }
        """)
        XCTAssertThrowsError(try VarExpressions.applying(to: test.replacingTestContext(
            StudioTestContext(varExpressions: ["wait": "timeouts.short"])
        ))) { error in
            XCTAssertEqual(
                error as? TestCodeGeneratorError,
                .varExpressionInNonTextArgument(tool: "assert_visible", argument: "timeout_ms", name: "wait")
            )
        }
    }

    /// Without `--test-name`, a flow names its test by its file, so generated classes are told apart.
    func testAFlowNamesItsTestByItsFile() throws {
        let directory = try makeScratchDirectory().url
        let flowURL = directory.appendingPathComponent("sign-out.amoo.json")
        try Data(flowJSON.utf8).write(to: flowURL)
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: flowURL.path, outputDirectory: nil, contextPath: nil, testName: nil, testDescription: nil
        ))
        let test = try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
        XCTAssertEqual(test.name, "sign-out")
        XCTAssertTrue(try XCUITestEmitter().generate(test).source.contains("final class SignOutTest:"))
        XCTAssertEqual(testName(forFlowAt: URL(fileURLWithPath: "/flows/checkout.json")), "checkout")
        XCTAssertEqual(try plan(from: flowJSON).name, "Reports Flow", "--test-name wins")
    }

    /// A `credential` fill carries no value, so the plan stands the redaction placeholder in for it
    /// and warns `redacted`; generation then stops at that step instead of failing on a missing
    /// argument.
    func testCredentialFillIsARedactedStepThatStopsGeneration() throws {
        let test = try plan(from: """
        {
          "platform": "ios",
          "steps": [
            { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
            { "tool": "fill_field", "arguments": { "id": "login.password", "credential": "mock-user#password" } }
          ]
        }
        """)
        let operation = try XCTUnwrap(test.compiledPlan?.toolOperations?.last)
        XCTAssertEqual(operation.tool, "set_text")
        XCTAssertEqual(operation.arguments["value"], "<redacted, credential mock-user#password>")
        let redacted = test.compiledPlan?.warnings?.filter { $0.kind == .redacted } ?? []
        XCTAssertEqual(redacted.map(\.toolName), ["fill_field"], "\(redacted)")
        let pipeline = StudioTestGenerationPipeline(emitters: StudioCodeEmitters())
        XCTAssertThrowsError(try pipeline.checkCompleteness(test, allowIncomplete: true)) { error in
            guard case StudioGenerationError.redacted = error else {
                return XCTFail("expected a redacted refusal, got \(error)")
            }
        }
    }

    /// A flow variable the flow does not define would be typed as the literal `${name}`, so
    /// generation refuses it; text that only looks like one, such as `${}` or `${a b}`, is input.
    func testOnlyIdentifierReferencesCountAsUnresolvedVariables() {
        XCTAssertEqual(SessionPlanCompiler.unresolvedVariableNames(in: "${password} and ${_x1}"), ["password", "_x1"])
        XCTAssertEqual(SessionPlanCompiler.unresolvedVariableNames(in: "${} ${a b} ${1x} $ {y} {z}"), [])
    }

    /// The first launch configures the test; a later one that only drops the reset key is a
    /// relaunch that keeps state, as a flow that checks a setting survives a relaunch needs.
    func testASecondLaunchWithoutTheResetKeyCompilesToARelaunch() throws {
        let test = try plan(from: """
        {
          "platform": "ios",
          "steps": [
            { "tool": "device_launch_app",
              "arguments": { "app_id": "com.example.app", "environment": "AUTOMATED=1,RESET_STATE=1" } },
            { "tool": "tap_element", "arguments": { "id": "layout.horizontal" } },
            { "tool": "device_launch_app",
              "arguments": { "app_id": "com.example.app", "environment": "AUTOMATED=1" } },
            { "tool": "assert_selected", "arguments": { "id": "layout.horizontal", "expected": "true" } }
          ]
        }
        """)
        let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(operations.map(\.tool), ["tap_element", "relaunch_application", "assert_selected"])
        XCTAssertEqual(operations[1].arguments["without_environment"], "RESET_STATE")
        XCTAssertEqual(test.requirements?.launchEnvironment, ["AUTOMATED": "1", "RESET_STATE": "1"])
    }

    func testRejectsAnEmptyFlowAndAnUnknownPlatform() throws {
        let empty = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: writeFlow(#"{"platform":"ios","steps":[]}"#), outputDirectory: nil, contextPath: nil,
            testName: nil, testDescription: nil
        ))
        XCTAssertEqual(empty.exitCode, 64)
        let unknown = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: writeFlow(#"{"platform":"web","steps":[{"tool":"tap_element","arguments":{"id":"a"}}]}"#),
            outputDirectory: nil, contextPath: nil, testName: nil, testDescription: nil
        ))
        XCTAssertEqual(unknown.exitCode, 64)
    }

    func testNativeAuditAssertionBlocksIncompleteExport() throws {
        let test = try plan(from: """
        {
          "platform": "ios",
          "steps": [
            { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
            { "tool": "audit_accessibility_native", "arguments": { "app_id": "com.example.app" } },
            { "tool": "audit_accessibility_native",
              "arguments": { "app_id": "com.example.app", "fail_on_issues": true } }
          ]
        }
        """)
        let warnings = try XCTUnwrap(test.compiledPlan?.excludedWarnings)
        XCTAssertEqual(warnings.map(\.toolName), ["audit_accessibility_native"])
        XCTAssertEqual(warnings.map(\.actionIndex), [1])
    }

    func testWritesPlanAndFlowIntoTheOutputDirectory() throws {
        let out = try makeScratchDirectory().url.appendingPathComponent("out").path
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: writeFlow(flowJSON), outputDirectory: out, contextPath: nil,
            testName: "ReportsFlow", testDescription: nil
        ))
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out + "/plan.json"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: out + "/flow.json"))
    }

    func testFlagParsingRequiresExactlyOneInput() throws {
        let parsed = try parseGeneratePlanOptions(args: ["--from-flow", "f.amoo.json", "--out", "o"])
        XCTAssertEqual(parsed.flowPath, "f.amoo.json")
        XCTAssertNil(parsed.reportPath)
        XCTAssertThrowsError(try parseGeneratePlanOptions(args: ["--report", "r.json", "--from-flow", "f.amoo.json"]))
        XCTAssertThrowsError(try parseGeneratePlanOptions(args: ["--out", "o"]))
    }

    func testHelpDocumentsFromFlowWithAnExample() {
        let help = renderGeneratePlanHelp()
        XCTAssertTrue(help.contains("--from-flow"))
        XCTAssertTrue(help.contains("amoo generate plan --from-flow"))
    }

    /// The checked-in example flow is a valid input.
    func testShippedExampleFlowCompiles() throws {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/sign-in.amoo.json").path
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: path, outputDirectory: nil, contextPath: nil, testName: "SignIn", testDescription: nil
        ))
        XCTAssertEqual(result.exitCode, 0, result.output)
        let test = try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(result.output.utf8))
        XCTAssertEqual(test.compiledPlan?.toolOperations?.count, 4)
    }
}

// swiftlint:enable multiline_arguments
