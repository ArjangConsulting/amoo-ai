import AmooCore
@testable import AmooTools
import Foundation
import XCTest

/// `scroll_to_element` resolves its target as a tap does: several matches are an error unless the
/// step picks one with `first` or `index`, so the generated test, which checks for one match, finds
/// what the flow found.
final class ScrollToElementPickTests: XCTestCase {
    private actor RepeatedLabelDriver: PlatformDriver {
        func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
            try await findElements(selector, appID: nil)
        }

        func findElements(_: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
            (0 ..< 3).map { row in
                ElementInfo(
                    id: "row.\(row)",
                    label: "Results",
                    type: .cell,
                    frame: Rect(x: 0, y: Double(100 + row * 60), width: 300, height: 40),
                    isVisible: true
                )
            }
        }

        func scroll(direction _: Direction, distance _: Double) async throws {}

        func getScreenContext() async throws -> ScreenContext {
            ScreenContext(summary: "results")
        }
    }

    func testAnAmbiguousLabelIsRefusedWithItsCandidates() async {
        let result = await DriverToolExecutor(driver: RepeatedLabelDriver()).execute(
            toolName: "scroll_to_element",
            arguments: ["label": "Results", "direction": "up"]
        )
        XCTAssertTrue(result.isError, result.content)
        XCTAssertTrue(result.content.contains("matched 3 elements"), result.content)
        XCTAssertTrue(result.content.contains("id=row.1"), result.content)
    }

    func testFirstOrIndexPicksTheMatch() async {
        let first = await DriverToolExecutor(driver: RepeatedLabelDriver()).execute(
            toolName: "scroll_to_element",
            arguments: ["label": "Results", "first": "true"]
        )
        XCTAssertFalse(first.isError, first.content)
        XCTAssertTrue(first.content.contains("row.0"), first.content)

        let second = await DriverToolExecutor(driver: RepeatedLabelDriver()).execute(
            toolName: "scroll_to_element",
            arguments: ["label": "Results", "index": "1"]
        )
        XCTAssertFalse(second.isError, second.content)
        XCTAssertTrue(second.content.contains("row.1"), second.content)
    }
}
