import AmooCore
import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `waitBindings` and `assertionBindings` for state checks: a bound call replaces the pasted helper with
/// the repository's own shape, and a template generation cannot fill stops it.
final class BoundStateCheckCodegenTests: XCTestCase {
    private func generate(
        _ tool: String,
        _ arguments: [String: String],
        context: StudioTestContext
    ) throws -> String {
        try XCUITestEmitter().generate(StudioAuthoredTest(
            formatVersion: 1,
            name: "State",
            description: "",
            platform: .ios,
            steps: [.init(id: "step-1", instruction: "Check", expected: "State")],
            testContext: context,
            compiledPlan: .init(compiler: "session-compiler", compilerVersion: "1", toolOperations: [
                .init(id: "op-1", tool: tool, arguments: arguments)
            ])
        )).source
    }

    private static let stateChecks: [StudioToolOperation] = [
        .init(id: "a", tool: "assert_value", arguments: ["id": "name", "value": "Ada", "timeout_ms": "9000"]),
        .init(id: "b", tool: "assert_value", arguments: ["id": "note", "contains": "50%"]),
        .init(id: "c", tool: "assert_enabled", arguments: ["id": "submit", "expected": "false"]),
        .init(id: "d", tool: "assert_selected", arguments: ["id": "tab", "expected": "true"]),
        .init(id: "e", tool: "assert_selected", arguments: ["id": "other", "expected": "false"])
    ]

    private func checks(shared: Bool) throws -> String {
        try XCUITestEmitter(useTestCommons: shared).generate(StudioAuthoredTest(
            formatVersion: 1,
            name: "State",
            description: "",
            platform: .ios,
            steps: [.init(id: "step-1", instruction: "Check", expected: "State")],
            compiledPlan: .init(
                compiler: "session-compiler", compilerVersion: "1", toolOperations: Self.stateChecks
            )
        )).source
    }

    func testAValueIsWaitedForAsLongAsTheStepAllows() throws {
        let source = try checks(shared: false)
        XCTAssertTrue(source.contains(#"waitForValue(name, "value == %@", "Ada", timeout: 9.0)"#), source)
        XCTAssertTrue(source.contains(#"waitForValue(note, "value CONTAINS %@", "50%", timeout: 5.0)"#), source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    func testTheLibraryWaitsForStateAndValueWithoutPastedHelpers() throws {
        let source = try checks(shared: true)
        XCTAssertTrue(source.contains(".value(.equals(\"Ada\"))"), source)
        XCTAssertTrue(source.contains("tab.waitToBeSelected("), source)
        XCTAssertTrue(source.contains("other.wait(for: .unselected, "), source)
        for helper in ["waitForValue", "waitForEnabled", "waitForSelection"] {
            XCTAssertFalse(source.contains(helper), source)
        }
        guard let modulePath = ProcessInfo.processInfo.environment["TESTCOMMONS_XCUI_MODULE_PATH"] else {
            throw XCTSkip("Set TESTCOMMONS_XCUI_MODULE_PATH to compile against SwiftTestCommonsXCUI")
        }
        try CompileVerification.verifySwiftCompiles(source, additionalImportPaths: [modulePath], swiftVersion: 6)
    }

    func testABoundStateWaitIsCalledWithItsOwnShape() throws {
        let context = StudioTestContext(waitBindings: [
            "waitForEnabled": "harness.enabled({{element}}, {{expected}}, {{timeout}})"
        ])
        let source = try generate("assert_enabled", ["id": "submit", "expected": "false"], context: context)
        XCTAssertTrue(source.contains("harness.enabled(submit, false, 5.0)"), source)
        XCTAssertFalse(source.contains("waitForEnabled("), source)
    }

    func testAStateWaitWithoutExpectedBindsOnlyATrueCheck() throws {
        let context = StudioTestContext(waitBindings: ["waitForSelection": "harness.selected({{element}})"])
        let source = try generate("assert_selected", ["id": "tab", "expected": "true"], context: context)
        XCTAssertTrue(source.contains("harness.selected(tab)"), source)
        XCTAssertThrowsError(try generate("assert_selected", ["id": "tab", "expected": "false"], context: context))
    }

    func testAnAssertionBindingTakesExpected() throws {
        let context = StudioTestContext(assertionBindings: ["assert_enabled": "check({{element}}, {{expected}})"])
        for expected in ["true", "false"] {
            let source = try generate("assert_enabled", ["id": "submit", "expected": expected], context: context)
            XCTAssertTrue(source.contains("check(submit, \(expected))"), source)
        }
    }

    func testAPlaceholderGenerationDoesNotFillStopsIt() {
        let contexts = [
            StudioTestContext(assertionBindings: ["assert_enabled": "check({{element}}, {{bogus}})"]),
            StudioTestContext(assertionBindings: ["assert_enabled": "check({{element}}, {{selected}})"]),
            StudioTestContext(waitBindings: ["waitForExistence": "exists({{element}}, {{bogus}})"]),
            StudioTestContext(waitBindings: ["waitForEnabled": "enabled({{element}}, {{value}})"])
        ]
        for context in contexts {
            XCTAssertThrowsError(try generate("assert_enabled", ["id": "submit"], context: context)) { error in
                XCTAssertTrue("\(error)".contains("{{"), "\(error)")
            }
        }
    }
}
