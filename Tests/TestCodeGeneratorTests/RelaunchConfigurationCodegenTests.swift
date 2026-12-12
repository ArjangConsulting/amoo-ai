// swiftlint:disable multiline_arguments
import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A relaunch with its own launch configuration, such as a second launch that flips a feature flag
/// or switches the app's language, launches the app the way the flow did.
final class RelaunchConfigurationCodegenTests: XCTestCase {
    private func test(
        platform: Platform,
        relaunch: RelaunchConfiguration?,
        context: StudioTestContext?,
        arguments: [String] = [],
        environment: [String: String] = ["AUTOMATED": "1", "FEATURE_X": "0"]
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1, name: "Relaunch", description: "", platform: platform, steps: [],
            requirements: StudioTestRequirements(launchArguments: arguments, launchEnvironment: environment),
            testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "1", tool: "relaunch_application", arguments: relaunch?.operationArguments ?? [:]),
                .init(id: "2", tool: "assert_visible", arguments: ["id": "home.title"])
            ])
        )
    }

    private let flagOn = RelaunchConfiguration(arguments: [], environment: ["AUTOMATED": "1", "FEATURE_X": "1"])

    func testTheConfigurationRoundTripsThroughTheOperation() {
        let configuration = RelaunchConfiguration(
            arguments: ["-AppleLanguages", "(fa)"],
            environment: ["A": "x,y", "B": ""]
        )
        let operation = StudioToolOperation(
            id: "1",
            tool: "relaunch_application",
            arguments: configuration.operationArguments
        )
        XCTAssertEqual(RelaunchConfiguration(of: operation), configuration)
        XCTAssertNil(RelaunchConfiguration(of: .init(id: "1", tool: "relaunch_application", arguments: [:])))
    }

    func testAnAndroidHelperWithExtrasReceivesTheRelaunchEnvironment() throws {
        let context = StudioTestContext(relaunchHelper: "relaunchApp(extras = mapOf({{extras}}))")
        for emitter in [EspressoEmitter() as any StudioCodeEmitting, ComposeEspressoEmitter()] {
            let source = try emitter.generate(test(platform: .android, relaunch: flagOn, context: context)).source
            XCTAssertTrue(
                source.contains(#"        relaunchApp(extras = mapOf("AUTOMATED" to "1", "FEATURE_X" to "1"))"#),
                source
            )
        }
    }

    func testAHelperWithoutThePlaceholderTheRelaunchNeedsIsRefusedNamingIt() {
        let android = test(
            platform: .android,
            relaunch: flagOn,
            context: StudioTestContext(relaunchHelper: "relaunchApp()")
        )
        XCTAssertThrowsError(try EspressoEmitter().generate(android)) { error in
            XCTAssertTrue("\(error)".contains("add {{extras}}"), "\(error)")
        }
        let language = RelaunchConfiguration(arguments: ["-AppleLanguages", "(fa)"], environment: flagOn.environment)
        let swift = test(
            platform: .ios, relaunch: language,
            context: StudioTestContext(relaunchHelper: "relaunchApplication(environment: [{{environment}}])")
        )
        XCTAssertThrowsError(try XCUITestEmitter().generate(swift)) { error in
            XCTAssertTrue("\(error)".contains("add {{arguments}}"), "\(error)")
        }
    }

    func testAnAndroidRelaunchWithDifferentLaunchArgumentsIsRefused() {
        let context = StudioTestContext(relaunchHelper: "relaunchApp(extras = mapOf({{extras}}))")
        let arguments = RelaunchConfiguration(arguments: ["--debug"], environment: flagOn.environment)
        XCTAssertThrowsError(try EspressoEmitter().generate(test(
            platform: .android,
            relaunch: arguments,
            context: context
        )))
    }

    func testAnIOSHelperReceivesTheEnvironmentAndArguments() throws {
        let context = StudioTestContext(
            relaunchHelper: "relaunchApplication(arguments: [{{arguments}}], environment: [{{environment}}])"
        )
        let language = RelaunchConfiguration(arguments: ["-AppleLanguages", "(fa)"], environment: [:])
        let source = try XCUITestEmitter().generate(test(platform: .ios, relaunch: language, context: context)).source
        XCTAssertTrue(
            source.contains(#"        relaunchApplication(arguments: ["-AppleLanguages", "(fa)"], environment: [:])"#),
            source
        )
        let plain = try XCUITestEmitter().generate(test(platform: .ios, relaunch: nil, context: context)).source
        XCTAssertTrue(
            plain.contains(#"relaunchApplication(arguments: [], environment: ["AUTOMATED": "1", "FEATURE_X": "0"])"#),
            plain
        )
    }

    /// With no helper, a test whose class owns and launches `app` relaunches it itself, clearing what
    /// the earlier launch set and this one does not.
    func testAnIOSTestThatOwnsTheAppRelaunchesItWithTheConfiguration() throws {
        let language = RelaunchConfiguration(arguments: ["-AppleLanguages", "(fa)"], environment: ["AUTOMATED": "1"])
        let source = try XCUITestEmitter().generate(test(platform: .ios, relaunch: language, context: nil)).source
        XCTAssertTrue(source.contains("""
                app.terminate()
                app.launchArguments = ["-AppleLanguages", "(fa)"]
                app.launchEnvironment["AUTOMATED"] = "1"
                app.launchEnvironment["FEATURE_X"] = nil
                app.launch()
        """), source)

        let plain = try XCUITestEmitter().generate(test(platform: .ios, relaunch: nil, context: nil)).source
        XCTAssertTrue(plain.contains("""
                app.terminate()
                app.launchEnvironment["AUTOMATED"] = "1"
                app.launchEnvironment["FEATURE_X"] = "0"
                app.launch()
        """), plain)

        let harness = StudioTestContext(harnessLaunchesApp: true, harnessOwnsApp: true)
        XCTAssertThrowsError(try XCUITestEmitter().generate(test(platform: .ios, relaunch: language, context: harness)))
    }

    func testTheRelaunchCompiles() throws {
        let language = RelaunchConfiguration(arguments: ["-AppleLanguages", "(fa)"], environment: ["AUTOMATED": "1"])
        let owned = try XCUITestEmitter().generate(test(platform: .ios, relaunch: language, context: nil)).source
        try CompileVerification.verifySwiftCompiles(owned, swiftVersion: 6)

        let helper = StudioTestContext(
            relaunchHelper: "relaunchApplication(arguments: [{{arguments}}], environment: [{{environment}}])"
        )
        let called = try XCUITestEmitter().generate(test(platform: .ios, relaunch: language, context: helper)).source
        try CompileVerification.verifySwiftCompiles(called + """

        @MainActor func relaunchApplication(arguments: [String], environment: [String: String]) {}
        """, swiftVersion: 6)

        let extras = StudioTestContext(relaunchHelper: "relaunchApp(extras = mapOf({{extras}}))")
        let android = test(platform: .android, relaunch: flagOn, context: extras)
        let stub = "\nfun relaunchApp(extras: Map<String, String>) {}\n"
        try CompileVerification.verifyKotlinCompiles(EspressoEmitter().generate(android).source + stub)
        try CompileVerification.verifyKotlinCompiles(ComposeEspressoEmitter().generate(android).source + stub)
    }
}

// swiftlint:enable multiline_arguments
