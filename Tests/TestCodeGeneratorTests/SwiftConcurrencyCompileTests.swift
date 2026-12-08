// swiftlint:disable multiline_arguments
import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Real-compiles generated XCUITest source under Swift 6 and strict concurrency.
///
/// `XCUIApplication` and `XCUIElement` are main-actor isolated, so a generated `XCTestCase`
/// subclass that constructs the app in a property initializer, or forms `\.isHittable` /
/// `\.isSelected` key paths, only compiles when the class itself is isolated to `@MainActor`.
/// Without it a Swift 6 UI-test target rejects the file with "main actor-isolated default value in
/// a nonisolated context" and "cannot form key path to main actor-isolated property".
///
/// Set `AMOO_COMPILE_DEVELOPER_DIR` to another Xcode to repeat the check under its Swift version.
final class SwiftConcurrencyCompileTests: XCTestCase {
    private static let operations: [StudioToolOperation] = [
        .init(id: "op-1", tool: "tap_element", arguments: ["id": "email-field"]),
        .init(id: "op-2", tool: "set_text", arguments: ["id": "email-field", "value": "user@example.com"]),
        .init(id: "op-3", tool: "assert_visible", arguments: ["id": "day", "contains_text": "Range end"]),
        .init(id: "op-4", tool: "assert_selected", arguments: ["id": "day", "expected": "true"]),
        .init(id: "op-5", tool: "assert_selected", arguments: ["label": "Tuesday", "expected": "false"]),
        .init(id: "op-6", tool: "assert_enabled", arguments: ["id": "submit", "parent_id": "form"]),
        .init(id: "op-7", tool: "assert_not_visible", arguments: ["id": "spinner"]),
        .init(id: "op-8", tool: "take_screenshot", arguments: [:]),
        .init(id: "op-9", tool: "press_back", arguments: [:])
    ]

