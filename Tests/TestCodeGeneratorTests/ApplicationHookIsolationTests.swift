// swiftlint:disable multiline_arguments
import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// The generated `makeApplication()` override is `@MainActor`, so the base class's hook must be too.
/// Real-compiles the override against a base with a main-actor hook and one without.
final class ApplicationHookIsolationTests: XCTestCase {
    private static let operations: [StudioToolOperation] = [
        .init(id: "op-1", tool: "tap_element", arguments: ["id": "email-field"]),
        .init(id: "op-2", tool: "assert_visible", arguments: ["id": "submit"])
    ]

    private func synchronousOwningTest(factory: String, baseClass: String) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1, name: "Concurrency Flow", description: "", platform: .ios,
            steps: [.init(id: "step-1", instruction: "Tap", expected: "Tapped")],
            requirements: StudioTestRequirements(
                launchArguments: ["-UITest"],
                launchEnvironment: ["UI_TEST_PROFILE": "clean-home"]
            ),
            testContext: StudioTestContext(
                baseClass: baseClass,
                harnessLaunchesApp: true,
                harnessOwnsApp: true,
                factoryOverride: factory,
                synchronousLifecycle: true
            ),
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: Self.operations)
        )
    }

    /// The generated override is main-actor isolated, like everything that touches the app, so it
    /// configures the app directly and leaves no isolation warning behind, for a factory that calls the
    /// base and for one that constructs the app: XCTest's UI isolation diagnostics stay warnings even
    /// under `-warnings-as-errors`.
    func testTheFactoryOverrideConfiguresTheAppWithoutWarningsOnABaseWithAMainActorHook() throws {
        for factory in ["super.makeApplication()", "XCUIApplication(bundleIdentifier: \"com.example.app\")"] {
            let source = try XCUITestEmitter()
                .generate(synchronousOwningTest(factory: factory, baseClass: "PlainUITestCase")).source
            XCTAssertTrue(source.contains("@MainActor override func makeApplication() -> XCUIApplication {"), source)
            XCTAssertFalse(source.contains("assumeIsolated"), source)
            let result = try CompileVerification.swiftTypecheck(source + Self.plainOwningBase, swiftVersion: 6)
            XCTAssertEqual(result.exitCode, 0, result.output)
            let warnings = result.output.split(separator: "\n").filter { $0.contains(": warning:") }
            XCTAssertTrue(warnings.isEmpty, warnings.joined(separator: "\n"))
        }
    }

    /// The documented requirement: a base whose `makeApplication()` is not main-actor isolated does not
    /// compile against the generated override, and the error names the mismatch.
    func testABaseWithANonisolatedHookFailsWithAnIsolationMismatch() throws {
        let source = try XCUITestEmitter()
            .generate(synchronousOwningTest(factory: "super.makeApplication()", baseClass: "NonisolatedHookUITestCase"))
            .source
        let result = try CompileVerification.swiftTypecheck(source + Self.nonisolatedHookBase, swiftVersion: 6)
        XCTAssertNotEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(
            result.output.contains("different actor isolation from nonisolated overridden declaration"),
            result.output
        )
    }

    /// A harness base class with no class-level isolation and a synchronous lifecycle that owns `app`.
    private static let plainOwningBase = """

    class PlainUITestCase: XCTestCase {
        @MainActor var app: XCUIApplication!

        @MainActor func makeApplication() -> XCUIApplication {
            XCUIApplication()
        }

        override func setUpWithError() throws {
            try super.setUpWithError()
            nonisolated(unsafe) let testCase = self
            MainActor.assumeIsolated {
                testCase.app = testCase.makeApplication()
                testCase.app.launch()
            }
        }
    }
    """

    /// A base whose hook is nonisolated, the shape amoo's docs once recommended.
    private static let nonisolatedHookBase = """

    class NonisolatedHookUITestCase: XCTestCase {
        @MainActor var app: XCUIApplication!

        func makeApplication() -> XCUIApplication {
            MainActor.assumeIsolated { XCUIApplication() }
        }
    }
    """
}

// swiftlint:enable multiline_arguments
