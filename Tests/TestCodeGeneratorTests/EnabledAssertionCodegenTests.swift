import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// The live `assert_enabled` polls until the control reaches the expected state, so a generated test
/// waits for it too, and then still fails when the control never does.
final class EnabledAssertionCodegenTests: XCTestCase {
    private func test(_ arguments: [String: String], platform: Platform) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Submit",
            description: "",
            platform: platform,
            steps: [.init(id: "s", instruction: "Submit", expected: "Enabled")],
            compiledPlan: .init(
                compiler: "t",
                compilerVersion: "1",
                toolOperations: [.init(id: "op", tool: "assert_enabled", arguments: arguments)]
            )
        )
    }

    private func compact(_ source: String) -> String {
        source.filter { !$0.isWhitespace }.replacingOccurrences(of: ",)", with: ")")
    }

    func testXCUITestWaitsForTheState() throws {
        for shared in [false, true] {
            for expected in [true, false] {
                let arguments = ["id": "submit", "expected": "\(expected)", "timeout_ms": "8000"]
                let source = try XCUITestEmitter(useTestCommons: shared).generate(test(arguments, platform: .ios))
                    .source
                XCTAssertTrue(source.contains(#"waitForExistence(submit, named: "submit", timeout: 8.0)"#), source)
                let call = "timeout: .seconds(8.0), named: \"submit\""
                let library = expected
                    ? "submit.waitToBeEnabled(\(call))" : "submit.wait(for: .disabled, \(call))"
                let pasted = "waitForEnabled(submit, expected: \(expected), named: \"submit\", timeout: 8.0)"
                XCTAssertTrue(source.contains(shared ? library : pasted), source)
                // The library has the wait, so a test that uses it pastes no helper.
                XCTAssertEqual(source.contains("element.wait(for: \\.isEnabled, toEqual: expected"), !shared, source)
            }
        }
    }

    func testAnOmittedExpectationIsEnabledAndOtherTestsPasteNoHelper() throws {
        let source = try XCUITestEmitter().generate(test(["id": "submit"], platform: .ios)).source
        XCTAssertTrue(source.contains("waitForEnabled(submit, expected: true, "), source)
        let other = StudioAuthoredTest(
            formatVersion: 1,
            name: "Home",
            description: "",
            platform: .ios,
            steps: [.init(id: "s", instruction: "Open", expected: "Home")],
            compiledPlan: .init(
                compiler: "t",
                compilerVersion: "1",
                toolOperations: [.init(id: "op", tool: "assert_visible", arguments: ["id": "home.title"])]
            )
        )
        XCTAssertFalse(try XCUITestEmitter().generate(other).source.contains("waitForEnabled"))
    }

    func testEspressoWaitsForTheStateThenChecksTheStrictMatch() throws {
        for (expected, state) in [("true", "isEnabled()"), ("false", "not(isEnabled())")] {
            let arguments = ["id": "submit", "expected": expected, "timeout_ms": "8000"]
            for shared in [false, true] {
                let source = try EspressoEmitter(useTestCommons: shared)
                    .generate(test(arguments, platform: .android)).source
                let target = "anyOf(hasResourceEntryName(\"submit\"),withContentDescription(\"submit\"))"
                let budget = shared ? "8_000.milliseconds" : "8_000L"
                let code = compact(source)
                XCTAssertTrue(
                    code.replacingOccurrences(of: "8000", with: "8_000")
                        .contains("waitUntilDisplayed(allOf(\(target),\(state)),\(budget))"),
                    source
                )
                XCTAssertTrue(code.contains("onView(\(target)).check(matches(\(state)))"), source)
                XCTAssertTrue(source.contains("import org.hamcrest.Matchers.allOf"), source)
            }
        }
    }

    /// The wait's timeout says nothing about the node, so it is caught and the assertion fails the test.
    func testComposeWaitsForTheStateThenAssertsIt() throws {
        for (expected, assertion) in [("true", "assertIsEnabled()"), ("false", "assertIsNotEnabled()")] {
            let arguments = ["id": "submit", "expected": expected, "timeout_ms": "8000"]
            for shared in [false, true] {
                let source = try ComposeEspressoEmitter(useTestCommons: shared)
                    .generate(test(arguments, platform: .android)).source
                let check = "taggedNode(hasTestTag(\"submit\")).\(assertion)"
                let code = compact(source).replacingOccurrences(of: "8_000", with: "8000")
                XCTAssertTrue(
                    code.contains(
                        "try{composeTestRule.waitUntil(timeoutMillis=8000L){runCatching{\(check)}.isSuccess}}"
                            + "catch(expected:ComposeTimeoutException){"
                            + "//Theassertionbelowsayswhatthestatewasinstead.}\(check)"
                    ),
                    source
                )
                if !shared {
                    try CompileVerification.verifyKotlinCompiles(source)
                }
            }
        }
    }
}
