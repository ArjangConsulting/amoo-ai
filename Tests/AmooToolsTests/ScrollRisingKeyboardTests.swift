// swiftlint:disable multiline_arguments
import AmooCore
@testable import AmooTools
import Foundation
import XCTest

/// Right after typing, iOS reports no keyboard for a moment while it slides in. A scroll that took
/// that first answer dragged through the screen's centre, into the keys, and moved nothing.
final class ScrollRisingKeyboardTests: XCTestCase {
    /// A 440 × 956 pt screen whose keyboard (top at y 653) reads as hidden for the first
    /// `hiddenReads` visibility checks. The tile below the screen rises by each drag's travel.
    private actor RisingKeyboardDriver: PlatformDriver {
        private var hiddenReads: Int
        private var offset = 0.0
        private(set) var drags: [(from: Point, to: Point)] = []
        private(set) var centreScrolls = 0

        init(hiddenReads: Int) {
            self.hiddenReads = hiddenReads
        }

        private func tiles() -> [ElementInfo] {
            (0 ..< 4).map { index in
                ElementInfo(
                    id: index == 3 ? "grid.tile.target" : "grid.tile.\(index)",
                    label: "Tile \(index)",
                    type: .cell,
                    frame: Rect(x: 16, y: 120 + Double(index) * 322 - offset, width: 408, height: 282),
                    isVisible: true
                )
            }
        }

        func typeText(_: String) async throws {}

        func isKeyboardVisible() async throws -> Bool {
            guard hiddenReads == 0 else {
                hiddenReads -= 1
                return false
            }
            return true
        }

        func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
            try await findElements(selector, appID: nil)
        }

        func findElements(_ selector: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
            guard let id = selector.id else { return tiles() }
            return tiles().filter { $0.id == id }
        }

        func getViewHierarchy(appID _: String?) async throws -> ViewNode {
            let grid = ViewNode(
                id: "grid", label: "", type: .scrollView,
                frame: Rect(x: 0, y: 100, width: 440, height: 856),
                children: tiles().map { ViewNode(id: $0.id, label: $0.label, type: .cell, frame: $0.frame) }
            )
            let keyboard = ViewNode(
                id: "UIKeyboardLayoutStar Preview", label: "", type: .other,
                frame: Rect(x: 0, y: 653, width: 440, height: 245)
            )
            return ViewNode(
                id: "root", label: "", type: .other,
                frame: Rect(x: 0, y: 0, width: 440, height: 956),
                children: [grid, keyboard]
            )
        }

        func drag(from: Point, to: Point, duration _: Duration, holdDuration _: Duration) async throws {
            drags.append((from, to))
            offset += max(0, from.y - to.y)
        }

        func scroll(direction _: Direction, distance _: Double) async throws {
            centreScrolls += 1
        }

        func screenGeometry() async throws -> ScreenSize {
            ScreenSize(widthPoints: 440, heightPoints: 956, widthPixels: 1320, heightPixels: 2868, scale: 3)
        }

        func getScreenContext() async throws -> ScreenContext {
            ScreenContext(summary: "offset \(offset)")
        }
    }

    func testAScrollRightAfterTypingWaitsForTheKeyboardAndDragsAboveIt() async {
        let driver = RisingKeyboardDriver(hiddenReads: 2)
        let executor = DriverToolExecutor(driver: driver)
        let typed = await executor.execute(toolName: "type_text", arguments: ["text": "ti"])
        XCTAssertFalse(typed.isError, typed.content)
        let result = await executor.execute(toolName: "scroll_to_element", arguments: ["id": "grid.tile.target"])
        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(result.structuredContent?.objectValue?["above_keyboard"], .bool(true), result.content)
        let centreScrolls = await driver.centreScrolls
        XCTAssertEqual(centreScrolls, 0, "a scroll went through the screen's centre, into the keys")
        let drags = await driver.drags
        XCTAssertFalse(drags.isEmpty)
        for drag in drags {
            XCTAssertLessThan(max(drag.from.y, drag.to.y), 653, "a drag touched the keyboard: \(drag)")
        }
    }

    /// Without a text step just before, a scroll asks once and does not wait.
    func testWithoutATextStepAHiddenKeyboardIsNotWaitedFor() async {
        let driver = RisingKeyboardDriver(hiddenReads: 99)
        let started = ContinuousClock.now
        let area = await DriverToolExecutor(driver: driver).scrollArea(driver: driver, appID: nil)
        XCTAssertFalse(area.aboveKeyboard)
        XCTAssertLessThan(started.duration(to: .now), .milliseconds(200))
    }
}

// swiftlint:enable multiline_arguments
