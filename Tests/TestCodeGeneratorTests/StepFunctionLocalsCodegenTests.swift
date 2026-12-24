import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A name an extension step declares as a local (`let mark = …`, `val mark = …`) stays in the step
/// function of every later step that uses it, however far on, when `maxBodyLines` splits the test.
final class StepFunctionLocalsCodegenTests: XCTestCase {
    private func code(_ line: String, id: String) -> StudioToolOperation {
        .init(id: id, tool: StudioExtensionCode.operationTool, arguments: [StudioExtensionCode.codeArgument: line])
    }

    /// Taps enough to fill a function, a mark, more taps than one function holds, then a check against
    /// the mark: every run boundary after the mark would leave the check without it.
    private func makeTest(platform: Platform, mark: String, check: String, members: [String]) -> StudioAuthoredTest {
        func taps(_ range: Range<Int>) -> [StudioToolOperation] {
            range.map { index in
                StudioToolOperation(id: "step-\(index)", tool: "tap_element", arguments: ["id": "row.item\(index)"])
            }
        }
        var test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Marked Flow",
            description: "",
            platform: platform,
            steps: [],
            testContext: StudioTestContext(codeStyle: .init(maxBodyLines: 8)),
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: taps(0 ..< 8) + [code(mark, id: "step-8")] + taps(9 ..< 17)
                    + [code(check, id: "step-17")] + taps(18 ..< 22)
            )
        )
        test.extensionCode = StudioExtensionCode(members: members)
        return test
    }

    /// The step function whose body holds `needle`.
    private func function(holding needle: String, in source: String, keyword: String) throws -> Substring {
        let at = try XCTUnwrap(source.range(of: needle), "missing \(needle) in\n\(source)")
        let start = try XCTUnwrap(source.range(
            of: keyword,
            options: .backwards,
            range: source.startIndex ..< at.lowerBound
        ))
        let end = try XCTUnwrap(source.range(of: "\n    }", range: at.upperBound ..< source.endIndex))
        return source[start.lowerBound ..< end.upperBound]
    }

    func testXCUITestKeepsAMarkWithItsLaterUse() throws {
        let source = try XCUITestEmitter().generate(makeTest(
            platform: .ios,
            mark: "let markRelaunch = mark()",
            check: "assertRequest(since: markRelaunch)",
            members: ["private func mark() -> Int { 0 }", "private func assertRequest(since _: Int) {}"]
        )).source

        XCTAssertTrue(source.contains("try steps1()"), "the body is split:\n\(source)")
        let holder = try function(holding: "assertRequest(since: markRelaunch)", in: source, keyword: "func ")
        XCTAssertTrue(holder.contains("let markRelaunch = mark()"), "declared where it is used:\n\(source)")
        XCTAssertFalse(holder.contains("row.item7"), "the function starts at the mark:\n\(source)")
        XCTAssertFalse(holder.contains("row.item18"), "and ends after its last use:\n\(source)")
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    /// An optional step looks its element up inside its block, so a required step's local of the same name
    /// in an earlier function is no reason to keep the two together.
    func testAnOptionalStepsOwnLocalsDoNotStopTheSplit() throws {
        let operations = (0 ..< 10).map { index in
            StudioToolOperation(
                id: "step-\(index)",
                tool: "tap_element",
                arguments: ["id": (index / 2).isMultiple(of: 2) ? "next" : "skip"],
                optional: index.isMultiple(of: 2) ? nil : true
            )
        }
        let source = try XCUITestEmitter().generate(OptionalStepCodegenTests.test(
            .ios,
            operations,
            context: StudioTestContext(codeStyle: .init(maxBodyLines: 10))
        )).source

        let functions = source.components(separatedBy: "func steps").dropFirst()
        XCTAssertGreaterThan(functions.count, 1, source)
        for function in functions {
            let body = try XCTUnwrap(function.components(separatedBy: "\n    }").first)
            XCTAssertLessThanOrEqual(body.components(separatedBy: "\n").count - 1, 10, source)
        }
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    /// A block that declares the name only after using the earlier step's local still needs that local.
    func testABlockUsingAMarkBeforeHidingItKeepsTheMark() throws {
        let source = try XCUITestEmitter().generate(makeTest(
            platform: .ios,
            mark: "let markRelaunch = mark()",
            check: "run {\n    assertRequest(since: markRelaunch)\n}\n"
                + "run {\n    let markRelaunch = 1\n    assertRequest(since: markRelaunch)\n}",
            members: [
                "private func mark() -> Int { 0 }",
                "private func assertRequest(since _: Int) {}",
                "private func run(_ body: () -> Void) { body() }"
            ]
        )).source

        let holder = try function(holding: "assertRequest(since: markRelaunch)", in: source, keyword: "func ")
        XCTAssertTrue(holder.contains("let markRelaunch = mark()"), source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    /// A mark kept in a member leaves no local to keep, so the test splits at the limit as any other.
    func testAMarkInAMemberSplitsAtTheLimit() throws {
        let ios = try XCUITestEmitter().generate(makeTest(
            platform: .ios,
            mark: "markRelaunch = mark()",
            check: "assertRequest(since: markRelaunch)",
            members: [
                "private var markRelaunch = 0",
                "private func mark() -> Int { 0 }",
                "private func assertRequest(since _: Int) {}"
            ]
        )).source
        let holder = try function(holding: "assertRequest(since: markRelaunch)", in: ios, keyword: "func ")
        XCTAssertFalse(holder.contains("markRelaunch = mark()"), ios)
        try CompileVerification.verifySwiftCompiles(ios, swiftVersion: 6)

        let android = makeTest(
            platform: .android,
            mark: "markRelaunch = mark()",
            check: "assertRequest(since = markRelaunch)",
            members: [
                "private var markRelaunch = 0",
                "private fun mark(): Int = 0",
                "private fun assertRequest(since: Int) = since"
            ]
        )
        for emitter in [EspressoEmitter() as any StudioCodeEmitting, ComposeEspressoEmitter()] {
            let source = try emitter.generate(android).source
            let holder = try function(holding: "assertRequest(since = markRelaunch)", in: source, keyword: "fun ")
            XCTAssertFalse(holder.contains("markRelaunch = mark()"), source)
            try CompileVerification.verifyKotlinCompiles(source)
        }
    }

    func testEspressoAndComposeKeepAMarkWithItsLaterUse() throws {
        let test = makeTest(
            platform: .android,
            mark: "val markRelaunch = mark()",
            check: "assertRequest(since = markRelaunch)",
            members: ["private fun mark(): Int = 0", "private fun assertRequest(since: Int) = since"]
        )
        for emitter in [EspressoEmitter() as any StudioCodeEmitting, ComposeEspressoEmitter()] {
            let source = try emitter.generate(test).source

            XCTAssertTrue(source.contains("steps1()"), "the body is split:\n\(source)")
            let holder = try function(holding: "assertRequest(since = markRelaunch)", in: source, keyword: "fun ")
            XCTAssertTrue(holder.contains("val markRelaunch = mark()"), "declared where it is used:\n\(source)")
            XCTAssertFalse(holder.contains("row.item7"), "the function starts at the mark:\n\(source)")
            XCTAssertFalse(holder.contains("row.item18"), "and ends after its last use:\n\(source)")
            try CompileVerification.verifyKotlinCompiles(source)
        }
    }
}
