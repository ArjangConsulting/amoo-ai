// swiftlint:disable multiline_arguments
import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A generated test class is named for what it tests plus `Test`, unless the name already ends in
/// `Test` or `Tests`.
final class TestClassNamingTests: XCTestCase {
    func testTheSuffixIsAddedOnlyWhenMissing() {
        XCTAssertEqual(TestIdentifierNaming.testClass("Search results").className, "SearchResultsTest")
        XCTAssertEqual(TestIdentifierNaming.testClass("Search results").base, "SearchResults")
        XCTAssertEqual(TestIdentifierNaming.testClass("SearchTest").className, "SearchTest")
        XCTAssertEqual(TestIdentifierNaming.testClass("SearchTest").base, "Search")
        XCTAssertEqual(TestIdentifierNaming.testClass("sign in tests").className, "SignInTests")
        XCTAssertEqual(TestIdentifierNaming.testClass("sign in tests").base, "SignIn")
        XCTAssertEqual(TestIdentifierNaming.testClass("Test").className, "TestTest")
        XCTAssertEqual(TestIdentifierNaming.testClass("Contest").className, "ContestTest")
    }

    private func test(named name: String, platform: Platform) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1, name: name, description: "", platform: platform,
            steps: [.init(id: "step-1", instruction: "Open", expected: "Shown")],
            compiledPlan: .init(
                compiler: "session-compiler", compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: "tap_element", arguments: ["id": "save"])]
            )
        )
    }

    func testEveryEmitterKeepsANameThatEndsInTest() throws {
        let ios = try XCUITestEmitter().generate(test(named: "SearchTest", platform: .ios))
        XCTAssertEqual(ios.fileName, "SearchTest.swift")
        XCTAssertTrue(ios.source.contains("class SearchTest: XCTestCase"), ios.source)
        XCTAssertTrue(ios.source.contains("func testSearch() "), ios.source)

        let espresso = try EspressoEmitter().generate(test(named: "SearchTest", platform: .android))
        XCTAssertTrue(espresso.fileName.hasPrefix("SearchTest."), espresso.fileName)
        XCTAssertFalse(espresso.source.contains("SearchTestTest"), espresso.source)

        let compose = try ComposeEspressoEmitter().generate(test(named: "SearchTest", platform: .android))
        XCTAssertTrue(compose.fileName.hasPrefix("SearchTest."), compose.fileName)
        XCTAssertTrue(compose.source.contains("fun testSearch()"), compose.source)
    }
}

// swiftlint:enable multiline_arguments
