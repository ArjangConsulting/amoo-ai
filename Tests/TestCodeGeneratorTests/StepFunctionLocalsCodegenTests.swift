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
                    + [code(check, id: "step-17")]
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
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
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
            try CompileVerification.verifyKotlinCompiles(source)
        }
    }
}
