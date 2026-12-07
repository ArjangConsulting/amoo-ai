import AmooCore
@testable import CLI
import Foundation
import StudioProtocol
import TestCodeGenerator
import TestCommons
import XCTest

// Compact authored-test fixtures keep the complete input visible beside each expectation.
// swiftlint:disable multiline_arguments
final class GenerateCommandTests: XCTestCase {
    private var emitters: StudioCodeEmitters {
        var result = StudioCodeEmitters(ios: XCUITestEmitter(), android: EspressoEmitter())
        result.register(ComposeEspressoEmitter(), for: .init(platform: .android, toolkit: .compose))
        return result
    }

    private func writePlan(_ test: StudioAuthoredTest) throws -> String {
        let url = try makeScratchDirectory().url.appendingPathComponent("plan.json")
        try JSONEncoder().encode(test).write(to: url)
        return url.path
    }

    private func writeContext(_ context: StudioTestContext) throws -> String {
        let url = try makeScratchDirectory().url.appendingPathComponent("test-context.json")
        try JSONEncoder().encode(context).write(to: url)
        return url.path
    }

    private func makeTest(warnings: [StudioPlanWarning]) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Sign In",
            description: "",
            platform: .ios,
            steps: [.init(id: "step-1", instruction: "Tap submit", expected: "Signed in")],
            compiledPlan: .init(
                compiler: "session-compiler",
                compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: "tap_element", arguments: ["id": "submit"])],
                warnings: warnings
            )
        )
    }

    func testGeneratesWhenThePlanCompiledCleanly() throws {
        let path = try writePlan(makeTest(warnings: []))

        let result = try runGenerateTestCommand(
            options: GenerateTestOptions(planPath: path, outputDirectory: nil),
            emitters: emitters
        )

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("class SignInTest"))
    }

    func testRefusesToGenerateAnIncompleteTestAndNamesTheMissingSteps() throws {
        let path = try writePlan(makeTest(warnings: [
            .init(kind: .excluded, actionIndex: 2, toolName: "scroll", reason: "no Studio tool equivalent")
        ]))

        let result = try runGenerateTestCommand(
            options: GenerateTestOptions(planPath: path, outputDirectory: nil),
            emitters: emitters
        )

        // Silently emitting a shorter test is the failure this guards against — the user would
        // then debug a test that never contained the step they recorded.
        XCTAssertEqual(result.exitCode, 65)
        XCTAssertTrue(result.output.contains("scroll"), "should name the tool that went missing")
        XCTAssertTrue(result.output.contains("step 2"), "should name where it went missing")
        XCTAssertTrue(result.output.contains("--allow-incomplete"), "should say how to proceed anyway")
        XCTAssertFalse(result.output.contains("class SignInTest"), "must not emit code")
    }

    func testAllowIncompleteGeneratesAnyway() throws {
        let path = try writePlan(makeTest(warnings: [
            .init(kind: .excluded, actionIndex: 2, toolName: "scroll", reason: "no Studio tool equivalent")
        ]))

        let result = try runGenerateTestCommand(
            options: GenerateTestOptions(planPath: path, outputDirectory: nil, allowIncomplete: true),
            emitters: emitters
        )

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("class SignInTest"))
        XCTAssertTrue(result.output.contains("XCTFail(\"Uncompiled required action 2 (scroll):"))
    }

    func testGenerationNameOverrideSanitizesInvalidCharacters() throws {
        let path = try writePlan(makeTest(warnings: []))
        let options = try parseGenerateTestOptions(args: ["--plan", path, "--test-name", "42 delete/add tasks!"])
        let result = try runGenerateTestCommand(options: options, emitters: emitters)
        XCTAssertTrue(result.output.contains("func test_42DeleteAddTasks()"))
    }

    func testLaunchConfigurationIsSortedAndEmittedBeforeLaunch() throws {
        let test = StudioAuthoredTest(
            formatVersion: 1, name: "Launch", description: "", platform: .ios, steps: [],
            requirements: .init(launchArguments: ["-reset"], launchEnvironment: ["Z": "2", "A": "1"]),
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "op", tool: "press_back")
            ])
        )
        let result = try runGenerateTestCommand(
            options: .init(planPath: writePlan(test), outputDirectory: nil), emitters: emitters
        )
        XCTAssertTrue(result.output.contains("app.launchArguments = [\"-reset\"]"))
        XCTAssertLessThan(
            try XCTUnwrap(result.output.range(of: "launchEnvironment[\"A\"]")?.lowerBound),
            try XCTUnwrap(result.output.range(of: "launchEnvironment[\"Z\"]")?.lowerBound)
        )
    }

    func testOutputNameCollisionUsesStableNumericSuffixWithoutOverwriting() throws {
        let directory = try makeScratchDirectory().url.appendingPathComponent("output")
        let options = try GenerateTestOptions(
            planPath: writePlan(makeTest(warnings: [])),
            outputDirectory: directory.path
        )
        _ = try runGenerateTestCommand(options: options, emitters: emitters)
        let second = try runGenerateTestCommand(options: options, emitters: emitters)
        XCTAssertTrue(second.output.hasSuffix("SignIn2Test.swift"))
        let source = try String(contentsOf: directory.appendingPathComponent("SignIn2Test.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("class SignIn2Test"))
        let metadataURL = URL(fileURLWithPath: options.planPath).deletingLastPathComponent()
            .appendingPathComponent("provenance/SignIn2Test.swift.provenance.json")
        let metadata = try XCTUnwrap(
            JSONSerialization
                .jsonObject(with: Data(contentsOf: metadataURL)) as? [String: Any]
        )
        XCTAssertEqual(metadata["sourcePlan"] as? String, options.planPath)
        let plan = try XCTUnwrap(metadata["effectivePlan"] as? [String: Any])
        XCTAssertEqual(plan["name"] as? String, "Sign In 2")
    }

    func testRedactedValuesBlockGenerationUntilTheyAreReplacedWithFixtures() throws {
        let path = try writePlan(makeTest(warnings: [
            .init(kind: .approximate, actionIndex: 0, toolName: "assert_visible", reason: "loose selector"),
            .init(kind: .notApplicable, actionIndex: 1, toolName: "find_elements", reason: "inspection only"),
            .init(kind: .redacted, actionIndex: 3, toolName: "set_text", reason: "redacted value")
        ]))

        let result = try runGenerateTestCommand(
            options: GenerateTestOptions(planPath: path, outputDirectory: nil),
            emitters: emitters
        )

        XCTAssertEqual(result.exitCode, 65)
        XCTAssertTrue(result.output.contains("redacted value"))
        XCTAssertTrue(result.output.contains("fixture"))
        XCTAssertFalse(result.output.contains("class SignInTest"))
    }

    func testPlansWrittenBeforeWarningsExistedStillGenerate() throws {
        let path = try writePlan(StudioAuthoredTest(
            formatVersion: 1,
            name: "Legacy",
            description: "",
            platform: .ios,
            steps: [],
            compiledPlan: .init(
                compiler: "ai",
                compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: "tap_element", arguments: ["id": "submit"])]
            )
        ))

        let result = try runGenerateTestCommand(
            options: GenerateTestOptions(planPath: path, outputDirectory: nil),
            emitters: emitters
        )

        XCTAssertEqual(result.exitCode, 0)
    }

    func testAllowIncompleteFlagParsesWithoutConsumingTheNextArgument() throws {
        let options = try parseGenerateTestOptions(args: ["--allow-incomplete", "--plan", "p.json", "--out", "dir"])

        XCTAssertEqual(options.planPath, "p.json")
        XCTAssertEqual(options.outputDirectory, "dir")
        XCTAssertTrue(options.allowIncomplete)
    }

    func testContextFlagOverridesPlanContextAndEnablesApprovedHelpers() throws {
        let path = try writePlan(StudioAuthoredTest(
            formatVersion: 1,
            name: "Sign In",
            description: "",
            platform: .ios,
            steps: [],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: [.init(
                id: "op-1",
                tool: "tap_element",
                arguments: ["email": "user@example.com"],
                helper: "signIn"
            )])
        ))
        let contextPath = try writeContext(.init(
            imports: ["AppTestSupport"],
            helpers: [.init(name: "signIn", callTemplate: "signIn(email: {{email}})")]
        ))

        let options = try parseGenerateTestOptions(args: ["--plan", path, "--context", contextPath])
        let result = try runGenerateTestCommand(options: options, emitters: emitters)

        XCTAssertEqual(options.contextPath, contextPath)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("import AppTestSupport"))
        XCTAssertTrue(result.output.contains(#"signIn(email: "user@example.com")"#))
    }

    func testContextHelperIsBoundToAMatchingOperationTheCompilerLeftUnbound() throws {
        // The session compiler never sets `helper`. An operation whose arguments match a declared
        // helper's call template, and whose verb the helper name carries, is bound automatically.
        let path = try writePlan(StudioAuthoredTest(
            formatVersion: 1,
            name: "Retry",
            description: "",
            platform: .ios,
            steps: [],
            compiledPlan: .init(compiler: "session-compiler", compilerVersion: "1", toolOperations: [
                .init(id: "op-1", tool: "tap_element", arguments: ["id": "retry-button"])
            ])
        ))
        let contextPath = try writeContext(.init(
            helpers: [.init(name: "tapById", callTemplate: "tapById({{id}})")]
        ))

        let options = try parseGenerateTestOptions(args: ["--plan", path, "--context", contextPath])
        let result = try runGenerateTestCommand(options: options, emitters: emitters)

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains(#"tapById("retry-button")"#))
    }

    func testAmbiguousHelperMatchLeavesTheOperationUnbound() throws {
        let path = try writePlan(StudioAuthoredTest(
            formatVersion: 1,
            name: "Tap",
            description: "",
            platform: .ios,
            steps: [],
            compiledPlan: .init(compiler: "session-compiler", compilerVersion: "1", toolOperations: [
                .init(id: "op-1", tool: "tap_element", arguments: ["id": "submit"])
            ])
        ))
        let contextPath = try writeContext(.init(helpers: [
            .init(name: "tapById", callTemplate: "tapById({{id}})"),
            .init(name: "pressById", callTemplate: "pressById({{id}})")
        ]))

        let options = try parseGenerateTestOptions(args: ["--plan", path, "--context", contextPath])
        let result = try runGenerateTestCommand(options: options, emitters: emitters)

        // Two helpers fit — binding either would be a guess, so the built-in emission stands.
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertFalse(result.output.contains("tapById("))
        XCTAssertFalse(result.output.contains("pressById("))
        XCTAssertTrue(result.output.contains(#"app.descendants(matching: .any)["submit"]"#))
    }

    func testLegacyPlatformSpellingsStillDecode() throws {
        // Plans written by AI or by older versions spell the platform loosely. They must keep
        // working, since the whole point of typing the field was to stop *guessing*, not to
        // invalidate every plan already on disk.
        for spelling in ["iOS", "ios", "Android", "android", "android-emulator"] {
            let json = """
            {"formatVersion":1,"name":"Legacy","description":"","platform":"\(spelling)","steps":[],
             "compiledPlan":{"compiler":"ai","compilerVersion":"1",
             "toolOperations":[{"id":"op-1","tool":"press_back","arguments":{}}]}}
            """
            let scratch = try TemporaryDirectory()
            defer { try? scratch.remove() }
            let url = try scratch.write(Data(json.utf8), named: "legacy.json")

            let result = try runGenerateTestCommand(
                options: GenerateTestOptions(planPath: url.path, outputDirectory: nil),
                emitters: emitters
            )
            XCTAssertEqual(result.exitCode, 0, "'\(spelling)' should still decode")
        }
    }

    func testUnrecognizedPlatformIsRejectedRatherThanGuessed() throws {
        let json = """
        {"formatVersion":1,"name":"Weird","description":"","platform":"web","steps":[],
         "compiledPlan":{"compiler":"ai","compilerVersion":"1",
         "toolOperations":[{"id":"op-1","tool":"press_back","arguments":{}}]}}
        """
        let url = try makeScratchDirectory().url.appendingPathComponent("weird.json")
        try Data(json.utf8).write(to: url)

        // Guessing a platform here would generate a test for the wrong OS.
        XCTAssertThrowsError(try runGenerateTestCommand(
            options: GenerateTestOptions(planPath: url.path, outputDirectory: nil),
            emitters: emitters
        ))
    }

    func testUnregisteredToolkitFailsInsteadOfFallingBackToAnotherEmitter() throws {
        let path = try writePlan(makeTest(warnings: []))

        // Only the view emitters are registered here; asking for compose must not quietly emit
        // View-based code that cannot see a Compose UI — that is the original bug.
        let result = try runGenerateTestCommand(
            options: GenerateTestOptions(planPath: path, outputDirectory: nil, uiToolkit: .compose),
            emitters: StudioCodeEmitters(ios: XCUITestEmitter(), android: EspressoEmitter())
        )

        XCTAssertEqual(result.exitCode, 64)
        XCTAssertTrue(result.output.contains("compose"))
        XCTAssertFalse(result.output.contains("class SignInTest"))
    }

    func testInvalidToolkitValueReportsTheAllowedValues() {
        XCTAssertThrowsError(try parseGenerateTestOptions(args: ["--plan", "p.json", "--ui-toolkit", "swiftui"])) {
            let message = String(describing: $0)
            XCTAssertTrue(message.contains("swiftui"), "should name the bad value")
            XCTAssertTrue(message.contains("compose"), "should list what is allowed")
        }
    }

    func testAllowIncompleteDefaultsToFalse() throws {
        let options = try parseGenerateTestOptions(args: ["--plan", "p.json"])

        XCTAssertFalse(options.allowIncomplete)
    }

    func testUIToolkitOverrideSelectsComposeEmitter() throws {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Compose Flow",
            description: "",
            platform: .android,
            steps: [],
            compiledPlan: .init(
                compiler: "ai",
                compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: "tap_element", arguments: ["id": "submit"])]
            )
        )
        let path = try writePlan(test)
        let options = try parseGenerateTestOptions(args: ["--plan", path, "--ui-toolkit", "compose"])
        let result = try runGenerateTestCommand(options: options, emitters: emitters)

        XCTAssertEqual(options.uiToolkit, .compose)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("createEmptyComposeRule"))
        XCTAssertFalse(result.output.contains("onView("))
    }

    /// Launch environment the context leaves no place for is named, with the context key that places it.
    func testUnplacedLaunchEnvironmentIsNamedWithTheFix() {
        func test(_ platform: Platform, _ context: StudioTestContext) -> StudioAuthoredTest {
            StudioAuthoredTest(
                formatVersion: 1, name: "Launch", description: "", platform: platform, steps: [],
                requirements: StudioTestRequirements(launchEnvironment: ["MOCK": "1"]), testContext: context
            )
        }
        let ios = unplacedLaunchWarning(for: test(.ios, StudioTestContext(harnessLaunchesApp: true)))
        XCTAssertTrue(ios?.contains("(MOCK)") == true && ios?.contains("factoryOverride") == true, ios ?? "")
        let android = unplacedLaunchWarning(for: test(.android, StudioTestContext(launchWrapper: "launchApp")))
        XCTAssertTrue(android?.contains("{{extras}}") == true, android ?? "")
        XCTAssertNil(unplacedLaunchWarning(for: test(.ios, StudioTestContext())))
    }
}

// swiftlint:enable multiline_arguments
