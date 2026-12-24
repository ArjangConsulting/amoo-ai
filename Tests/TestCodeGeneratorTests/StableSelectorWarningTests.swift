import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `amoo generate test` names the steps that find their element by text, which break when the copy
/// or language changes.
final class StableSelectorWarningTests: XCTestCase {
    private func test(
        _ steps: [(String, [String: String])],
        platform: Platform = .ios,
        context: StudioTestContext? = nil
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Sign In",
            description: "",
            platform: platform,
            steps: [],
            testContext: context,
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: steps.enumerated().map(Self.operation)
            )
        )
    }

    private static func operation(_ step: (offset: Int, element: (String, [String: String]))) -> StudioToolOperation {
        StudioToolOperation(id: "s\(step.offset)", tool: step.element.0, arguments: step.element.1)
    }

    func testStepsActingOnTextAreNamed() throws {
        let warning = try XCTUnwrap(StableSelectorWarning.warning(for: test([
            ("tap_element", ["id": "login.email"]),
            ("set_text", ["contains_text": "Email", "value": "a"]),
            ("assert_visible", ["label": "Welcome"]),
            ("tap_element", ["label": "Sign in"])
        ])))
        XCTAssertTrue(warning.contains("2 step(s)"), warning)
        XCTAssertTrue(warning.contains("step 2 set_text contains_text \"Email\""), warning)
        XCTAssertTrue(warning.contains("step 4 tap_element label \"Sign in\""), warning)
        XCTAssertTrue(warning.contains("accessibility identifier"), warning)
        XCTAssertFalse(warning.contains("Welcome"), warning)
    }

    func testAChecksTextCountsBesideAnID() throws {
        let warning = try XCTUnwrap(StableSelectorWarning.warning(for: test([
            ("assert_selected", ["contains_text": "Inbox", "expected": "true"]),
            ("assert_visible", ["id": "home.title", "label": "Signed in"]),
            ("assert_visible", ["id": "home.title"])
        ])))
        XCTAssertTrue(warning.contains("2 step(s)"), warning)
        XCTAssertTrue(warning.contains("step 1 assert_selected contains_text \"Inbox\""), warning)
        XCTAssertTrue(warning.contains("step 2 assert_visible label \"Signed in\""), warning)
    }

    func testAndroidNamesTestTags() throws {
        let warning = try XCTUnwrap(StableSelectorWarning.warning(for: test(
            [("tap_element", ["label": "Sign in"])], platform: .android
        )))
        XCTAssertTrue(warning.contains("test tag"), warning)
    }

    func testIDsAndMappedLabelsRaiseNoWarning() {
        let context = StudioTestContext(labelExpressions: ["Sign in": "L10n.signIn"])
        XCTAssertNil(StableSelectorWarning.warning(for: test(
            [("tap_element", ["id": "login.submit"]), ("tap_element", ["label": "Sign in"])],
            context: context
        )))
    }
}
