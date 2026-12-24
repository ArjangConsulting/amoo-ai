import AmooCore
import AmooTools
@testable import CLI
import Foundation
import StudioProtocol
import TestCodeGenerator
import TestCommons
import TestSession
import XCTest

/// A flow extension's step written before the app's first launch runs before it in the generated
/// test, as it did when the flow ran, on every framework.
final class PreLaunchExtensionOrderTests: XCTestCase {
    /// Each extension's setup and teardown print their phase; each step prints its tool.
    private final class Emitter: FlowExtensionEmitting, @unchecked Sendable {
        func emit(prefix: String, request: Value, secrets _: ArtifactRedactor) throws -> Value {
            let fields = request.objectValue ?? [:]
            let phase = fields["phase"]?.stringValue ?? ""
            let tool = fields["step"]?.objectValue?["tool"]?.stringValue
            let text = tool.map { "\(prefix).\($0)" } ?? "\(prefix) \(phase)"
            return .object(["protocol": .int(1), "lines": .array([.string("print(\"\(text)\")")])])
        }
    }

    private let prepare = #"{ "tool": "fixture.prepare", "arguments": {} }"#
    private let launch = #"{ "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } }"#

    private func flowDirectory() throws -> URL {
        try makeScratchDirectory().url
    }

    private func plan(_ steps: [String], platform: String = "ios", in directory: URL? = nil) throws -> URL {
        let directory = try directory ?? flowDirectory()
        let flowURL = directory.appending(path: "check.amoo.json")
        let body = steps.joined(separator: ",\n")
        try #"{ "platform": "\#(platform)", "terminate_app_at_end": true, "steps": [\#(body)] }"#
            .write(to: flowURL, atomically: true, encoding: .utf8)
        let out = directory.appending(path: "out")
        let planned = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: flowURL.path,
            outputDirectory: out.path
        ))
        XCTAssertEqual(planned.exitCode, 0, planned.output)
        return out.appending(path: "plan.json")
    }

    private func generate(_ planURL: URL, toolkit: UIToolkit? = nil, contextPath: String? = nil) throws -> CLIResult {
        var emitters = StudioCodeEmitters(ios: XCUITestEmitter(), android: EspressoEmitter())
        emitters.register(ComposeEspressoEmitter(), for: .init(platform: .android, toolkit: .compose))
        return try runGenerateTestCommand(
            options: GenerateTestOptions(
                planPath: planURL.path,
                outputDirectory: nil,
                uiToolkit: toolkit,
                contextPath: contextPath,
                testName: "Example"
            ),
            emitters: emitters,
            extensionEmitter: Emitter()
        )
    }

    private func source(_ steps: [String], platform: String = "ios", toolkit: UIToolkit? = nil) throws -> String {
        let result = try generate(plan(steps, platform: platform), toolkit: toolkit)
        XCTAssertEqual(result.exitCode, 0, result.output)
        return result.output
    }

    private func storedPlan(_ url: URL) throws -> StudioCompiledPlan? {
        try JSONDecoder().decode(StudioAuthoredTest.self, from: Data(contentsOf: url)).compiledPlan
    }

    /// The offsets of `needles` in `source`, failing for any that is missing.
    private func offsets(of needles: [String], in source: String) throws -> [Int] {
        try needles.map { needle in
            let range = try XCTUnwrap(source.range(of: needle), "missing \(needle) in\n\(source)")
            return source.distance(from: source.startIndex, to: range.lowerBound)
        }
    }

    private func assertInOrder(
        _ needles: [String],
        in source: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let found = try offsets(of: needles, in: source)
        XCTAssertEqual(found, found.sorted(), "\(needles) out of order in\n\(source)", file: file, line: line)
    }

    /// One framework a flow generates for, and the call that launches the app there.
    private struct Framework {
        var platform: String
        var toolkit: UIToolkit?
        var launch: String
    }

    private let frameworks = [
        Framework(platform: "ios", toolkit: nil, launch: "app.launch()"),
        Framework(platform: "android", toolkit: .view, launch: "ActivityScenario.launch"),
        Framework(platform: "android", toolkit: .compose, launch: "ActivityScenario.launch")
    ]

    func testTheTwoOrdersGenerateDifferentTestsOnEveryFramework() throws {
        for framework in frameworks {
            let before = try source([prepare, launch], platform: framework.platform, toolkit: framework.toolkit)
            let after = try source([launch, prepare], platform: framework.platform, toolkit: framework.toolkit)

            XCTAssertNotEqual(before, after, "\(framework)")
            try assertInOrder([#"print("fixture.prepare")"#, framework.launch], in: before)
            try assertInOrder([framework.launch, #"print("fixture.prepare")"#], in: after)
        }
    }

    func testThePlanRecordsHowManyOperationsRunBeforeTheLaunch() throws {
        XCTAssertEqual(try storedPlan(plan([prepare, launch]))?.preLaunchOperations, 1)
        XCTAssertNil(try storedPlan(plan([launch, prepare]))?.preLaunchOperations)
        XCTAssertNil(
            try storedPlan(plan([#"{ "tool": "tap_element", "arguments": { "id": "go" } }"#]))?
                .preLaunchOperations
        )
    }

    func testStepsOnBothSidesOfTheLaunchKeepTheirOrderAfterEveryExtensionsSetup() throws {
        let steps = [
            #"{ "tool": "fixture.prepare", "arguments": {} }"#,
            #"{ "tool": "flags.enable", "arguments": { "name": "beta" } }"#,
            #"{ "tool": "fixture.seed", "arguments": {} }"#,
            #"{ "tool": "start_session", "arguments": { "app_id": "com.example.app" } }"#,
            #"{ "tool": "fixture.verify", "arguments": {} }"#,
            #"{ "tool": "tap_element", "arguments": { "id": "go" } }"#,
            #"{ "tool": "flags.disable", "arguments": {} }"#
        ]
        for framework in frameworks {
            let source = try source(steps, platform: framework.platform, toolkit: framework.toolkit)
            try assertInOrder([
                #"print("fixture setup")"#, #"print("flags setup")"#,
                #"print("fixture.prepare")"#, #"print("flags.enable")"#, #"print("fixture.seed")"#,
                framework.launch,
                #"print("fixture.verify")"#, "\"go\"", #"print("flags.disable")"#
            ], in: source)
            XCTAssertTrue(source.contains(#"print("fixture teardown")"#), source)
        }
    }

    func testAStepFromACalledFlowBeforeTheLaunchRunsBeforeIt() throws {
        let directory = try flowDirectory()
        try FileManager.default.createDirectory(at: directory.appending(path: "lib"), withIntermediateDirectories: true)
        try #"{ "platform": "ios", "steps": [ { "tool": "fixture.prepare", "arguments": {} } ] }"#
            .write(to: directory.appending(path: "lib/prepare.amoo.json"), atomically: true, encoding: .utf8)
        let planURL = try plan([
            #"{ "tool": "call", "arguments": { "flow": "lib/prepare.amoo.json" } }"#,
            launch,
            #"{ "tool": "fixture.verify", "arguments": {} }"#
        ], in: directory)
        XCTAssertEqual(try storedPlan(planURL)?.preLaunchOperations, 1)

        let result = try generate(planURL)
        XCTAssertEqual(result.exitCode, 0, result.output)
        try assertInOrder(
            [#"print("fixture.prepare")"#, "app.launch()", #"print("fixture.verify")"#],
            in: result.output
        )
    }

    func testARelaunchAfterwardsStaysWhereTheFlowHadIt() throws {
        let source = try source([
            prepare, launch,
            #"{ "tool": "tap_element", "arguments": { "id": "go" } }"#,
            #"{ "tool": "device_terminate_app", "arguments": { "app_id": "com.example.app" } }"#,
            launch,
            #"{ "tool": "fixture.verify", "arguments": {} }"#
        ])

        try assertInOrder([
            #"print("fixture.prepare")"#, "app.launch()", "\"go\"", "app.terminate()", #"print("fixture.verify")"#
        ], in: source)
    }

    func testABuiltInStepBeforeTheLaunchIsRefusedNotMoved() throws {
        let planURL = try plan([#"{ "tool": "tap_element", "arguments": { "id": "go" } }"#, launch])

        XCTAssertThrowsError(try generate(planURL)) { error in
            let message = "\(error)"
            XCTAssertTrue(message.contains("'tap_element'"), message)
            XCTAssertTrue(message.contains("before the app's first launch"), message)
        }
    }

    /// Under a harness that launches the app, the context's `preLaunchHook` takes the steps before the
    /// launch, after the extensions' setup, and `generate context` reports a malformed one.
    func testAHarnessThatLaunchesTheAppRunsThemInThePreLaunchHook() throws {
        let directory = try flowDirectory()
        let profile = directory.appending(path: "amoo.md")
        let context: (String) throws -> Void = { hook in
            try """
            ```amoo-context
            {"targetPlatform": "ios", "baseClass": "PreparingUITestCase", "harnessLaunchesApp": true,
             "synchronousLifecycle": true, "preLaunchHook": "\(hook)"}
            ```
            """.write(to: profile, atomically: true, encoding: .utf8)
        }
        try context("prepareLaunch() throws")
        let result = try generate(plan([prepare, launch], in: directory), contextPath: profile.path)
        XCTAssertEqual(result.exitCode, 0, result.output)
        try assertInOrder(
            [
                "override func prepareLaunch() throws",
                #"print("fixture setup")"#,
                #"print("fixture.prepare")"#,
                "override func setUpWithError()"
            ],
            in: result.output
        )

        try context("prepareLaunch()")
        let report = try runGenerateContextCommand(
            options: GenerateContextOptions(platform: .ios, contextPath: profile.path, json: true), directory: directory
        )
        XCTAssertTrue(report.output.contains("preLaunchHook"), report.output)
        XCTAssertTrue(report.output.contains("throws"), report.output)
    }

    func testCapabilitiesSayPreLaunchStepsAreGenerated() throws {
        let result = runCapabilitiesCommand([])
        let fields = try JSONDecoder().decode(Value.self, from: Data(result.output.utf8)).objectValue

        XCTAssertEqual(fields?["codegen"]?.objectValue?["pre_launch_steps"], .bool(true))
        XCTAssertEqual(fields?["codegen"]?.objectValue?["pre_launch_hook"], .bool(true))
        XCTAssertEqual(fields?["codegen"]?.objectValue?["selected_count"], .bool(true))
    }
}
