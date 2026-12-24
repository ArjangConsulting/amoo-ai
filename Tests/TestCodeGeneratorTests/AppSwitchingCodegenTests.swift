// swiftlint:disable multiline_arguments
import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `press_home` and `activate_application` in each emitter: the app goes to the background and comes
/// back without a relaunch. A test without them carries no helper and no UiAutomator import.
final class AppSwitchingCodegenTests: XCTestCase {
    private static let monitorImport = "import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry"
    private static let intentImport = "import android.content.Intent"
    private static let registryImport = "import androidx.test.platform.app.InstrumentationRegistry"
    private static let homeImports = [intentImport, monitorImport]

    private func makeTest(
        _ tools: [String],
        platform: Platform,
        context: StudioTestContext? = nil,
        answeringDialogs: Bool = false
    ) -> StudioAuthoredTest {
        let tap = StudioToolOperation(id: "first", tool: "tap_element", arguments: ["id": "submit"])
        let again = StudioToolOperation(id: "last", tool: "tap_element", arguments: ["id": "submit"])
        let switches = tools.enumerated().map {
            StudioToolOperation(id: "op-\($0.offset)", tool: $0.element, arguments: [:])
        }
        return StudioAuthoredTest(
            formatVersion: 1, name: "Background", description: "", platform: platform, steps: [],
            testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [tap] + switches + [again])
        ).answeringSystemDialogs(answeringDialogs)
    }

    /// The elements looked up before stay valid: the process never stopped.
    func testXCUITestPressesHomeAndActivatesKeepingItsLookups() throws {
        let source = try XCUITestEmitter()
            .generate(makeTest(["press_home", "activate_application"], platform: .ios)).source
        XCTAssertTrue(source.contains("        XCUIDevice.shared.press(.home)\n        app.activate()\n"), source)
        XCTAssertEqual(source.components(separatedBy: "let submit").count, 2, source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6, extraArguments: ["-warnings-as-errors"])
    }

    func testAMacActivatesButHasNoHomeButton() throws {
        let emitter = XCUITestEmitter(useTestCommons: false, target: .macos)
        let source = try emitter.generate(makeTest(["activate_application"], platform: .macos)).source
        XCTAssertTrue(source.contains("        app.activate()\n"), source)
        XCTAssertThrowsError(try emitter.generate(makeTest(["press_home"], platform: .macos))) { error in
            guard case let TestCodeGeneratorError.unsupportedOnTarget(tool, target, _) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(tool, "press_home")
            XCTAssertEqual(target, "macOS")
        }
    }

    /// Standalone and shared, with and without the system-dialog helpers, which import the same names.
    func testAndroidPressesHomeAndActivatesThroughAPastedHelper() throws {
        for shared in [false, true] {
            for answeringDialogs in [false, true] {
                let test = makeTest(
                    ["press_home", "activate_application"], platform: .android, answeringDialogs: answeringDialogs
                )
                for source in try [
                    EspressoEmitter(useTestCommons: shared).generate(test).source,
                    ComposeEspressoEmitter(useTestCommons: shared).generate(test).source
                ] {
                    XCTAssertTrue(
                        source.contains("            pressHome()\n            activateApplication()\n"), source
                    )
                    try assertPressHomeWaitsForTheAppToLeave(source)
                    if !answeringDialogs {
                        XCTAssertFalse(source.contains("uiautomator"), source)
                    }
                    XCTAssertTrue(source.contains("    private fun activateApplication() {"), source)
                    try assertActivateResumesTheRunningTask(source)
                    for line in Self.homeImports + [Self.registryImport] {
                        XCTAssertEqual(source.components(separatedBy: line + "\n").count, 2, "\(line)\n\(source)")
                    }
                    try CompileVerification.verifyKotlinCompiles(source)
                }
            }
        }
    }

    /// A step right after Home could bring the app back before it stopped, so the helper waits for every
    /// Activity to stop and then outlasts `ProcessLifecycleOwner`. UiAutomator would clash with a
    /// companion holding the device's UiAutomation.
    private func assertPressHomeWaitsForTheAppToLeave(_ source: String) throws {
        let helper = try XCTUnwrap(source.range(of: "    private fun pressHome() {"), source)
        let home = try XCTUnwrap(
            source.range(of: "Intent.CATEGORY_HOME", range: helper.upperBound ..< source.endIndex), source
        )
        let wait = try XCTUnwrap(
            source.range(of: "listOf(Stage.RESUMED, Stage.PAUSED, Stage.STARTED)"), source
        )
        XCTAssertLessThan(home.lowerBound, wait.lowerBound, source)
        let outlast = try XCTUnwrap(source.range(of: "SystemClock.sleep(1_000L)"), source)
        XCTAssertLessThan(wait.lowerBound, outlast.lowerBound, source)
        XCTAssertFalse(source.contains("device.pressHome()"), source)
        XCTAssertEqual(source.components(separatedBy: "private fun awaitActivities(").count, 2, source)
    }

    /// An intent resumes the task only when it equals the one that started it, so the task itself is moved
    /// to the front, and the intent serves an app with no task left. The test fails on another Activity.
    private func assertActivateResumesTheRunningTask(_ source: String) throws {
        let move = try XCTUnwrap(source.range(of: "task.moveToFront()"), source)
        let intent = try XCTUnwrap(source.range(of: "context.startActivity(intent.setPackage(null))"), source)
        XCTAssertLessThan(move.lowerBound, intent.lowerBound, source)
        XCTAssertTrue(source.contains("check(returned in left || "), source)
    }

    func testAndroidBringsOnlyWhatEachStepUses() throws {
        for shared in [false, true] {
            for emitter: any StudioCodeEmitting in [
                EspressoEmitter(useTestCommons: shared), ComposeEspressoEmitter(useTestCommons: shared)
            ] {
                let home = try emitter.generate(makeTest(["press_home"], platform: .android)).source
                XCTAssertTrue(home.contains(Self.monitorImport), home)
                XCTAssertFalse(home.contains("uiautomator"), home)
                XCTAssertFalse(home.contains("activateApplication"), home)
                try assertPressHomeWaitsForTheAppToLeave(home)

                let activate = try emitter.generate(makeTest(["activate_application"], platform: .android)).source
                XCTAssertFalse(activate.contains("uiautomator"), activate)
                XCTAssertFalse(activate.contains("pressHome"), activate)
                XCTAssertTrue(activate.contains(Self.registryImport), activate)
                XCTAssertTrue(activate.contains("getActivitiesInStage(Stage.RESUMED).isNotEmpty()"), activate)

                let neither = try emitter.generate(makeTest([], platform: .android)).source
                XCTAssertFalse(neither.contains("uiautomator"), neither)
                XCTAssertFalse(neither.contains("awaitActivities"), neither)
                XCTAssertFalse(neither.contains("pressHome"), neither)
                XCTAssertFalse(neither.contains("activateApplication"), neither)
            }
        }
    }

    /// A repository's own dialog helper brings no UiAutomator import, so the step brings its own.
    func testABoundDialogHelperStillLeavesTheHomeStepItsImports() throws {
        let context = StudioTestContext(systemDialogBindings: .init(answeringSystemDialog: "retrying { {{step}} }"))
        let test = makeTest(["press_home"], platform: .android, context: context, answeringDialogs: true)
        for source in try [EspressoEmitter().generate(test).source, ComposeEspressoEmitter().generate(test).source] {
            for line in Self.homeImports + [Self.registryImport] {
                XCTAssertTrue(source.contains(line), source)
            }
        }
    }
}

// swiftlint:enable multiline_arguments
