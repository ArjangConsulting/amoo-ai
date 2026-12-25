import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import TestCommons
import XCTest

/// A split XCUITest keeps only its test, state and lifecycle in the class, and
/// `codeStyle.maxFileLines` refuses a generated file longer than the target's lint allows.
final class GeneratedFileLengthTests: XCTestCase {
    private func test(
        platform: Platform = .ios,
        taps count: Int = 10,
        context: StudioTestContext,
        groups: [StudioPlanGroup] = []
    ) -> StudioAuthoredTest {
        let taps = (0 ..< count).map { index in
            StudioToolOperation(id: "step-\(index)", tool: "tap_element", arguments: ["id": "row.item\(index)"])
        }
        return StudioAuthoredTest(
            formatVersion: 1,
            name: "Long Flow",
            description: "",
            platform: platform,
            steps: [],
            testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: taps)
        ).declaringGroups(groups)
    }

    /// The class's own lines and its private extension's.
    private func parts(of source: String) throws -> (type: Substring, helpers: Substring) {
        let split = try XCTUnwrap(source.range(of: "\n}\n\nprivate extension LongFlowTest {\n"), source)
        XCTAssertEqual(source.components(separatedBy: "private extension ").count, 2, source)
        return (source[..<split.lowerBound], source[split.upperBound...])
    }

    func testStepFunctionsLeadTheExtensionAndTheTestStaysInTheClass() throws {
        let source = try XCUITestEmitter().generate(test(context: .init(codeStyle: .init(maxBodyLines: 12)))).source
        let (type, helpers) = try parts(of: source)
        XCTAssertTrue(helpers.hasPrefix("    @MainActor func steps1() throws {\n"), source)
        let order = ["func steps1(", "func steps2(", "func steps3(", "func waitForHittability("]
        let found = try order.map { try XCTUnwrap(helpers.range(of: $0), "\($0)\n\(source)").lowerBound }
        XCTAssertEqual(found, found.sorted(), source)
        for kept in ["func testLongFlow(", "lazy var app = ", "let defaultTimeout", "func setUp()", "func tearDown()"] {
            XCTAssertTrue(type.contains(kept), "\(kept)\n\(source)")
        }
        XCTAssertFalse(type.contains("func steps"), source)
    }

    /// A called flow named `test-…` names a step function no differently from any other.
    func testAStepFunctionNamedLikeATestMovesToo() throws {
        let group = StudioPlanGroup(
            id: "group-1",
            name: "test-login",
            flow: "test-login.amoo.json",
            arguments: [:],
            firstAction: 0,
            lastAction: 3
        )
        let source = try XCUITestEmitter()
            .generate(test(context: .init(codeStyle: .init(maxBodyLines: 12)), groups: [group])).source
        let (type, helpers) = try parts(of: source)
        XCTAssertTrue(helpers.contains("    @MainActor func testLogin() throws {"), source)
        XCTAssertTrue(type.contains("        try testLogin()\n"), source)
    }

    /// Per-member isolation, and the class annotation `synchronousLifecycle` keeps, which reaches the
    /// extension; each in an ordinary target and in one whose default isolation is `MainActor`.
    func testStepFunctionsInTheExtensionCompileUnderBothIsolations() throws {
        for synchronous in [false, true] {
            let context = StudioTestContext(synchronousLifecycle: synchronous, codeStyle: .init(maxBodyLines: 12))
            let source = try XCUITestEmitter().generate(test(context: context)).source
            let (type, helpers) = try parts(of: source)
            XCTAssertEqual(type.contains("@MainActor\nfinal class"), synchronous, source)
            XCTAssertEqual(helpers.contains("@MainActor"), !synchronous, source)
            try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
            // The class-level annotation is refused there whatever the helpers do.
            if !synchronous {
                try CompileVerification.verifySwiftCompiles(
                    source, swiftVersion: 6, extraArguments: ["-default-isolation", "MainActor"]
                )
            }
        }
    }

    func testALongSplitTestPassesTheTypeBodyLengthRule() throws {
        guard let swiftlint = CompileVerification.commandPath("swiftlint") else {
            throw XCTSkip("swiftlint not installed — skipping the type body length check.")
        }
        let style = StudioTestContext.CodeStyle(maxLineLength: 100, explicitTypes: true, maxBodyLines: 40)
        let source = try XCUITestEmitter().generate(test(taps: 120, context: .init(codeStyle: style))).source
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let file = scratch.url.appending(path: "LongFlowTest.swift")
        let configuration = scratch.url.appending(path: "strict.yml")
        try source.write(to: file, atomically: true, encoding: .utf8)
        let rules = "only_rules:\n  - type_body_length\n  - function_body_length\n"
        try (rules + "type_body_length: 100\nfunction_body_length: 40\n")
            .write(to: configuration, atomically: true, encoding: .utf8)
        let result = CompileVerification.run(
            swiftlint, ["lint", "--strict", "--quiet", "--no-cache", "--config", configuration.path, file.path]
        )
        XCTAssertEqual(result.exitCode, 0, "\(result.output)\n\(source)")
    }

    /// Every line of the finished, wrapped file counts, as `file_length` counts them.
    func testAFileOneLineOverTheLimitIsRefusedOnEveryEmitter() throws {
        let emitters: [(any StudioCodeEmitting, Platform)] = [
            (XCUITestEmitter(), .ios), (EspressoEmitter(), .android), (ComposeEspressoEmitter(), .android)
        ]
        for (emitter, platform) in emitters {
            func style(_ limit: Int?) -> StudioTestContext {
                StudioTestContext(codeStyle: .init(maxLineLength: 80, maxFileLines: limit))
            }
            let plain = try emitter.generate(test(platform: platform, context: style(nil)))
            let lines = plain.source.split(separator: "\n", omittingEmptySubsequences: false).count - 1
            XCTAssertEqual(
                try emitter.generate(test(platform: platform, context: style(lines))).source, plain.source
            )
            XCTAssertThrowsError(try emitter.generate(test(platform: platform, context: style(lines - 1)))) { error in
                guard case let .fileTooLong(name, count, limit, breakdown) = error as? TestCodeGeneratorError else {
                    return XCTFail("\(error)")
                }
                XCTAssertEqual([name, "\(count)", "\(limit)"], [plain.fileName, "\(lines)", "\(lines - 1)"])
                XCTAssertTrue(breakdown.contains("outside functions "), breakdown)
                let numbers = breakdown.matches(of: #/ (\d+)[,.]/#).compactMap { Int($0.output.1) }
                XCTAssertEqual(numbers.reduce(0, +), lines, breakdown)
                XCTAssertTrue("\(error)".contains("Split the flow"), "\(error)")
                XCTAssertTrue("\(error)".contains("useTestCommons"), "\(error)")
            }
        }
    }

    func testARefusalCountsTheWaitsAddedToAnswerPrompts() throws {
        func refusal(binding: String) throws -> String {
            let context = StudioTestContext(
                waitBindings: ["waitForHittability": binding], codeStyle: .init(maxFileLines: 1)
            )
            let refused = test(taps: 3, context: context).answeringSystemDialogs(true)
            var message = ""
            XCTAssertThrowsError(try XCUITestEmitter().generate(refused)) { message = "\($0)" }
            return message
        }
        let added = try refusal(binding: "await({{element}}, {{timeout}})")
        XCTAssertTrue(added.contains("9 of them are waits that answer a system prompt"), added)
        let answered = try refusal(binding: "await({{element}}, {{timeout}}, {{answersSystemPrompts}})")
        XCTAssertFalse(answered.contains("waits that answer"), answered)
    }

    /// No file has fewer than one line, so such a limit is a mistake in the context, not a long file.
    func testALimitBelowOneIsRefusedAsAContextValue() throws {
        let emitters: [(any StudioCodeEmitting, Platform)] = [
            (XCUITestEmitter(), .ios), (EspressoEmitter(), .android), (ComposeEspressoEmitter(), .android)
        ]
        for (emitter, platform) in emitters {
            for limit in [0, -1] {
                let refused = test(platform: platform, context: .init(codeStyle: .init(maxFileLines: limit)))
                XCTAssertThrowsError(try emitter.generate(refused)) { error in
                    guard case let TestCodeGeneratorError.invalidContextValue(key, _) = error else {
                        return XCTFail("\(error)")
                    }
                    XCTAssertEqual(key, "codeStyle.maxFileLines")
                }
            }
        }
    }
}
