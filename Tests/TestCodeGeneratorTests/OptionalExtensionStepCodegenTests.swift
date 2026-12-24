// swiftlint:disable multiline_arguments
import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// The code a flow extension supplies for a step the flow marks `"optional": true`.
final class OptionalExtensionStepCodegenTests: XCTestCase {
    private func extensionTest(
        _ platform: Platform,
        _ steps: [(code: String, optional: Bool)],
        code: StudioExtensionCode,
        preLaunch: Int? = nil,
        context: StudioTestContext? = nil
    ) -> StudioAuthoredTest {
        var plan = StudioCompiledPlan(
            compiler: "test", compilerVersion: "1",
            toolOperations: steps.enumerated().map { index, step in
                .init(id: "step-\(index)", tool: StudioExtensionCode.operationTool, arguments: [
                    StudioExtensionCode.codeArgument: step.code,
                    StudioExtensionCode.stepArgument: "example.step\(index)"
                ], optional: step.optional)
            } + [.init(id: "step-\(steps.count)", tool: "tap_element", arguments: ["id": "done"])]
        )
        plan.preLaunchOperations = preLaunch
        var test = OptionalStepCodegenTests.test(platform, context: context).replacingPlan(plan)
        test.extensionCode = code
        return test
    }

    private let swiftCode = StudioExtensionCode(
        members: [
            "private func check() throws -> Int { 1 }", "private func fetch() async throws -> Int { 1 }"
        ],
        requiresThrows: true, requiresAsync: true
    )

    func testOptionalExtensionStepsRunInABlockAsyncOnlyWhenTheyAwait() throws {
        let test = extensionTest(.ios, [
            ("let first = try check()\nXCTAssertEqual(first, 1)", true),
            ("let second = try await fetch()\nXCTAssertEqual(second, 1)", true),
            ("_ = try await fetch()", false)
        ], code: swiftCode)
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains("        optionalStep(\"example.step0\") {\n            let first"), source)
        XCTAssertTrue(
            source.contains("        await optionalAsyncStep(\"example.step1\") {\n            let sec"),
            source
        )
        XCTAssertTrue(source.contains("\n        _ = try await fetch()"), source)
        XCTAssertNil(OptionalStepWarning.warning(for: test))
        try CompileVerification.verifySwiftCompiles(source)
        try CompileVerification.verifySwiftCompiles(
            source, swiftVersion: 6, extraArguments: ["-default-isolation", "MainActor"]
        )
    }

    func testAnOptionalExtensionStepBeforeTheLaunchPastesItsHelper() throws {
        let test = extensionTest(.ios, [("_ = try check()", true)], code: swiftCode, preLaunch: 1)
        let source = try XCUITestEmitter().generate(test).source
        let block = try XCTUnwrap(source.range(of: "optionalStep(\"example.step0\") {"), source)
        let launch = try XCTUnwrap(source.range(of: "app.launch()"), source)
        XCTAssertLessThan(block.lowerBound, launch.lowerBound)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    /// The block would hide the local from the step that uses it.
    func testAStepWhoseLocalALaterStepUsesStaysRequiredAndIsNamed() throws {
        let test = extensionTest(.ios, [
            ("let baseline = try check()", true), ("XCTAssertEqual(baseline, 1)", false)
        ], code: swiftCode)
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertFalse(source.contains("optionalStep("), source)
        let warning = try XCTUnwrap(OptionalStepWarning.warning(for: test))
        XCTAssertTrue(warning.contains("step 1 example.step0 is optional in the flow"), warning)
        XCTAssertTrue(warning.contains("`baseline`"), warning)
        try CompileVerification.verifySwiftCompiles(source)
    }

    func testOptionalExtensionStepsRunInAKotlinBlock() throws {
        let code = StudioExtensionCode(members: ["private fun check(): Int = 1"])
        let test = extensionTest(.android, [
            ("val first = check()\ncheck(first == 1)", true), ("check()", false)
        ], code: code)
        for emitter in [EspressoEmitter() as any StudioCodeEmitting, ComposeEspressoEmitter()] {
            let source = try emitter.generate(test).source
            XCTAssertTrue(source.contains("optionalStep(\"example.step0\") {"), source)
            XCTAssertEqual(source.unreferencedKotlinHelpers, [], source)
            try CompileVerification.verifyKotlinCompiles(source)
        }
    }
}

// swiftlint:enable multiline_arguments
