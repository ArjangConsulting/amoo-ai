import AmooCore
@testable import AmooTools
import XCTest

final class LaunchArgumentWarningTests: XCTestCase {
    func testAFlagAndValueJoinedByASpaceAreWarnedAbout() {
        for argument in ["-keyA x -keyB NO", "-keyB NO", "--mode fast"] {
            XCTAssertEqual(DriverToolExecutor.launchArgumentWarnings([argument]).count, 1, argument)
        }
    }

    func testSeparateArgumentsAndValuesWithSpacesAreNot() {
        let arguments = ["-keyA", "x", "plain words", "-title=Hello world", ""]
        XCTAssertEqual(DriverToolExecutor.launchArgumentWarnings(arguments), [])
    }

    func testTheWarningReachesTheLaunchResult() async {
        let result = await DriverToolExecutor(driver: MockDriver()).execute(
            toolName: "device_launch_app", arguments: ["app_id": "com.example.app", "launch_args": "-keyB NO"]
        )
        XCTAssertTrue(result.content.contains("a space does not separate"), result.content)
        XCTAssertNotNil(result.structuredContent?.objectValue?["warnings"])
    }
}
