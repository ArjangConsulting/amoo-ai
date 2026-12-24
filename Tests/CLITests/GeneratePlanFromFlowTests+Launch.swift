import Foundation
import StudioProtocol
import XCTest

/// How a flow's launches and terminates of the app under test compile.
extension GeneratePlanFromFlowTests {
    /// The first launch configures the test; a later one that only drops the reset key is a
    /// relaunch that keeps state, as a flow that checks a setting survives a relaunch needs.
    func testASecondLaunchWithoutTheResetKeyCompilesToARelaunch() throws {
        let test = try plan(from: """
        {
          "platform": "ios",
          "steps": [
            { "tool": "device_launch_app",
              "arguments": { "app_id": "com.example.app", "environment": "AUTOMATED=1,RESET_STATE=1" } },
            { "tool": "tap_element", "arguments": { "id": "layout.horizontal" } },
            { "tool": "device_launch_app",
              "arguments": { "app_id": "com.example.app", "environment": "AUTOMATED=1" } },
            { "tool": "assert_selected", "arguments": { "id": "layout.horizontal", "expected": "true" } }
          ]
        }
        """)
        let operations = try XCTUnwrap(test.compiledPlan?.toolOperations)
        XCTAssertEqual(operations.map(\.tool), ["tap_element", "relaunch_application", "assert_selected"])
        XCTAssertEqual(operations[1].arguments["without_environment"], "RESET_STATE")
        XCTAssertEqual(test.requirements?.launchEnvironment, ["AUTOMATED": "1", "RESET_STATE": "1"])
    }

    /// A later launch with other launch arguments, here switching the app's language, relaunches
    /// with that configuration instead of being excluded.
    func testASecondLaunchWithOtherArgumentsRelaunchesWithThem() throws {
        let test = try plan(from: """
        {
          "platform": "ios",
          "steps": [
            { "tool": "device_launch_app",
              "arguments": { "app_id": "com.example.app", "launch_args": "-AppleLanguages,(en)" } },
            { "tool": "assert_visible", "arguments": { "id": "home.title" } },
            { "tool": "device_launch_app",
              "arguments": { "app_id": "com.example.app", "launch_args": "-AppleLanguages,(ar)" } },
            { "tool": "assert_visible", "arguments": { "id": "home.title" } }
          ]
        }
        """)
        let compiled = try XCTUnwrap(test.compiledPlan)
        let operations = try XCTUnwrap(compiled.toolOperations)
        XCTAssertEqual(operations.map(\.tool), ["assert_visible", "relaunch_application", "assert_visible"])
        XCTAssertEqual(RelaunchConfiguration(of: operations[1])?.arguments, ["-AppleLanguages", "(ar)"])
        XCTAssertTrue(compiled.excludedWarnings.isEmpty, "\(compiled.excludedWarnings)")
    }

    /// Terminating the app before its first launch forces a cold start when the flow runs. A
    /// generated test always launches fresh, so that terminate compiles to nothing; terminating any
    /// other app stays excluded for review.
    func testATerminateBeforeTheFirstLaunchOfTheSameAppCompilesToNothing() throws {
        let test = try plan(from: """
        {
          "platform": "ios",
          "steps": [
            { "tool": "device_terminate_app", "arguments": { "app_id": "com.example.app" } },
            { "tool": "moq.mark", "arguments": { "label": "cold" } },
            { "tool": "device_launch_app",
              "arguments": { "app_id": "com.example.app", "environment": "AUTOMATED=1" } },
            { "tool": "assert_visible", "arguments": { "id": "home.title" } }
          ]
        }
        """)
        let compiled = try XCTUnwrap(test.compiledPlan)
        XCTAssertEqual(compiled.toolOperations?.map(\.tool), ["moq.mark", "assert_visible"])
        XCTAssertTrue(compiled.excludedWarnings.isEmpty, "\(compiled.excludedWarnings)")
        XCTAssertEqual(test.requirements?.launchEnvironment, ["AUTOMATED": "1"])

        let other = try plan(from: """
        {
          "platform": "android",
          "steps": [
            { "tool": "device_terminate_app", "arguments": { "app_id": "com.example.other" } },
            { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
            { "tool": "assert_visible", "arguments": { "id": "home.title" } }
          ]
        }
        """)
        XCTAssertEqual(other.compiledPlan?.excludedWarnings.map(\.toolName), ["device_terminate_app"])
    }
}
