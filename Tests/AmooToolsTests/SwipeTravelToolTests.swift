import AmooCore
@testable import AmooTools
import XCTest

/// A `swipe_in_direction` step's own `distance` and `duration_ms` reach the companion, so the live
/// swipe is the one its generated test replays; what the step leaves out goes as 0, so the
/// companion keeps the toolkit's own swipe there, as the generated test does.
final class SwipeTravelToolTests: XCTestCase {
    private func travel(_ arguments: [String: String], geometry: ElementGeometry? = nil) async -> [String] {
        let driver = MockDriver()
        if let geometry {
            await driver.setGeometry(geometry)
        }
        let result = await ToolCatalog(executor: DriverToolExecutor(driver: driver))
            .execute(toolName: "swipe_in_direction", arguments: arguments)
        XCTAssertFalse(result.isError, result.content)
        return await driver.swipeTravel
    }

    func testARecordedTravelReachesTheCompanionInPointsOnIOS() async {
        let sent = await travel(
            ["direction": "down", "distance": "400", "duration_ms": "800"],
            geometry: ElementGeometry(unit: "points", framesPerUnit: 1)
        )
        XCTAssertEqual(sent, ["400.0/800"])
    }

    func testARecordedDistanceReachesTheCompanionInPixelsOnAndroid() async {
        let sent = await travel(
            ["direction": "up", "element_id": "list", "distance": "250", "duration_ms": "1500"],
            geometry: ElementGeometry(unit: "dp", framesPerUnit: 2.625)
        )
        XCTAssertEqual(sent, ["656.25/1500"])
    }

    func testTheResultSaysWhatRan() async throws {
        let catalog = ToolCatalog(executor: DriverToolExecutor(driver: MockDriver(), defaultPlatform: .ios))
        let toolkit = await catalog.execute(toolName: "swipe_in_direction", arguments: ["direction": "down"])
        XCTAssertTrue(toolkit.content.contains("XCUITest's own swipe"), toolkit.content)
        XCTAssertFalse(toolkit.content.contains("300"), toolkit.content)
        XCTAssertNil(toolkit.structuredContent?.objectValue?["distance"])
        let timed = await catalog.execute(
            toolName: "swipe_in_direction", arguments: ["direction": "down", "distance": "400"]
        )
        XCTAssertTrue(timed.content.contains("by 400.0 pts over 400 ms"), timed.content)
        let fields = try XCTUnwrap(timed.structuredContent?.objectValue)
        XCTAssertEqual(fields["distance"], .double(400))
        XCTAssertEqual(fields["duration_ms"], .int(400))
    }

    func testWhatTheStepLeavesOutGoesAsZero() async {
        let geometry = ElementGeometry(unit: "dp", framesPerUnit: 2.625)
        let none = await travel(["direction": "left"], geometry: geometry)
        XCTAssertEqual(none, ["0.0/0"])
        let durationOnly = await travel(["direction": "left", "duration_ms": "900"], geometry: geometry)
        XCTAssertEqual(durationOnly, ["0.0/900"])
    }
}
