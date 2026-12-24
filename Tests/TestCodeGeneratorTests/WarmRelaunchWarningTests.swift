import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// An Android relaunch keeps the app's process, so `amoo generate test` names it and the extension
/// checks after it.
final class WarmRelaunchWarningTests: XCTestCase {
    private func test(_ tools: [StudioToolOperation], platform: Platform = .android) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Profile Reload",
            description: "",
            platform: platform,
            steps: [],
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: tools)
        )
    }

    private func operation(_ index: Int, _ tool: String, _ arguments: [String: String] = [:]) -> StudioToolOperation {
        StudioToolOperation(id: "s\(index)", tool: tool, arguments: arguments)
    }

    private var steps: [StudioToolOperation] {
        [
            operation(0, "tap_element", ["id": "login.submit"]),
            operation(1, "example.mark"),
            operation(2, "relaunch_application"),
            operation(3, StudioExtensionCode.operationTool, [
                StudioExtensionCode.codeArgument: "assertRequest()",
                StudioExtensionCode.stepArgument: "example.assert_request"
            ]),
            operation(4, "assert_visible", ["id": "profile.name"])
        ]
    }

    func testAnAndroidRelaunchNamesItselfAndTheExtensionChecksAfterIt() throws {
        let warning = try XCTUnwrap(WarmRelaunchWarning.warning(for: test(steps)))
        XCTAssertTrue(warning.contains("relaunch at step 3"), warning)
        XCTAssertTrue(warning.contains("keeps the app's process"), warning)
        XCTAssertTrue(warning.contains("step 4 example.assert_request"), warning)
        XCTAssertFalse(warning.contains("example.mark"), warning)
        XCTAssertFalse(warning.contains("step 5"), warning)
    }

    func testARelaunchWithNoExtensionCheckAfterItIsStillNamed() throws {
        let warning = try XCTUnwrap(WarmRelaunchWarning.warning(for: test([
            operation(0, "relaunch_application"),
            operation(1, "assert_visible", ["id": "home"])
        ])))
        XCTAssertTrue(warning.contains("relaunch at step 1"), warning)
        XCTAssertTrue(warning.contains("Check the steps after it."), warning)
    }

    func testEachRelaunchHasItsOwnWarningWithTheChecksBeforeTheNext() throws {
        let warnings = try XCTUnwrap(WarmRelaunchWarning.warning(for: test([
            operation(0, "relaunch_application"),
            operation(1, "example.assert_request"),
            operation(2, "relaunch_application"),
            operation(3, "example.assert_event")
        ]))).split(separator: "\n").map(String.init)
        XCTAssertEqual(warnings.count, 2, "\(warnings)")
        XCTAssertTrue(warnings[0].contains("relaunch at step 1 recreates"), warnings[0])
        XCTAssertTrue(warnings[0].hasSuffix("after it: step 2 example.assert_request."), warnings[0])
        XCTAssertTrue(warnings[1].contains("relaunch at step 3 recreates"), warnings[1])
        XCTAssertTrue(warnings[1].hasSuffix("after it: step 4 example.assert_event."), warnings[1])
    }

    /// A relaunch the author accepted is not named, but it still ends the range of the one before it.
    func testAnAcknowledgedRelaunchIsSkippedAndStillEndsThePreviousRange() throws {
        let acknowledged = ["warm_relaunch_ok": "true"]
        let warning = try XCTUnwrap(WarmRelaunchWarning.warning(for: test([
            operation(0, "relaunch_application"),
            operation(1, "example.assert_request"),
            operation(2, "relaunch_application", acknowledged),
            operation(3, "example.assert_event")
        ])))
        XCTAssertTrue(warning.contains("relaunch at step 1 recreates"), warning)
        XCTAssertTrue(warning.hasSuffix("after it: step 2 example.assert_request."), warning)
        XCTAssertFalse(warning.contains("step 3"), warning)
        XCTAssertNil(WarmRelaunchWarning.warning(for: test([operation(0, "relaunch_application", acknowledged)])))
    }

    func testIOSAndTestsWithoutARelaunchRaiseNoWarning() {
        XCTAssertNil(WarmRelaunchWarning.warning(for: test(steps, platform: .ios)))
        XCTAssertNil(WarmRelaunchWarning.warning(for: test([operation(0, "tap_element", ["id": "a"])])))
    }
}
