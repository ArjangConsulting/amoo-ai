// swiftlint:disable multiline_arguments
import SessionCompiler
import StudioProtocol
import TestSession
import XCTest

final class SessionRelaunchCompilerTests: XCTestCase {
    func testSuccessfulPairCompilesWithoutLosingFollowingAssertion() throws {
        let result = try compile(appID: "com.example.app")
        XCTAssertEqual(
            result.studioTest.compiledPlan?.toolOperations?.map(\.tool),
            ["relaunch_application", "assert_visible"]
        )
        XCTAssertTrue(result.studioTest.compiledPlan?.excludedWarnings.isEmpty == true)
        XCTAssertEqual(result.testFlow.steps.count, 3)
    }

    /// An extension step between the terminate and the launch (a mock-server mark) keeps them one
    /// relaunch. On iOS and macOS the terminate stays where it ran, so the mark runs while the app is
    /// down; an Android instrumentation test cannot stop its own process, so there it folds into the
    /// relaunch at the launch.
    func testATerminateAndLaunchPairAcrossExtensionSteps() throws {
        let expected = [
            "ios": ["terminate_application", "moq.mark", "auth.note", "relaunch_application", "assert_visible"],
            "macos": ["terminate_application", "moq.mark", "auth.note", "relaunch_application", "assert_visible"],
            "android": ["moq.mark", "auth.note", "relaunch_application", "assert_visible"]
        ]
        for (platform, tools) in expected {
            let result = try compile(appID: "com.example.app", platform: platform, between: ["moq.mark", "auth.note"])
            let plan = try XCTUnwrap(result.studioTest.compiledPlan)
            XCTAssertEqual(plan.toolOperations?.map(\.tool), tools, platform)
            XCTAssertTrue(plan.excludedWarnings.isEmpty, "\(platform): \(plan.excludedWarnings)")
        }
    }

    func testOtherAppLifecycleRemainsExcluded() throws {
        let result = try compile(appID: "com.other.app")
        XCTAssertEqual(result.studioTest.compiledPlan?.excludedWarnings.count, 2)
    }

    /// A later launch that drops only a state-reset key from the session's own launch is a relaunch
    /// that keeps state; the dropped keys travel with it so generation can check them.
    func testALaterLaunchDroppingEnvironmentKeysIsARelaunchThatNamesThem() throws {
        let operations = try compileLaunch(environment: "AUTOMATED=1,SKIP=1").studioTest.compiledPlan?.toolOperations
        XCTAssertEqual(operations?.map(\.tool), ["relaunch_application", "assert_visible"])
        XCTAssertEqual(operations?.first?.arguments["without_environment"], "RESET")
    }

    /// A later launch that changes a value (a feature flag, say) is a relaunch with its own
    /// configuration, carried whole so the generated test launches the app as the flow did.
    func testALaterLaunchThatChangesAValueCarriesItsWholeConfiguration() throws {
        let changed = try compileLaunch(environment: "AUTOMATED=0,SKIP=1")
        let operations = try XCTUnwrap(changed.studioTest.compiledPlan?.toolOperations)
        XCTAssertEqual(operations.map(\.tool), ["relaunch_application", "assert_visible"])
        XCTAssertEqual(
            RelaunchConfiguration(of: operations[0]),
            RelaunchConfiguration(arguments: [], environment: ["AUTOMATED": "0", "SKIP": "1"])
        )
        XCTAssertNil(operations[0].arguments["without_environment"])
        XCTAssertEqual(changed.studioTest.compiledPlan?.excludedWarnings.count, 0)
    }

    /// An Android launch alone restarts the app, which a generated test cannot do, so it is reported
    /// for review; a terminate/launch pair is a relaunch, with a changed environment as on iOS.
    func testAnAndroidLaunchAloneStaysExcludedAndAPairCarriesItsConfiguration() throws {
        let android = try compileLaunch(environment: "AUTOMATED=1,SKIP=1", platform: "android")
        XCTAssertEqual(android.studioTest.compiledPlan?.toolOperations?.map(\.tool), ["assert_visible"])
        let warning = try XCTUnwrap(android.studioTest.compiledPlan?.excludedWarnings.first)
        XCTAssertEqual(warning.toolName, "device_launch_app")
        XCTAssertTrue(warning.reason.contains("restarts the app"), warning.reason)

        let pair = try compile(appID: "com.example.app", platform: "android", launchEnvironment: "FEATURE_X=1")
        let operations = try XCTUnwrap(pair.studioTest.compiledPlan?.toolOperations)
        XCTAssertEqual(operations.map(\.tool), ["relaunch_application", "assert_visible"])
        XCTAssertEqual(RelaunchConfiguration(of: operations[0])?.environment, ["FEATURE_X": "1"])
    }

    /// Going home and coming back compiles on every platform, keeping the app's process; a live launch
    /// is a cold start, so it never compiles to `activate_application`.
    func testHomeAndActivateCompileAndALaunchIsNeverAnActivation() throws {
        for platform in ["ios", "android"] {
            let result = try compile(
                tools: ["find_elements", "press_home", "activate_application"], platform: platform
            )
            let plan = try XCTUnwrap(result.studioTest.compiledPlan)
            XCTAssertEqual(
                plan.toolOperations?.map(\.tool), ["assert_visible", "press_home", "activate_application"], platform
            )
            XCTAssertEqual(plan.excludedWarnings, [], platform)
            XCTAssertEqual(result.studioTest.steps.suffix(2).map(\.instruction), [
                "Press Home.", "Bring the application back to the foreground."
            ])
            let launch = try compileLaunch(environment: nil, platform: platform)
            XCTAssertFalse(
                launch.studioTest.compiledPlan?.toolOperations?.contains { $0.tool == "activate_application" } == true
            )
        }
    }

