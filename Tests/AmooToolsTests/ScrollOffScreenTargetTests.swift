import AmooCore
@testable import AmooTools
import Foundation
import XCTest

/// A match whose frame lies wholly past the screen's edge is off screen, whatever its visible flag
/// says: it is scrolled to, and a scroll that never reaches it fails as `not_reached`.
final class ScrollOffScreenTargetTests: XCTestCase {
    /// A grid whose target tile sits below a 440 × 956 pt screen while the platform calls it visible.
    /// Each scroll lifts the content by `step` points; a `step` of 0 is a list that will not move.
    private actor GridDriver: PlatformDriver {
        private let step: Double
        private var offset = 0.0
        private(set) var scrolls = 0

        init(step: Double) {
            self.step = step
        }

        private func tiles() -> [ElementInfo] {
            (0 ..< 4).map { index in
                ElementInfo(
                    id: index == 3 ? "grid.tile.target" : "grid.tile.\(index)",
                    label: "Tile \(index)",
                    type: .cell,
                    frame: Rect(x: 16, y: 174 + Double(index) * 322 - offset, width: 408, height: 282),
                    isVisible: true
                )
            }
        }

        func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
            try await findElements(selector, appID: nil)
        }

        func findElements(_ selector: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
            guard let id = selector.id else { return tiles() }
            return tiles().filter { $0.id == id }
        }

        func scroll(direction _: Direction, distance _: Double) async throws {
            scrolls += 1
            offset += step
        }

        func screenGeometry() async throws -> ScreenSize {
            ScreenSize(widthPoints: 440, heightPoints: 956, widthPixels: 1320, heightPixels: 2868, scale: 3)
        }

        func getScreenContext() async throws -> ScreenContext {
            ScreenContext(summary: "offset \(offset)")
        }
    }

    func testATargetPastTheScreenEdgeIsScrolledToAndTheMoveIsReported() async {
        let driver = GridDriver(step: 400)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "scroll_to_element", arguments: ["id": "grid.tile.target"]
        )
        XCTAssertFalse(result.isError, result.content)
        let scrolls = await driver.scrolls
        XCTAssertGreaterThan(scrolls, 0, "a tile below the screen was taken as on screen")
        let moved = result.structuredContent?.objectValue?["content_moved"]?.doubleValue ?? 0
        XCTAssertGreaterThan(moved, 0, result.content)
    }

    func testATargetPastTheScreenEdgeThatNeverComesOnScreenFailsNotReached() async {
        let driver = GridDriver(step: 0)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "scroll_to_element", arguments: ["id": "grid.tile.target", "max_attempts": "3"]
        )
        XCTAssertTrue(result.isError, result.content)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["code"]?.stringValue, "not_reached", result.content)
        XCTAssertEqual(fields?["frame"]?.objectValue?["y"]?.doubleValue, 1140, result.content)
        XCTAssertEqual(fields?["screen"]?.objectValue?["height"]?.doubleValue, 956, result.content)
        XCTAssertEqual(fields?["content_moved"]?.doubleValue, 0, result.content)
    }
}
