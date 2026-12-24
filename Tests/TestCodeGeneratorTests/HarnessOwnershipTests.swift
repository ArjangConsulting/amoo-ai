// swiftlint:disable multiline_arguments
import StudioProtocol
import TestCodeGenerator
import XCTest

final class HarnessOwnershipTests: XCTestCase {
    func testHarnessOwnedAppUsesFactoryAndInheritedWaitWithoutShadowing() throws {
        let context = StudioTestContext(
            imports: ["AppUIIdentifiers"], baseClass: "AppUITestCase", harnessLaunchesApp: true,
            selectorExpressions: ["tasks": "AppUIAutomationID.Tab.tasks"],
            idLookupTemplate: "app.element(id: {{id}})", harnessOwnsApp: true,
            factoryOverride: "super.makeApplication().usingLanguage(\"en\", locale: \"en_US\")",
            waitBindings: ["waitForHittability": "waitForExistence({{element}})"],
            timeoutExpressions: ["default": "UITestConstants.timeout"]
        )
        let test = StudioAuthoredTest(
            formatVersion: 1, name: "Task Creation", description: "", platform: .ios,
            steps: [], testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "1", tool: "tap_element", arguments: ["id": "tasks"])
            ])
        )
        let source = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(source.contains("\nfinal class TaskCreationTest: AppUITestCase"), source)
        XCTAssertTrue(source.contains("override func makeApplication() -> XCUIApplication"))
        XCTAssertTrue(source.contains("super.makeApplication().usingLanguage(\"en\", locale: \"en_US\")"))
        XCTAssertTrue(source.contains("app.element(id: AppUIAutomationID.Tab.tasks)"))
        XCTAssertFalse(source.contains("var app"))
        XCTAssertFalse(source.contains("app.launch()"))
        XCTAssertFalse(source.contains("func waitForHittability"))
        XCTAssertTrue(source.contains("waitForExistence(tasksTab)"), source)
        let fixture = source.replacingOccurrences(of: "import AppUIIdentifiers\n", with: "") + """

        enum UITestConstants { static let timeout: TimeInterval = 5 }
        enum AppUIAutomationID {
            enum Tab { static let tasks = "tasks" }
        }
        @MainActor
        class AppUITestCase: XCTestCase {
            var app = XCUIApplication()
            func makeApplication() -> XCUIApplication { app }
            func waitForExistence(_ element: XCUIElement) {}
        }
        extension XCUIApplication {
            func element(id: String) -> XCUIElement { descendants(matching: .any)[id] }
            func usingLanguage(_ language: String, locale: String) -> XCUIApplication { self }
        }
        """
        try CompileVerification.verifySwiftCompiles(fixture, swiftVersion: 6)
    }

    /// A harness that launches with no factory override leaves nowhere to configure the launch, so
    /// the recorded environment keys are reported; a factory override, or amoo's own launch, places them.
    func testLaunchEnvironmentWithNowhereToGoIsReported() {
        func test(_ context: StudioTestContext) -> StudioAuthoredTest {
            StudioAuthoredTest(
                formatVersion: 1, name: "Launch", description: "", platform: .ios, steps: [],
                requirements: StudioTestRequirements(launchEnvironment: ["MOCK": "1", "PROFILE": "clean"]),
                testContext: context
            )
        }
        XCTAssertEqual(
            LaunchPlacement.unplacedEnvironmentKeys(in: test(StudioTestContext(harnessLaunchesApp: true))),
            ["MOCK", "PROFILE"]
        )
        let factory = StudioTestContext(harnessLaunchesApp: true, factoryOverride: "super.makeApplication()")
        XCTAssertEqual(LaunchPlacement.unplacedEnvironmentKeys(in: test(factory)), [])
        XCTAssertEqual(LaunchPlacement.unplacedEnvironmentKeys(in: test(StudioTestContext())), [])
    }

    /// A relaunch calls the harness's helper; with none, only a test that owns and launches `app`
    /// can relaunch it itself.
    func testRelaunchUsesTheHarnessHelperOrTheAppTheTestOwns() throws {
        let test = StudioAuthoredTest(
            formatVersion: 1, name: "Persistence", description: "", platform: .ios,
            steps: [], compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "1", tool: "relaunch_application", arguments: [:])
            ])
        )
        let owned = try XCUITestEmitter().generate(test).source
        XCTAssertTrue(owned.contains("        app.terminate()\n        app.launch()"), owned)
        let harness = StudioTestContext(harnessLaunchesApp: true, harnessOwnsApp: true)
        XCTAssertThrowsError(try XCUITestEmitter().generate(test.replacingTestContext(harness)))
        let context = StudioTestContext(relaunchHelper: "relaunchApplication()")
        let source = try XCUITestEmitter().generate(test.replacingTestContext(context)).source
        XCTAssertTrue(source.contains("        relaunchApplication()"))
        XCTAssertFalse(source.contains("app.terminate()"))
    }

    func testARelaunchThatDroppedEnvironmentNeedsThoseKeysDeclaredAsResets() throws {
        let test = StudioAuthoredTest(
            formatVersion: 1, name: "Persistence", description: "", platform: .ios,
            steps: [], compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "1", tool: "relaunch_application", arguments: ["without_environment": "APP_RESET_STATE"])
            ])
        )
        let undeclared = StudioTestContext(relaunchHelper: "relaunchApplication()")
        XCTAssertThrowsError(try XCUITestEmitter().generate(test.replacingTestContext(undeclared)))
        let declared = StudioTestContext(
            relaunchHelper: "relaunchApplication()", relaunchResetEnvironmentKeys: ["APP_RESET_STATE"]
        )
        let source = try XCUITestEmitter().generate(test.replacingTestContext(declared)).source
        XCTAssertTrue(source.contains("        relaunchApplication()"), source)
    }

    func testAssertionBindingPreservesExpectedValueAndTimeoutConstant() throws {
        let test = StudioAuthoredTest(
            formatVersion: 1, name: "Assertions", description: "", platform: .ios,
            steps: [], compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "1", tool: "assert_text", arguments: ["id": "title", "value": "A \"task\""])
            ])
        )
        let context = StudioTestContext(
            timeoutExpressions: ["default": "UITestConstants.timeout"],
            assertionBindings: ["assert_text": "assertLabel({{element}}, equals: {{value}}, timeout: {{timeout}})"]
        )
        let source = try XCUITestEmitter().generate(test.replacingTestContext(context)).source
        XCTAssertTrue(source.contains("timeout: UITestConstants.timeout"))
        XCTAssertTrue(source.contains(#"equals: "A \"task\"""#), source)
        let invalid = StudioTestContext(assertionBindings: ["assert_text": "assertVisible({{element}})"])
        XCTAssertThrowsError(try XCUITestEmitter().generate(test.replacingTestContext(invalid)))
    }

    /// A flow launched against a mock server needs the harness's mock-server factory, not the default
    /// one: generated from an app's context, the test ran against in-app fakes and failed.
    func testALaunchKeyPicksItsFactoryAndOwnsThatKey() throws {
        let context = StudioTestContext(
            baseClass: "AppUITestCase", harnessLaunchesApp: true, harnessOwnsApp: true,
            factoryOverride: "super.makeApplication()",
            factoryOverrides: ["MOCK_SERVER_URL": "XCUIApplication().withMockServer()"]
        )
        func source(environment: [String: String]) throws -> String {
            try XCUITestEmitter().generate(StudioAuthoredTest(
                formatVersion: 1, name: "Mocked", description: "", platform: .ios, steps: [],
                requirements: StudioTestRequirements(launchEnvironment: environment), testContext: context,
                compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                    .init(id: "1", tool: "tap_element", arguments: ["id": "go"])
                ])
            )).source
        }
        let mocked = try source(environment: ["MOCK_SERVER_URL": "http://127.0.0.1:8090", "PROFILE": "clean"])
        XCTAssertTrue(mocked.contains("let app = XCUIApplication().withMockServer()"), mocked)
        XCTAssertFalse(mocked.contains("MOCK_SERVER_URL"), "the chosen factory owns its key")
        XCTAssertTrue(mocked.contains("app.launchEnvironment[\"PROFILE\"] = \"clean\""), mocked)

        let plain = try source(environment: ["PROFILE": "clean"])
        XCTAssertTrue(plain.contains("let app = super.makeApplication()"), plain)
    }

    func testLegacyContextRetainsEmitterOwnership() throws {
        let context = try JSONDecoder().decode(StudioTestContext.self, from: Data("{}".utf8))
        XCTAssertFalse(context.harnessOwnsApp)
        XCTAssertNil(context.factoryOverride)
        XCTAssertTrue(context.waitBindings.isEmpty)
    }
}

// swiftlint:enable multiline_arguments
