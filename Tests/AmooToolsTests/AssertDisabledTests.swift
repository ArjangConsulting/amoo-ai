import AmooCore
@testable import AmooTools
@testable import SessionCompiler
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

// swiftlint:disable multiline_arguments

/// `assert_enabled` with `expected: false` asserts a control is on screen and disabled (a submit
/// button while the form shows an error), polling like the other state assertions, and the
/// generated tests on both platforms assert the same.
final class AssertDisabledTests: XCTestCase {
    private func assertEnabled(
        _ arguments: [String: String], enabled: Bool?
    ) async -> (ToolResult, [String: Value]) {
        let driver = SubmitDriver(enabled: enabled)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_enabled",
            arguments: arguments.merging(["id": "submit", "timeout_ms": "300"]) { current, _ in current }
        )
        return (result, result.structuredContent?.objectValue ?? [:])
    }

    func testExpectedFalsePassesOnADisabledControl() async {
        let (result, fields) = await assertEnabled(["expected": "false"], enabled: false)
        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(fields["passed"], .bool(true))
    }

    func testExpectedFalseFailsOnAnEnabledControlAndSaysWhatItSaw() async {
        let (result, fields) = await assertEnabled(["expected": "false"], enabled: true)
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields["property"], .string("disabled"), result.content)
        XCTAssertNil(fields["expected"], "the state is the property, not a value comparison")
        XCTAssertTrue(result.content.contains("enabled=true"), result.content)
    }

    func testExpectedFalseDoesNotPassWhenTheControlIsMissing() async {
        let (result, _) = await assertEnabled(["expected": "false"], enabled: nil)
        XCTAssertTrue(result.isError, result.content)
    }

    func testExpectedTrueAndOmittedStillAssertEnabled() async {
        for arguments in [["expected": "true"], [:]] {
            let (passing, _) = await assertEnabled(arguments, enabled: true)
            XCTAssertFalse(passing.isError, passing.content)
            let (failing, _) = await assertEnabled(arguments, enabled: false)
            XCTAssertTrue(failing.isError, failing.content)
        }
    }

    func testAnUnrecognisedExpectationIsRejected() async {
        let (result, fields) = await assertEnabled(["expected": "no"], enabled: false)
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields["code"], .string("invalid_argument"), result.content)
    }

    func testThePlanKeepsOnlyADisabledExpectation() {
        let disabled = SessionPlanCompiler.translateAssertEnabled(["id": "submit", "expected": "FALSE"])
        XCTAssertEqual(disabled?.studioArguments["expected"], "false")
        let enabled = SessionPlanCompiler.translateAssertEnabled(["id": "submit", "expected": "true"])
        XCTAssertNil(enabled?.studioArguments["expected"], "plans that never asked for disabled are unchanged")
        XCTAssertNil(SessionPlanCompiler.translateAssertEnabled(["id": "submit", "expected": "maybe"]))
    }

    func testGeneratedTestsAssertADisabledControl() throws {
        let operation = StudioToolOperation(
            id: "op-1", tool: "assert_enabled", arguments: ["id": "submit", "expected": "false"]
        )
        let ios = try XCUITestEmitter().generate(test(.ios, operation)).source
        XCTAssertTrue(ios.contains(#"waitForEnabled(submit, expected: false, named: "submit", timeout: 5.0)"#), ios)

        let espresso = try EspressoEmitter().generate(test(.android, operation)).source
        XCTAssertTrue(espresso.contains("check(matches(not(isEnabled())))"), espresso)
        XCTAssertTrue(espresso.contains("import org.hamcrest.Matchers.not"), espresso)

        let compose = try ComposeEspressoEmitter().generate(test(.android, operation)).source
        XCTAssertTrue(compose.contains(".assertIsNotEnabled()"), compose)
        XCTAssertTrue(compose.contains("import androidx.compose.ui.test.assertIsNotEnabled"), compose)
    }

    func testAnEnabledAssertionEmitsNoNewImport() throws {
        let operation = StudioToolOperation(id: "op-1", tool: "assert_enabled", arguments: ["id": "submit"])
        let espresso = try EspressoEmitter().generate(test(.android, operation)).source
        XCTAssertFalse(espresso.contains("import org.hamcrest.Matchers.not"), espresso)
        let compose = try ComposeEspressoEmitter().generate(test(.android, operation)).source
        XCTAssertFalse(compose.contains("assertIsNotEnabled"), compose)
    }

    func testANamedHelperMustTakeTheDisabledExpectation() throws {
        let context = StudioTestContext(helpers: [
            .init(name: "assertEnabled", callTemplate: "assertEnabled({{id}})")
        ])
        let operation = StudioToolOperation(
            id: "op-1", tool: "assert_enabled", arguments: ["id": "submit", "expected": "false"]
        ).bindingHelper("assertEnabled")
        XCTAssertThrowsError(try XCUITestEmitter().generate(test(.ios, operation, context: context))) {
            guard case .invalidArgument(_, "helper", _)? = $0 as? TestCodeGeneratorError else {
                return XCTFail("\($0)")
            }
        }
    }

    func testADisabledAssertionIsNeverBoundToAValueHelper() {
        let context = StudioTestContext(helpers: [
            .init(name: "assertValue", callTemplate: "assertValue(id: {{id}}, equals: {{expected}})")
        ])
        let operation = StudioToolOperation(
            id: "op-1", tool: "assert_enabled", arguments: ["id": "submit", "expected": "false"]
        )
        let bound = HelperBinder.bindingContextHelpers(test(.ios, operation, context: context))
        XCTAssertNil(bound.compiledPlan?.toolOperations?.first?.helper)
    }

    func testADescriptionCannotAssertADisabledControl() async {
        let driver = SubmitDriver(enabled: false)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_enabled", arguments: ["description": "Submit", "expected": "false"]
        )
        XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("invalid_argument"), result.content)
    }

    private func test(
        _ platform: Platform,
        _ operation: StudioToolOperation,
        context: StudioTestContext? = nil
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Disabled Submit",
            description: "",
            platform: platform,
            steps: [.init(id: "step-1", instruction: "Submit with an error", expected: "Submit is disabled")],
            testContext: context,
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: [operation])
        )
    }
}

/// A submit button that is enabled, disabled, or not on screen (`nil`).
private actor SubmitDriver: PlatformDriver {
    private let enabled: Bool?

    init(enabled: Bool?) {
        self.enabled = enabled
    }

    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
        try await findElements(selector, appID: nil)
    }

    func findElements(_: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
        guard let enabled else { return [] }
        return [ElementInfo(
            id: "submit", label: "Submit", type: .button,
            frame: Rect(x: 0, y: 0, width: 120, height: 44), isEnabled: enabled
        )]
    }

    func currentApp() async throws -> CurrentApp {
        CurrentApp(bundleID: "com.example.app", targetBundleID: "com.example.app")
    }
}

// swiftlint:enable multiline_arguments
