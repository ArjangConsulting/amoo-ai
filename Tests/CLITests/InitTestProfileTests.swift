@testable import CLI
import Foundation
import StudioProtocol
import TestCommons
import XCTest

final class InitTestProfileTests: XCTestCase {
    func testDiscoversHarnessAndWritesOnlyMarkdownWithoutReplacingReviewedProfile() throws {
        let scratch = try makeScratchDirectory()
        let source = scratch.url.appendingPathComponent("AppUITests.swift")
        try """
        import XCTest
        import AppUIIdentifiers
        class AppUITestCase: XCTestCase {
            var app: XCUIApplication!
            func setUp() { app.launch() }
            func makeApplication() -> XCUIApplication { XCUIApplication() }
            func waitForExistence(_ element: XCUIElement, timeout: TimeInterval = UITestConstants.timeout) {}
        }
        class TaskTests: AppUITestCase {}
        enum AppUIAutomationID {
            enum Tab {
                static let tasks = "tasks"
            }
        }

        """.write(to: source, atomically: true, encoding: .utf8)
        try saveInitTestProfile(at: scratch.url)
        let profile = scratch.url.appendingPathComponent("amoo.md")
        let context = try RepositoryTestProfile.load(profile)
        XCTAssertEqual(context.targetPlatform, .ios)
        XCTAssertNil(try RepositoryTestProfile.discover(from: scratch.url, platform: .android))
        XCTAssertEqual(context.baseClass, "AppUITestCase")
        XCTAssertTrue(context.harnessOwnsApp)
        XCTAssertTrue(context.harnessLaunchesApp)
        XCTAssertEqual(context.imports, ["AppUIIdentifiers"])
        XCTAssertEqual(context.timeoutExpressions["default"], "UITestConstants.timeout")
        XCTAssertEqual(context.waitBindings["waitForExistence"], "waitForExistence({{element}})")
        XCTAssertEqual(context.selectorExpressions["tasks"], "AppUIAutomationID.Tab.tasks")
        XCTAssertEqual(
            try Set(FileManager.default.contentsOfDirectory(atPath: scratch.url.path)),
            ["AppUITests.swift", "amoo.md"]
        )
        try "Reviewed profile".write(to: profile, atomically: true, encoding: .utf8)
        try saveInitTestProfile(at: scratch.url)
        XCTAssertEqual(try String(contentsOf: profile, encoding: .utf8), "Reviewed profile")
    }

    func testNearestProfileIsLoadedAndMalformedProfileIsRejected() throws {
        let scratch = try makeScratchDirectory()
        let child = scratch.url.appendingPathComponent("artifacts")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let profile = scratch.url.appendingPathComponent("amoo.md")
        try """
        # Integration
        ```amoo-context
        {"baseClass":"AppUITestCase","harnessOwnsApp":true}
        ```
        """.write(to: profile, atomically: true, encoding: .utf8)
        XCTAssertEqual(try RepositoryTestProfile.discover(from: child)?.baseClass, "AppUITestCase")
        // Prose-only guidance is a valid amoo.md: it contributes no context, and naming it still fails.
        try "No bindings".write(to: profile, atomically: true, encoding: .utf8)
        XCTAssertNil(try RepositoryTestProfile.discover(from: child))
        XCTAssertThrowsError(try RepositoryTestProfile.load(profile))
        try "```amoo-context\n{\"baseClass\":".write(to: profile, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try RepositoryTestProfile.discover(from: child))
    }
}
