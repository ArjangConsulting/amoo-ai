import AmooCore
import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

// swiftlint:disable multiline_arguments

/// Where each emitter puts the steps a flow ran before the app's first launch
/// (`StudioCompiledPlan.preLaunchOperations`), what it refuses, and that the result compiles.
final class PreLaunchStepsCodegenTests: XCTestCase {
    private func code(_ line: String, step: String) -> StudioToolOperation {
        .init(id: "op-\(step)", tool: StudioExtensionCode.operationTool, arguments: [
            StudioExtensionCode.codeArgument: line, StudioExtensionCode.stepArgument: step
        ])
    }

    private func makeTest(
        platform: Platform,
        operations: [StudioToolOperation]? = nil,
        preLaunch: Int? = 2,
        context: StudioTestContext? = nil,
        extensionCode: StudioExtensionCode = StudioExtensionCode(
            members: ["private var calls: [String] = []"],
            setUp: [#"calls.append("setup")"#],
            tearDown: [#"calls.append("teardown")"#],
            requiresThrows: true
        )
    ) -> StudioAuthoredTest {
        var plan = StudioCompiledPlan(
            compiler: "session-compiler",
            compilerVersion: "1",
            toolOperations: operations ?? [
                code(#"calls.append("prepare")"#, step: "fixture.prepare"),
                code(#"calls.append("seed")"#, step: "fixture.seed"),
                .init(id: "op-tap", tool: "tap_element", arguments: ["id": "refresh"]),
                code(#"calls.append("verify")"#, step: "fixture.verify")
            ]
        )
        plan.preLaunchOperations = preLaunch
        var test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Prepared Refresh",
            description: "",
            platform: platform,
            steps: [.init(id: "step-1", instruction: "Refresh", expected: "Refreshed")],
            testContext: context,
            compiledPlan: plan
        )
        test.extensionCode = extensionCode
        return test
    }

    private let kotlinCode = StudioExtensionCode(
        imports: ["java.util.concurrent.CopyOnWriteArrayList"],
        members: ["private val calls = CopyOnWriteArrayList<String>()"],
        setUp: [#"calls.add("setup")"#],
        tearDown: [#"calls.add("teardown")"#]
    )

    private func kotlinTest(
        context: StudioTestContext? = nil,
        postLaunch: Bool = true,
        members: [String] = []
    ) -> StudioAuthoredTest {
        var operations = [
            code(#"calls.add("prepare")"#, step: "fixture.prepare"),
            code(#"calls.add("seed")"#, step: "fixture.seed")
        ]
        if postLaunch {
            operations += [
                .init(id: "op-tap", tool: "tap_element", arguments: ["id": "refresh"]),
                code(#"calls.add("verify")"#, step: "fixture.verify")
            ]
        }
        var extensionCode = kotlinCode
        extensionCode.members += members
        return makeTest(platform: .android, operations: operations, context: context, extensionCode: extensionCode)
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

    private func assertRefused(
        _ body: @autoclosure () throws -> StudioTestExportResult,
        naming step: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            guard case let .unsupportedOnTarget(tool, _, reason) = error as? TestCodeGeneratorError else {
                return XCTFail("\(error)", file: file, line: line)
            }
            XCTAssertEqual(tool, step, file: file, line: line)
            XCTAssertTrue(reason.contains("before the app's first launch"), reason, file: file, line: line)
        }
    }

    func testXCUITestRunsThemInSetUpAfterTheExtensionsSetupAndRightBeforeTheLaunch() throws {
        let source = try XCUITestEmitter().generate(makeTest(platform: .ios)).source

        try assertInOrder([
            #"        calls.append("setup")"#,
            #"        calls.append("prepare")"#,
            #"        calls.append("seed")"#,
            "        app.launch()",
            "\"refresh\"",
            #"        calls.append("verify")"#
        ], in: source)
        let setUp = try offset(of: "override func setUp() async throws", in: source)
        let tearDown = try offset(of: "override func tearDown() async throws", in: source)
        XCTAssertTrue(try (setUp ..< tearDown).contains(offset(of: #"calls.append("seed")"#, in: source)), source)
        XCTAssertTrue(source.contains(#"        calls.append("teardown")"#), source)
        XCTAssertEqual(source.components(separatedBy: #"calls.append("prepare")"#).count, 2, "once, not duplicated")
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    func testXCUITestPutsThemInSetUpWithErrorUnderASynchronousLifecycle() throws {
        let source = try XCUITestEmitter().generate(
            makeTest(platform: .ios, context: StudioTestContext(synchronousLifecycle: true))
        ).source

        try assertInOrder(
            ["override func setUpWithError() throws", #"calls.append("prepare")"#, "app.launch()"],
            in: source
        )
        try CompileVerification.verifySwiftCompiles(source)
    }

    func testXCUITestRefusesAsyncPreLaunchCodeUnderASynchronousLifecycle() {
        var code = StudioExtensionCode()
        code.requiresAsync = true
        assertRefused(
            try XCUITestEmitter().generate(makeTest(
                platform: .ios, context: StudioTestContext(synchronousLifecycle: true), extensionCode: code
            )),
            naming: "fixture.prepare"
        )
    }

    func testAHarnessThatLaunchesTheAppIsRefusedOnEveryFramework() {
        let context = StudioTestContext(harnessLaunchesApp: true)
        assertRefused(
            try XCUITestEmitter().generate(makeTest(platform: .ios, context: context)),
            naming: "fixture.prepare"
        )
        assertRefused(try EspressoEmitter().generate(kotlinTest(context: context)), naming: "fixture.prepare")
        assertRefused(try ComposeEspressoEmitter().generate(kotlinTest(context: context)), naming: "fixture.prepare")
    }

    func testABuiltInOrUnemittedStepBeforeTheLaunchIsRefused() {
        let builtIn = makeTest(platform: .ios, operations: [
            .init(id: "op-tap", tool: "tap_element", arguments: ["id": "refresh"]),
            code("x()", step: "fixture.verify")
        ], preLaunch: 1)
        assertRefused(try XCUITestEmitter().generate(builtIn), naming: "tap_element")

        let unemitted = makeTest(platform: .android, operations: [
            .init(id: "op-prepare", tool: "fixture.prepare", arguments: [:]),
            .init(id: "op-tap", tool: "tap_element", arguments: ["id": "refresh"])
        ], preLaunch: 1)
        assertRefused(try EspressoEmitter().generate(unemitted), naming: "fixture.prepare")
    }

    func testAPlanWithoutTheCountIsUnchanged() throws {
        let launchedFirst = makeTest(platform: .ios, preLaunch: nil)
        let zero = makeTest(platform: .ios, preLaunch: 0)
        let source = try XCUITestEmitter().generate(launchedFirst).source

        XCTAssertEqual(source, try XCUITestEmitter().generate(zero).source)
        try assertInOrder(["app.launch()", #"calls.append("prepare")"#], in: source)
        let older = #"{"compiler":"session-compiler","compilerVersion":"1","toolOperations":[]}"#
        XCTAssertNil(try JSONDecoder().decode(StudioCompiledPlan.self, from: Data(older.utf8)).preLaunchOperations)
    }

    func testEspressoAndComposeRunThemBeforeTheLaunchAfterTheBeforeMethod() throws {
        for (emitter, test) in [
            (EspressoEmitter() as any StudioCodeEmitting, kotlinTest()),
            (ComposeEspressoEmitter() as any StudioCodeEmitting, kotlinTest())
        ] {
            let source = try emitter.generate(test).source
            try assertInOrder([
                #"calls.add("setup")"#,
                "fun preparedRefresh()",
                #"        calls.add("prepare")"#,
                #"        calls.add("seed")"#,
                "ActivityScenario.launch",
                "\"refresh\"",
                #"calls.add("verify")"#
            ], in: source.replacingOccurrences(of: "fun testPreparedRefresh()", with: "fun preparedRefresh()"))
            try CompileVerification.verifyKotlinCompiles(source)
        }
    }

    func testKotlinRunsThemBeforeALaunchWrapper() throws {
        let wrapper = ["private fun launchApp(block: () -> Unit) = block()"]
        for (emitter, test) in [
            (
                EspressoEmitter() as any StudioCodeEmitting,
                kotlinTest(context: .init(launchWrapper: "launchApp"), members: wrapper)
            ),
            (ComposeEspressoEmitter() as any StudioCodeEmitting, kotlinTest(
                context: .init(launchWrapper: "launchApp"), members: wrapper
            ))
        ] {
            let source = try emitter.generate(test).source
            try assertInOrder(
                [#"        calls.add("seed")"#, "        launchApp {", #"calls.add("verify")"#],
                in: source
            )
            try CompileVerification.verifyKotlinCompiles(source)
        }
    }

    func testAFlowWhoseStepsAllRunBeforeTheLaunchStillLaunchesAndCompiles() throws {
        let ios = try XCUITestEmitter().generate(makeTest(platform: .ios, operations: [
            code(#"calls.append("prepare")"#, step: "fixture.prepare")
        ], preLaunch: 1)).source
        try assertInOrder([#"calls.append("prepare")"#, "app.launch()"], in: ios)
        try CompileVerification.verifySwiftCompiles(ios, swiftVersion: 6)

        for emitter in [EspressoEmitter() as any StudioCodeEmitting, ComposeEspressoEmitter()] {
            let source = try emitter.generate(kotlinTest(postLaunch: false)).source
            XCTAssertTrue(source.contains("ActivityScenario.launch<Activity>(launchIntent).use {\n        }"), source)
            XCTAssertFalse(source.contains(" \n"), "no trailing whitespace:\n\(source)")
            try CompileVerification.verifyKotlinCompiles(source)
        }
    }

    /// A mark before the launch, taps, then a check against the mark after the launch.
    private func markedTest(
        platform: Platform,
        mark: String,
        check: String,
        taps: Int,
        maxBodyLines: Int?
    ) -> StudioAuthoredTest {
        let tapOperations = (0 ..< taps).map { index in
            StudioToolOperation(id: "op-tap\(index)", tool: "tap_element", arguments: ["id": "row.item\(index)"])
        }
        let members = platform == .ios
            ? ["private func mark() -> Int { 0 }", "private func check(since _: Int) {}"]
            : ["private fun mark(): Int = 0", "private fun check(since: Int) = since"]
        return makeTest(
            platform: platform,
            operations: [code(mark, step: "fixture.mark")] + tapOperations + [code(check, step: "fixture.check")],
            preLaunch: 1,
            context: maxBodyLines.map { StudioTestContext(codeStyle: .init(maxBodyLines: $0)) },
            extensionCode: StudioExtensionCode(members: members)
        )
    }

    func testXCUITestRefusesAPreLaunchLocalUsedAfterTheLaunch() {
        let test = markedTest(
            platform: .ios, mark: "let markStart = mark()", check: "check(since: markStart)", taps: 1, maxBodyLines: nil
        )
        XCTAssertThrowsError(try XCUITestEmitter().generate(test)) { error in
            guard case let .unsupportedOnTarget(tool, _, reason) = error as? TestCodeGeneratorError else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(tool, "fixture.mark")
            XCTAssertTrue(reason.contains("`markStart`") && reason.contains("'fixture.check'"), reason)
        }
    }

    func testAPreLaunchLocalNoLaterStepUsesIsKept() throws {
        let test = markedTest(
            platform: .ios, mark: "let markStart = mark()", check: "check(since: 0)", taps: 1, maxBodyLines: nil
        )
        let source = try XCUITestEmitter().generate(test).source
        try assertInOrder(["let markStart = mark()", "app.launch()", "check(since: 0)"], in: source)
    }

    func testKotlinKeepsAPreLaunchLocalInTheWholeTestMethodAndRefusesASplitThatLosesIt() throws {
        let whole = markedTest(
            platform: .android, mark: "val markStart = mark()", check: "check(since = markStart)", taps: 1,
            maxBodyLines: nil
        )
        let split = markedTest(
            platform: .android, mark: "val markStart = mark()", check: "check(since = markStart)", taps: 12,
            maxBodyLines: 12
        )
        for emitter in [EspressoEmitter() as any StudioCodeEmitting, ComposeEspressoEmitter()] {
            let source = try emitter.generate(whole).source
            try assertInOrder(
                ["val markStart = mark()", "ActivityScenario.launch", "check(since = markStart)"],
                in: source
            )
            try CompileVerification.verifyKotlinCompiles(source)

            XCTAssertThrowsError(try emitter.generate(split)) { error in
                guard case let .unsupportedOnTarget(tool, _, reason) = error as? TestCodeGeneratorError else {
                    return XCTFail("\(error)")
                }
                XCTAssertEqual(tool, "fixture.mark")
                XCTAssertTrue(reason.contains("`markStart`"), reason)
            }
        }
    }
}

// swiftlint:enable multiline_arguments