    /// The operation always means the app under test, so a step that names an app is left out when that is
    /// another app, or when the recording does not say which app is under test.
    func testActivatingAnAppThatIsNotKnownToBeUnderTestIsExcluded() throws {
        for (appID, given, isKept) in [
            ("com.example.app", "com.example.app", true),
            ("com.example.app", "com.example.other", false),
            ("", "com.example.other", false),
            ("", nil, true)
        ] {
            let plan = try XCTUnwrap(
                compile(
                    tools: ["find_elements", "activate_application"],
                    platform: "ios",
                    appID: appID,
                    activated: given
                )
                .studioTest.compiledPlan
            )
            let tools = ["assert_visible"] + (isKept ? ["activate_application"] : [])
            XCTAssertEqual(plan.toolOperations?.map(\.tool), tools, "\(appID) \(given ?? "-")")
            XCTAssertEqual(plan.excludedWarnings.count, isKept ? 0 : 1)
            if !isKept {
                let warning = try XCTUnwrap(plan.excludedWarnings.first)
                XCTAssertEqual(warning.category, .actionExcluded)
                XCTAssertTrue(warning.reason.contains("brought com.example.other to the front"), warning.reason)
            }
        }
    }

    func testRelaunchUsesTheSameEnvironmentSyntaxAsTheLiveTool() throws {
        let result = try compileLaunch(environment: "AUTOMATED=a,b\nSKIP=", initialEnvironment: [
            "AUTOMATED": "a,b", "SKIP": "", "RESET": "1"
        ])
        XCTAssertEqual(result.studioTest.compiledPlan?.toolOperations?.first?.arguments["without_environment"], "RESET")
    }

    func testOmittedRelaunchEnvironmentDropsTheInitialKeys() throws {
        let result = try compileLaunch(environment: nil)
        XCTAssertEqual(
            result.studioTest.compiledPlan?.toolOperations?.first?.arguments["without_environment"],
            "AUTOMATED,RESET,SKIP"
        )
    }

    func testOmittingInitialLaunchArgumentsChangesTheConfiguration() throws {
        let result = try compileLaunch(environment: nil, initialArguments: ["-UITest"])
        let relaunch = try XCTUnwrap(result.studioTest.compiledPlan?.toolOperations?.first)
        XCTAssertEqual(RelaunchConfiguration(of: relaunch), RelaunchConfiguration(arguments: [], environment: [:]))
    }

    private func compile(
        tools: [String],
        platform: String,
        appID: String = "com.example.app",
        activated: String? = nil
    ) throws -> CompileSessionToPlanResult {
        let now = Date()
        let actions = tools.map { tool in
            var arguments = tool == "find_elements" ? ["id": "task"] : [:]
            if tool == "activate_application" {
                arguments["app_id"] = activated
            }
            return SessionAction(
                timestamp: now, toolName: tool, arguments: arguments, result: "ok", isError: false
            )
        }
        let report = SessionReport(
            sessionID: "session", appID: appID, deviceID: "device", platform: platform,
            startedAt: now, endedAt: now, durationSeconds: 1, actionCount: actions.count, errorCount: 0,
            isActive: false, actions: actions
        )
        return try SessionPlanCompiler.compile(report: report, testName: "Background", testDescription: "")
    }

    private func compileLaunch(
        environment: String?,
        platform: String = "ios",
        initialArguments: [String] = [],
        initialEnvironment: [String: String] = ["AUTOMATED": "1", "SKIP": "1", "RESET": "1"]
    ) throws -> CompileSessionToPlanResult {
        let now = Date()
        var arguments = ["app_id": "com.example.app"]
        arguments["environment"] = environment
        let actions: [SessionAction] = [
            .init(
                timestamp: now, toolName: "device_launch_app",
                arguments: arguments,
                result: "ok", isError: false
            ),
            .init(timestamp: now, toolName: "assert_visible", arguments: ["id": "task"], result: "ok", isError: false)
        ]
        let report = SessionReport(
            sessionID: "session", appID: "com.example.app", deviceID: "device", platform: platform,
            startedAt: now, endedAt: now, durationSeconds: 1, actionCount: 2, errorCount: 0,
            isActive: false, actions: actions,
            launchArguments: initialArguments, launchEnvironment: initialEnvironment
        )
        return try SessionPlanCompiler.compile(report: report, testName: "Persistence", testDescription: "")
    }

    private func compile(
        appID: String,
        platform: String = "ios",
        between: [String] = [],
        launchEnvironment: String? = nil
    ) throws -> CompileSessionToPlanResult {
        let now = Date()
        let extensionSteps = between.map {
            SessionAction(timestamp: now, toolName: $0, arguments: ["label": "relaunch"], result: "ok", isError: false)
        }
        let actions: [SessionAction] = [
            .init(
                timestamp: now,
                toolName: "device_terminate_app",
                arguments: ["app_id": appID],
                result: "ok",
                isError: false
            )
        ] + extensionSteps + [
            .init(
                timestamp: now,
                toolName: "device_launch_app",
                arguments: ["app_id": appID, "environment": launchEnvironment].compactMapValues { $0 },
                result: "ok",
                isError: false
            ),
            .init(timestamp: now, toolName: "assert_visible", arguments: ["id": "task"], result: "ok", isError: false)
        ]
        let report = SessionReport(
            sessionID: "session", appID: "com.example.app", deviceID: "device", platform: platform,
            startedAt: now, endedAt: now, durationSeconds: 1, actionCount: actions.count, errorCount: 0,
            isActive: false, actions: actions
        )
        return try SessionPlanCompiler.compile(report: report, testName: "Persistence", testDescription: "")
    }
}

// swiftlint:enable multiline_arguments
