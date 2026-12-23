// swiftlint:disable multiline_arguments
import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `press_home` and `activate_application` in each emitter: the app goes to the background and comes
/// back without a relaunch. A test without them carries no helper and no UiAutomator import.
final class AppSwitchingCodegenTests: XCTestCase {
    private static let uiDeviceImport = "import androidx.test.uiautomator.UiDevice"
    private static let homeImports = [
        uiDeviceImport, "import android.os.SystemClock", "import androidx.test.uiautomator.By",
        "import androidx.test.uiautomator.Until"
    ]
    private static let registryImport = "import androidx.test.platform.app.InstrumentationRegistry"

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
                    XCTAssertTrue(source.contains("    private fun activateApplication() {"), source)
                    XCTAssertTrue(source.contains("context.startActivity(intent.setPackage(null))"), source)
                    for line in Self.homeImports + [Self.registryImport] {
                        XCTAssertEqual(source.components(separatedBy: line + "\n").count, 2, "\(line)\n\(source)")
                    }
                    try CompileVerification.verifyKotlinCompiles(source)
                }
            }
        }
    }

    /// Pressing Home returns while the app is only paused, so a step after it could bring the app back
    /// before it ever stopped: the helper waits for the app's window to go, and fails if it stays.
    private func assertPressHomeWaitsForTheAppToLeave(_ source: String) throws {
        let helper = try XCTUnwrap(source.range(of: "    private fun pressHome() {"), source)
        let press = try XCTUnwrap(
            source.range(of: "device.pressHome()", range: helper.upperBound ..< source.endIndex), source
        )
        let wait = try XCTUnwrap(
            source.range(of: "check(device.wait(Until.gone(app), 5_000L) == true)"), source
        )
        XCTAssertLessThan(press.lowerBound, wait.lowerBound, source)
        // The window can be gone before ProcessLifecycleOwner's 700 ms delay has run out.
        let outlast = try XCTUnwrap(source.range(of: "SystemClock.sleep(1_000L)"), source)
        XCTAssertLessThan(wait.lowerBound, outlast.lowerBound, source)
        XCTAssertTrue(source.contains("By.pkg(instrumentation.targetContext.packageName).depth(0)"), source)
    }

    func testAndroidBringsOnlyWhatEachStepUses() throws {
        for shared in [false, true] {
            for emitter: any StudioCodeEmitting in [
                EspressoEmitter(useTestCommons: shared), ComposeEspressoEmitter(useTestCommons: shared)
            ] {
                let home = try emitter.generate(makeTest(["press_home"], platform: .android)).source
                XCTAssertTrue(home.contains(Self.uiDeviceImport), home)
                XCTAssertFalse(home.contains("activateApplication"), home)
                try assertPressHomeWaitsForTheAppToLeave(home)

                let activate = try emitter.generate(makeTest(["activate_application"], platform: .android)).source
                XCTAssertFalse(activate.contains("uiautomator"), activate)
                XCTAssertFalse(activate.contains("pressHome"), activate)
                XCTAssertTrue(activate.contains(Self.registryImport), activate)

                let neither = try emitter.generate(makeTest([], platform: .android)).source
                XCTAssertFalse(neither.contains("uiautomator"), neither)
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