    private func makeTest(context: StudioTestContext? = nil) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Concurrency Flow",
            description: "",
            platform: .ios,
            steps: [.init(id: "step-1", instruction: "Tap", expected: "Tapped")],
            testContext: context,
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: Self.operations)
        )
    }

    private func generate(context: StudioTestContext? = nil) throws -> String {
        try XCUITestEmitter().generate(makeTest(context: context)).source
    }

    // MARK: - Default scaffold

    /// Without a warning, too: overriding XCTest's nonisolated `setUpWithError` / `tearDownWithError`
    /// drew "main actor-isolated property 'app' can not be referenced from a nonisolated context" for
    /// every use of `app` in them, which compiles today and is an error in a stricter target.
    func testDefaultScaffoldCompilesUnderSwift6() throws {
        let source = try generate()
        XCTAssertTrue(source.contains("\nnonisolated final class ConcurrencyFlowTest: XCTestCase {"), source)
        XCTAssertTrue(source.contains("@MainActor override func setUp() async throws"), source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6, extraArguments: ["-warnings-as-errors"])
    }

    /// A test target whose default actor isolation is `MainActor`: a class-level `@MainActor` made
    /// XCTestCase's inherited nonisolated initializers main-actor isolated, three errors, so the
    /// isolation is written on each member instead.
    func testDefaultScaffoldCompilesInAMainActorDefaultTarget() throws {
        try CompileVerification.verifySwiftCompiles(
            generate(), swiftVersion: 6, extraArguments: ["-default-isolation", "MainActor", "-warnings-as-errors"]
        )
    }

    func testAClassLevelMainActorFailsInAMainActorDefaultTarget() throws {
        let classLevel = try generate()
            .replacingOccurrences(of: "@MainActor ", with: "")
            .replacingOccurrences(of: "nonisolated final class", with: "@MainActor\nfinal class")
        let result = try CompileVerification.swiftTypecheck(
            classLevel, swiftVersion: 6, extraArguments: ["-default-isolation", "MainActor"]
        )
        XCTAssertNotEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(
            result.output.contains("has different actor isolation from nonisolated overridden"),
            result.output
        )
    }

    func testDefaultScaffoldCompilesUnderCompleteStrictConcurrencyInSwift5Mode() throws {
        try CompileVerification.verifySwiftCompiles(
            generate(), swiftVersion: 5, extraArguments: ["-strict-concurrency=complete"]
        )
    }

    /// The negative control: the same source without its isolation reproduces both reported errors,
    /// so the passing tests above are evidence of the fix and not of a lenient compiler.
    func testWithoutMainActorTheReportedSwift6ErrorsReproduce() throws {
        let stripped = try generate().replacingOccurrences(of: "@MainActor ", with: "")
        let result = try CompileVerification.swiftTypecheck(stripped, swiftVersion: 6)
        XCTAssertNotEqual(result.exitCode, 0, "an unisolated generated class must not compile under Swift 6")
        XCTAssertTrue(result.output.contains("main actor-isolated default value"), result.output)
        XCTAssertTrue(result.output.contains("cannot form key path to main actor-isolated property"), result.output)
    }

    func testSelectionHelperIsEmittedOnlyForTestsThatAssertSelection() throws {
        let withSelection = try generate()
        XCTAssertTrue(withSelection.contains("private func waitForSelection("))

        let plain = StudioAuthoredTest(
            formatVersion: 1, name: "Plain", description: "", platform: .ios,
            steps: [.init(id: "s", instruction: "Tap", expected: "Tapped")],
            compiledPlan: .init(
                compiler: "ai", compilerVersion: "1",
                toolOperations: [.init(id: "op", tool: "tap_element", arguments: ["id": "go"])]
            )
        )
        XCTAssertFalse(try XCUITestEmitter().generate(plain).source.contains("waitForSelection"))
    }

    // MARK: - App-owned contexts and custom base classes

    /// A Swift-defined base class that is not main-actor isolated and defines its own lifecycle,
    /// the shape of a hand-written `SampleUITestCase`.
    private static let nonisolatedBase = """

    class AppUITestCase: XCTestCase {
        override func setUpWithError() throws {
            continueAfterFailure = false
        }

        override func tearDownWithError() throws {}
    }

    @MainActor
    func makeTestApplication() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)"]
        return app
    }
    """

    func testCustomNonisolatedBaseClassAndAppFactoryCompileUnderSwift6() throws {
        let context = StudioTestContext(
            baseClass: "AppUITestCase", appFactory: "makeTestApplication()", harnessLaunchesApp: true
        )
        let source = try generate(context: context)
        XCTAssertTrue(source.contains("\nfinal class ConcurrencyFlowTest: AppUITestCase {"), source)
        XCTAssertFalse(source.contains("@MainActor\nfinal class"), source)
        try CompileVerification.verifySwiftCompiles(source + Self.nonisolatedBase, swiftVersion: 6)
        try CompileVerification.verifySwiftCompiles(
            source + Self.nonisolatedBase, swiftVersion: 5, extraArguments: ["-strict-concurrency=complete"]
        )
    }

    /// A base class that owns the app and is itself isolated to the main actor.
    private static let isolatedOwningBase = """

    @MainActor
    class OwningUITestCase: XCTestCase {
        var app: XCUIApplication!

        func makeApplication() -> XCUIApplication {
            XCUIApplication()
        }

        override func setUpWithError() throws {
            app = makeApplication()
            app.launch()
        }
    }
    """

    func testHarnessOwnedApplicationOnAnIsolatedBaseCompilesUnderSwift6() throws {
        let context = StudioTestContext(
            baseClass: "OwningUITestCase",
            harnessLaunchesApp: true,
            harnessOwnsApp: true,
            factoryOverride: "super.makeApplication()"
        )
        let source = try generate(context: context)
        XCTAssertFalse(source.contains("@MainActor\nfinal class"), source)
        XCTAssertFalse(source.contains("@MainActor override func makeApplication"), "inherits the hook's isolation")
        try CompileVerification.verifySwiftCompiles(source + Self.isolatedOwningBase, swiftVersion: 6)
    }

    /// A base declared `nonisolated`, as a `MainActor`-default target needs its own bases to be,
    /// whose plain `makeApplication()` hook the generated class overrides.
    private static let nonisolatedOwningBase = """

    nonisolated class PlainOwningUITestCase: XCTestCase {
        var app: XCUIApplication!

        func makeApplication() -> XCUIApplication {
            MainActor.assumeIsolated { XCUIApplication() }
        }

        override func setUpWithError() throws {
            try super.setUpWithError()
            let application = makeApplication()
            app = application
            MainActor.assumeIsolated { application.launch() }
        }
    }
    """

    func testAHarnessOwnedAppOnANonisolatedBaseCompilesInAMainActorDefaultTarget() throws {
        let context = StudioTestContext(
            baseClass: "PlainOwningUITestCase",
            harnessLaunchesApp: true,
            harnessOwnsApp: true,
            factoryOverride: "super.makeApplication()"
        )
        let source = try generate(context: context) + Self.nonisolatedOwningBase
        try CompileVerification.verifySwiftCompiles(
            source, swiftVersion: 6, extraArguments: ["-default-isolation", "MainActor"]
        )
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    /// A harness whose async UI-test teardown traps declares `synchronousLifecycle`; the recorded
    /// launch environment then goes into `makeApplication()`, which the harness launches.
    func testSynchronousLifecycleWithRecordedLaunchCompilesUnderSwift6() throws {
        let context = StudioTestContext(
            baseClass: "OwningUITestCase",
            harnessLaunchesApp: true,
            harnessOwnsApp: true,
            factoryOverride: "super.makeApplication()",
            synchronousLifecycle: true
        )
        let test = StudioAuthoredTest(
            formatVersion: 1, name: "Concurrency Flow", description: "", platform: .ios,
            steps: [.init(id: "step-1", instruction: "Tap", expected: "Tapped")],
            requirements: StudioTestRequirements(
                launchArguments: ["-AppleLanguages", "(en)"],
                launchEnvironment: ["UI_TEST_PROFILE": "clean-home"]
            ),
            testContext: context,
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: Self.operations)
        )
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains("override func setUpWithError() throws"), source)
        XCTAssertFalse(source.contains("setUp() async"), source)
        XCTAssertFalse(source.contains("tearDownWithError"), "the owning harness attaches its own diagnostics")
        XCTAssertTrue(source.contains("app.launchEnvironment[\"UI_TEST_PROFILE\"] = \"clean-home\""), source)
        XCTAssertTrue(source.contains("app.launchArguments += [\"-AppleLanguages\", \"(en)\"]"), source)
        XCTAssertFalse(source.contains("app.launch()"), "the harness launches")
        try CompileVerification.verifySwiftCompiles(source + Self.isolatedOwningBase, swiftVersion: 6)
        try CompileVerification.verifySwiftCompiles(source + Self.nonisolatedLifecycleOwningBase, swiftVersion: 6)
    }

    /// A project on TestCommonsXCUI gets its diagnostics helper swapped into the teardown, which a
    /// synchronous owning harness does not have: generation used to crash on the missing block.
    func testSynchronousOwningHarnessOnTestCommonsGeneratesWithoutATeardown() throws {
        let context = StudioTestContext(
            imports: ["TestCommonsXCUI"],
            baseClass: "OwningUITestCase",
            harnessLaunchesApp: true,
            harnessOwnsApp: true,
            factoryOverride: "super.makeApplication()",
            synchronousLifecycle: true
        )
        let source = try generate(context: context)
        XCTAssertFalse(source.contains("tearDown"), source)
        XCTAssertFalse(source.contains("attachDiagnostics"), source)
    }

    /// A base class with no isolation, the common shape of a harness with a synchronous lifecycle,
    /// declares `makeApplication()` nonisolated. The generated override configures the app, which is
    /// main-actor isolated, so the configuration must not leave a single isolation warning behind:
    /// XCTest's UI isolation diagnostics stay warnings even under `-warnings-as-errors`.
    func testTheFactoryOverrideConfiguresTheAppWithoutWarningsOnANonisolatedBase() throws {
        let context = StudioTestContext(
            baseClass: "PlainUITestCase",
            harnessLaunchesApp: true,
            harnessOwnsApp: true,
            factoryOverride: "super.makeApplication()",
            synchronousLifecycle: true
        )
        let test = StudioAuthoredTest(
            formatVersion: 1, name: "Concurrency Flow", description: "", platform: .ios,
            steps: [.init(id: "step-1", instruction: "Tap", expected: "Tapped")],
            requirements: StudioTestRequirements(
                launchArguments: ["-UITest"],
                launchEnvironment: ["UI_TEST_PROFILE": "clean-home"]
            ),
            testContext: context,
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: Self.operations)
        )
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains("MainActor.assumeIsolated {"), source)
        let result = try CompileVerification.swiftTypecheck(source + Self.plainOwningBase, swiftVersion: 6)
        XCTAssertEqual(result.exitCode, 0, result.output)
        let warnings = result.output.split(separator: "\n").filter { $0.contains(": warning:") }
        XCTAssertTrue(warnings.isEmpty, warnings.joined(separator: "\n"))
    }

    /// A harness base class with no isolation: a synchronous lifecycle that owns `app`.
    private static let plainOwningBase = """

    class PlainUITestCase: XCTestCase {
        var app: XCUIApplication!

        func makeApplication() -> XCUIApplication {
            MainActor.assumeIsolated { XCUIApplication() }
        }

        override func setUpWithError() throws {
            try super.setUpWithError()
            let application = makeApplication()
            app = application
            MainActor.assumeIsolated { application.launch() }
        }
    }
    """

    /// A main-actor base class whose lifecycle methods are `nonisolated`, so it can run its own
    /// setup synchronously, the shape of a harness whose async UI-test teardown traps.
    private static let nonisolatedLifecycleOwningBase = """

    @MainActor
    class OwningUITestCase: XCTestCase {
        var app: XCUIApplication!

        func makeApplication() -> XCUIApplication {
            XCUIApplication()
        }

        override nonisolated func setUpWithError() throws {
            try super.setUpWithError()
            nonisolated(unsafe) let testCase = self
            MainActor.assumeIsolated {
                testCase.app = testCase.makeApplication()
                testCase.app.launch()
            }
        }

        override nonisolated func tearDownWithError() throws {
            try super.tearDownWithError()
        }
    }
    """

    func testIdLookupTemplateAndSelectorExpressionsCompileUnderSwift6() throws {
        let context = StudioTestContext(
            selectorExpressions: ["day": "AppID.day", "form": "AppID.form"],
            idLookupTemplate: "app.element(id: {{id}})"
        )
        let support = """

        enum AppID {
            static let day = "day"
            static let form = "form"
        }

        extension XCUIApplication {
            func element(id: String) -> XCUIElement {
                descendants(matching: .any)[id]
            }
        }
        """
        try CompileVerification.verifySwiftCompiles(generate(context: context) + support, swiftVersion: 6)

        let picked = StudioAuthoredTest(
            formatVersion: 1, name: "Concurrency Flow", description: "", platform: .ios,
            steps: [.init(id: "step-1", instruction: "Tap", expected: "Tapped")],
            testContext: context,
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: [
                .init(id: "op-1", tool: "tap_element", arguments: ["id": "form"]),
                .init(id: "op-2", tool: "assert_visible", arguments: ["id": "day", "first": "true"])
            ])
        )
        let source = try XCUITestEmitter().generate(picked).source
        XCTAssertTrue(source.contains(".firstMatch"), source)
        try CompileVerification.verifySwiftCompiles(source + support, swiftVersion: 6)
    }
}

// swiftlint:enable multiline_arguments
