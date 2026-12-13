// swiftlint:disable multiline_arguments
import AmooCore
import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Under a harness that launches the app, a flow's steps before its first launch go in an override of
/// the context's `preLaunchHook`, which the harness calls right before `app.launch()`. Real-compiles
/// the override against stub base classes.
final class PreLaunchHookCodegenTests: XCTestCase {
    private func code(_ line: String, step: String) -> StudioToolOperation {
        .init(id: "op-\(step)", tool: StudioExtensionCode.operationTool, arguments: [
            StudioExtensionCode.codeArgument: line, StudioExtensionCode.stepArgument: step
        ])
    }

    private func makeTest(
        context: StudioTestContext?,
        preLaunch: Int? = 2,
        extensionCode: StudioExtensionCode = StudioExtensionCode(
            members: ["private var calls: [String] = []"],
            setUp: [#"calls.append("setup")"#]
        ),
        platform: Platform = .ios
    ) -> StudioAuthoredTest {
        var plan = StudioCompiledPlan(compiler: "session-compiler", compilerVersion: "1", toolOperations: [
            code(#"calls.append("prepare")"#, step: "fixture.prepare"),
            code(#"calls.append("seed")"#, step: "fixture.seed"),
            .init(id: "op-tap", tool: "tap_element", arguments: ["id": "refresh"]),
            code(#"calls.append("verify")"#, step: "fixture.verify")
        ])
        plan.preLaunchOperations = preLaunch
        var test = StudioAuthoredTest(
            formatVersion: 1, name: "Prepared Refresh", description: "", platform: platform,
            steps: [.init(id: "step-1", instruction: "Refresh", expected: "Refreshed")],
            testContext: context, compiledPlan: plan
        )
        test.extensionCode = extensionCode
        return test
    }

    private func context(
        hook: String? = "prepareLaunch() throws",
        baseClass: String = "PreparingUITestCase",
        harnessLaunchesApp: Bool = true,
        harnessOwnsApp: Bool = true,
        factoryOverride: String? = nil,
        synchronousLifecycle: Bool = true
    ) -> StudioTestContext {
        StudioTestContext(
            baseClass: baseClass, harnessLaunchesApp: harnessLaunchesApp, harnessOwnsApp: harnessOwnsApp,
            factoryOverride: factoryOverride, preLaunchHook: hook, synchronousLifecycle: synchronousLifecycle
        )
    }

    private func offset(of needle: String, in source: String) throws -> Int {
        let range = try XCTUnwrap(source.range(of: needle), "missing \(needle) in\n\(source)")
        return source.distance(from: source.startIndex, to: range.lowerBound)
    }

    private func assertInOrder(
        _ needles: [String],
        in source: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let found = try needles.map { try offset(of: $0, in: source) }
        XCTAssertEqual(found, found.sorted(), "\(needles) out of order in\n\(source)", file: file, line: line)
    }

    private func assertCompilesWithoutWarnings(
        _ source: String,
        extraArguments: [String] = [],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let result = try CompileVerification.swiftTypecheck(
            source, swiftVersion: 6, extraArguments: ["-warnings-as-errors"] + extraArguments
        )
        XCTAssertEqual(result.exitCode, 0, "\(result.output)\n\(source)", file: file, line: line)
    }

    func testTheHookRunsTheExtensionsSetupThenThePreLaunchStepsAndSetUpHoldsNeither() throws {
        let source = try XCUITestEmitter().generate(makeTest(context: context())).source

        XCTAssertTrue(
            source
                .contains("    @MainActor override func prepareLaunch() throws {\n        try super.prepareLaunch()\n"),
            source
        )
        try assertInOrder([
            "override func prepareLaunch() throws",
            #"calls.append("setup")"#, #"calls.append("prepare")"#, #"calls.append("seed")"#,
            "override func setUpWithError() throws"
        ], in: source)
        XCTAssertFalse(source.contains("app.launch()"), source)
        for line in ["setup", "prepare", "seed"] {
            XCTAssertEqual(source.components(separatedBy: #"calls.append("\#(line)")"#).count, 2, "once: \(line)")
        }
        try assertCompilesWithoutWarnings(source + Self.synchronousBase)
    }

    func testAnAsyncHookAwaitsSuperAndCompilesAgainstAnAsyncBase() throws {
        let code = StudioExtensionCode(
            members: ["private func settle() async throws {}"],
            setUp: ["try await settle()"],
            requiresAsync: true
        )
        var test = makeTest(
            context: context(
                hook: "prepareLaunch() async throws",
                baseClass: "AsyncPreparingUITestCase",
                synchronousLifecycle: false
            ),
            preLaunch: 1,
            extensionCode: code
        )
        test = test.replacingToolOperations([
            self.code("try await settle()", step: "fixture.prepare"),
            .init(id: "op-tap", tool: "tap_element", arguments: ["id": "refresh"])
        ])
        let source = try XCUITestEmitter().generate(test).source

        XCTAssertTrue(
            source.contains("override func prepareLaunch() async throws {\n        try await super.prepareLaunch()"),
            source
        )
        try assertCompilesWithoutWarnings(source + Self.asyncBase)

        let synchronousLines = try XCUITestEmitter().generate(makeTest(
            context: context(
                hook: "prepareLaunch() async throws",
                baseClass: "AsyncPreparingUITestCase",
                synchronousLifecycle: false
            )
        )).source
        try assertCompilesWithoutWarnings(synchronousLines + Self.asyncBase)
    }

    func testASynchronousLifecycleWithoutAnOwningHarnessKeepsTheClassMainActor() throws {
        let source = try XCUITestEmitter().generate(makeTest(context: context(harnessOwnsApp: false))).source

        XCTAssertTrue(source.contains("@MainActor\nfinal class"), source)
        XCTAssertTrue(source.contains("\n    override func prepareLaunch() throws {"), source)
        try assertCompilesWithoutWarnings(source + Self.nonOwningBase)
    }

    func testAMainActorDefaultTargetCompiles() throws {
        let source = try XCUITestEmitter().generate(makeTest(context: context())).source
        let base = Self.synchronousBase.replacingOccurrences(
            of: "class PreparingUITestCase", with: "nonisolated class PreparingUITestCase"
        )
        try assertCompilesWithoutWarnings(source + base, extraArguments: ["-default-isolation", "MainActor"])
    }

    func testABaseWithANonisolatedHookFailsWithAnIsolationMismatch() throws {
        let source = try XCUITestEmitter().generate(makeTest(context: context())).source
        let base = Self.synchronousBase.replacingOccurrences(
            of: "    @MainActor func prepareLaunch() throws {}", with: "    func prepareLaunch() throws {}"
        )
        let result = try CompileVerification.swiftTypecheck(source + base, swiftVersion: 6)
        XCTAssertNotEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(
            result.output.contains("different actor isolation from nonisolated overridden declaration"),
            result.output
        )
    }

    func testAsyncCodeInASynchronousHookIsRefusedNamingTheStep() {
        let code = StudioExtensionCode(setUp: ["try await open()"], requiresAsync: true)
        XCTAssertThrowsError(try XCUITestEmitter().generate(makeTest(
            context: context(),
            extensionCode: code
        ))) { error in
            guard case let .unsupportedOnTarget(tool, target, reason) = error as? TestCodeGeneratorError else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(tool, "fixture.prepare")
            XCTAssertTrue(target.contains("prepareLaunch() throws"), target)
            XCTAssertTrue(reason.contains("prepareLaunch() async throws"), reason)
        }
    }

    func testAnAsyncHookUnderASynchronousLifecycleGeneratesUntilTeardownNeedsAsync() throws {
        let noTeardown = StudioExtensionCode(setUp: ["try await open()"], requiresAsync: true)
        let hook = context(hook: "prepareLaunch() async throws")
        XCTAssertNoThrow(try XCUITestEmitter().generate(makeTest(context: hook, extensionCode: noTeardown)))

        var withTeardown = noTeardown
        withTeardown.tearDown = ["try await close()"]
        XCTAssertThrowsError(try XCUITestEmitter().generate(makeTest(
            context: context(hook: "prepareLaunch() async throws", harnessOwnsApp: false), extensionCode: withTeardown
        )))
    }

    func testAnUnusedKeyChangesNothing() throws {
        let noSteps = try XCUITestEmitter().generate(makeTest(context: context(), preLaunch: nil)).source
        XCTAssertEqual(
            noSteps,
            try XCUITestEmitter().generate(makeTest(context: context(hook: nil), preLaunch: nil)).source
        )
        XCTAssertFalse(noSteps.contains("prepareLaunch"), noSteps)

        let notLaunching = context(baseClass: "XCTestCase", harnessLaunchesApp: false, harnessOwnsApp: false)
        let inline = try XCUITestEmitter().generate(makeTest(context: notLaunching)).source
        let withoutKey = context(hook: nil, baseClass: "XCTestCase", harnessLaunchesApp: false, harnessOwnsApp: false)
        XCTAssertEqual(inline, try XCUITestEmitter().generate(makeTest(context: withoutKey)).source)
        try assertInOrder([#"calls.append("seed")"#, "app.launch()"], in: inline)
    }

    func testWithoutTheKeyALaunchingHarnessIsStillRefusedAndAndroidIgnoresIt() {
        XCTAssertThrowsError(try XCUITestEmitter().generate(makeTest(context: context(hook: nil)))) { error in
            XCTAssertTrue("\(error)".contains("preLaunchHook"), "\(error)")
        }
        let android = makeTest(context: context(), extensionCode: StudioExtensionCode(), platform: .android)
        XCTAssertThrowsError(try EspressoEmitter().generate(android))
        XCTAssertThrowsError(try ComposeEspressoEmitter().generate(android))
    }

    func testAnInvalidHookIsRefusedEvenWithoutStepsBeforeTheLaunch() {
        for value in [
            "override func prepareLaunch() throws", "prepareLaunch()", "prepareLaunch() async",
            "prepareLaunch(_ app: XCUIApplication) throws", "prepareLaunch() throws async",
            "setUp() async throws", "testPrepare() throws", "", "prepare launch() throws"
        ] {
            XCTAssertThrowsError(
                try XCUITestEmitter().generate(makeTest(context: context(hook: value), preLaunch: nil)), value
            ) { error in
                guard case let .invalidContextValue(key, _) = error as? TestCodeGeneratorError else {
                    return XCTFail("\(value): \(error)")
                }
                XCTAssertEqual(key, "preLaunchHook")
            }
        }
        let spaced = StudioTestContext.PreLaunchHook.parse("  prepareLaunch( )   async   throws ")
        XCTAssertEqual(try spaced.get().signature, "prepareLaunch() async throws")
    }

    func testAFactoryOverrideComesBeforeTheHook() throws {
        let source = try XCUITestEmitter()
            .generate(makeTest(context: context(factoryOverride: "super.makeApplication()"))).source

        try assertInOrder([
            "override func makeApplication() -> XCUIApplication",
            "override func prepareLaunch() throws",
            "override func setUpWithError() throws"
        ], in: source)
        try assertCompilesWithoutWarnings(source + Self.synchronousBase)
    }

    func testTheMacTargetEmitsTheSameOverride() throws {
        let test = makeTest(context: context())
        let mac = try XCUITestEmitter(target: .macos)
            .generate(StudioAuthoredTest(
                formatVersion: 1, name: test.name, description: "", platform: .macos, steps: test.steps,
                testContext: test.testContext, compiledPlan: test.compiledPlan
            ).attachingExtensionCode(
                test.extensionCode ?? StudioExtensionCode(),
                operations: test.compiledPlan?.toolOperations ?? []
            ))
            .source
        XCTAssertTrue(mac.contains("@MainActor override func prepareLaunch() throws {"), mac)
    }

    func testTheKeyRoundTripsAndIsLeftOutWhenUnset() throws {
        let set = context()
        let decoded = try JSONDecoder().decode(StudioTestContext.self, from: JSONEncoder().encode(set))
        XCTAssertEqual(decoded.preLaunchHook, "prepareLaunch() throws")
        let unset = try XCTUnwrap(String(bytes: JSONEncoder().encode(StudioTestContext()), encoding: .utf8))
        XCTAssertFalse(unset.contains("preLaunchHook"), unset)
    }

    /// Owns `app`, launches it from a synchronous `setUpWithError`, and calls the hook right before.
    private static let synchronousBase = """

    class PreparingUITestCase: XCTestCase {
        @MainActor var app: XCUIApplication!

        @MainActor func makeApplication() -> XCUIApplication {
            XCUIApplication()
        }

        @MainActor func prepareLaunch() throws {}

        override func setUpWithError() throws {
            try super.setUpWithError()
            nonisolated(unsafe) let testCase = self
            try MainActor.assumeIsolated {
                testCase.app = testCase.makeApplication()
                try testCase.prepareLaunch()
                testCase.app.launch()
            }
        }
    }
    """

    /// Calls the hook from a synchronous `setUpWithError` and leaves the app to the generated class.
    private static let nonOwningBase = """

    @MainActor
    class PreparingUITestCase: XCTestCase {
        func prepareLaunch() throws {}

        override func setUpWithError() throws {
            try super.setUpWithError()
            nonisolated(unsafe) let testCase = self
            try MainActor.assumeIsolated {
                try testCase.prepareLaunch()
            }
        }
    }
    """

    /// Owns `app` and launches it from the async `setUp()`, calling the async hook right before.
    private static let asyncBase = """

    class AsyncPreparingUITestCase: XCTestCase {
        @MainActor var app: XCUIApplication!

        @MainActor func prepareLaunch() async throws {}

        @MainActor override func setUp() async throws {
            try await super.setUp()
            app = XCUIApplication()
            try await prepareLaunch()
            app.launch()
        }
    }
    """
}

// swiftlint:enable multiline_arguments
