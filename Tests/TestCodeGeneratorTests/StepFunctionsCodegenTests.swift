import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `codeStyle.maxBodyLines` moves runs of whole steps out of a long test method into private step
/// functions of the class's extension, called in order.
final class StepFunctionsCodegenTests: XCTestCase {
    private func taps(_ count: Int) -> [StudioToolOperation] {
        (0 ..< count).map { index in
            StudioToolOperation(id: "step-\(index)", tool: "tap_element", arguments: ["id": "row.item\(index)"])
        }
    }

    private func source(
        _ operations: [StudioToolOperation],
        maxBodyLines: Int?,
        groups: [StudioPlanGroup] = []
    ) throws -> String {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Long Flow",
            description: "",
            platform: .ios,
            steps: [],
            testContext: StudioTestContext(codeStyle: .init(maxBodyLines: maxBodyLines)),
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
        ).declaringGroups(groups)
        return try XCUITestEmitter().generate(test).source
    }

    private func body(of function: String, in source: String) throws -> [Substring] {
        let start = try XCTUnwrap(source.range(of: "func \(function)() throws {\n"), source)
        let end = try XCTUnwrap(source.range(of: "\n    }", range: start.upperBound ..< source.endIndex))
        return source[start.upperBound ..< end.lowerBound].split(separator: "\n", omittingEmptySubsequences: false)
    }

    func testALongBodyCallsStepFunctionsInOrderEachWithinTheLimit() throws {
        let code = try source(taps(10), maxBodyLines: 12)
        XCTAssertEqual(
            try body(of: "testLongFlow", in: code),
            ["        try steps1()", "        try steps2()", "        try steps3()"]
        )
        for name in ["steps1", "steps2", "steps3"] {
            let lines = try body(of: name, in: code)
            XCTAssertLessThanOrEqual(lines.count, 12, "\(name)\n\(code)")
            XCTAssertTrue(code.contains("    @MainActor func \(name)() throws {"), code)
        }
        XCTAssertLessThan(
            try XCTUnwrap(code.range(of: "row.item0")).lowerBound,
            try XCTUnwrap(code.range(of: "row.item9")).lowerBound
        )
        XCTAssertTrue(
            code.contains("private extension LongFlowTest {\n    @MainActor func steps1"),
            "step functions lead the extension:\n\(code)"
        )
        try CompileVerification.verifySwiftCompiles(code, swiftVersion: 6)
    }

    func testAnElementUsedInTwoFunctionsIsLookedUpInEach() throws {
        let operations = taps(4) + [StudioToolOperation(
            id: "step-4",
            tool: "tap_element",
            arguments: ["id": "row.item0"]
        )]
        let code = try source(operations, maxBodyLines: 12)
        let declarations = code.components(separatedBy: "let item0Row = ").count - 1
        XCTAssertEqual(declarations, 2, code)
    }

    func testARunInsideOneCalledFlowIsNamedAfterIt() throws {
        let group = StudioPlanGroup(
            id: "group-1",
            name: "sign-in",
            flow: "sign-in.amoo.json",
            arguments: [:],
            firstAction: 0,
            lastAction: 3
        )
        let code = try source(taps(8), maxBodyLines: 12, groups: [group])
        XCTAssertTrue(code.contains("        try signIn()\n        try steps2()"), code)
    }

    /// The limit applies to the body as the file holds it, wrapped to `maxLineLength`.
    func testABodyOverTheLimitOnlyOnceWrappedIsSplit() throws {
        let operations = (0 ..< 5).map { index in
            StudioToolOperation(
                id: "step-\(index)",
                tool: "tap_element",
                arguments: ["id": "settings.notifications.channel.marketing.item\(index)"]
            )
        }
        let test = { (style: StudioTestContext.CodeStyle) in
            StudioAuthoredTest(
                formatVersion: 1,
                name: "Long Flow",
                description: "",
                platform: .ios,
                steps: [],
                testContext: StudioTestContext(codeStyle: style),
                compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
            )
        }
        let unwrapped = try XCUITestEmitter().generate(test(.init(maxBodyLines: 16))).source
        XCTAssertFalse(unwrapped.contains("steps1"), unwrapped)
        let wrapped = try XCUITestEmitter().generate(test(.init(maxLineLength: 60, maxBodyLines: 16))).source
        XCTAssertTrue(wrapped.contains("try steps1()"), wrapped)
    }

    func testABodyWithinTheLimitOrWithoutOneIsUnchanged() throws {
        let plain = try source(taps(3), maxBodyLines: nil)
        XCTAssertEqual(try source(taps(3), maxBodyLines: 40), plain)
        XCTAssertFalse(plain.contains("steps1"), plain)
    }
}
