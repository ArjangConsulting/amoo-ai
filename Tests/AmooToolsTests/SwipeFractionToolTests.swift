import AmooCore
@testable import AmooTools
import XCTest

/// A `swipe_in_direction` with `distance_fraction` travels that share of the element's height or
/// width, centred on the element, so the same step travels the same share on any screen.
final class SwipeFractionToolTests: XCTestCase {
    private static let list = ElementInfo(
        id: "feed", label: "Feed", type: .other, frame: Rect(x: 0, y: 100, width: 400, height: 600)
    )

    private func run(
        _ arguments: [String: String],
        element: ElementInfo = list
    ) async -> (result: ToolResult, swipes: [(from: Point, to: Point)]) {
        let driver = DuplicateElementsDriver([element])
        let result = await ToolCatalog(executor: DriverToolExecutor(driver: driver))
            .execute(toolName: "swipe_in_direction", arguments: arguments)
        return await (result, driver.swipes)
    }

    func testAFractionOfTheHeightRunsCentredOnTheElement() async throws {
        let (result, swipes) = await run(["direction": "down", "element_id": "feed", "distance_fraction": "0.7"])
        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(swipes.count, 1)
        XCTAssertEqual(swipes.first?.from, Point(x: 200, y: 190))
        XCTAssertEqual(swipes.first?.to, Point(x: 200, y: 610))
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["distance"], .double(420))
        XCTAssertEqual(fields["unit"], .string("points"))
        XCTAssertEqual(fields["duration_ms"], .int(400))
        XCTAssertEqual(fields["distance_fraction"], .double(0.7))
    }

    /// Android frames are pixels; the result reports the travel in dp, as `distance` takes it, rounded.
    func testTheTravelIsReportedInTheUnitDistanceTakes() async throws {
        let driver = DuplicateElementsDriver([Self.list])
        await driver.setGeometry(ElementGeometry(unit: "dp", framesPerUnit: 2.625))
        let result = await ToolCatalog(executor: DriverToolExecutor(driver: driver)).execute(
            toolName: "swipe_in_direction",
            arguments: ["direction": "down", "element_id": "feed", "distance_fraction": "0.7"]
        )
        XCTAssertFalse(result.isError, result.content)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["distance"], .double(160))
        XCTAssertEqual(fields["unit"], .string("dp"))
        XCTAssertTrue(result.content.contains("(160.0 dp)"), result.content)
        let swipes = await driver.swipes
        XCTAssertEqual(swipes.first?.to, Point(x: 200, y: 610), "the swipe itself stays in frame units")
    }

    func testLeftAndUpRunTheOtherWayAcrossTheWidthAndHeight() async {
        let left = await run(["direction": "left", "element_id": "feed", "distance_fraction": "0.5"])
        XCTAssertEqual(left.swipes.first?.from, Point(x: 300, y: 400))
        XCTAssertEqual(left.swipes.first?.to, Point(x: 100, y: 400))
        let up = await run(["direction": "up", "element_label": "Feed", "distance_fraction": "1"])
        XCTAssertEqual(up.swipes.first?.from, Point(x: 200, y: 700))
        XCTAssertEqual(up.swipes.first?.to, Point(x: 200, y: 100))
    }

    func testAFractionIsRefusedWithoutAnElementOrBesideADistance() async {
        for arguments in [
            ["direction": "down", "distance_fraction": "0.5"],
            ["direction": "down", "element_id": "feed", "distance_fraction": "0.5", "distance": "300"],
            ["direction": "down", "element_id": "feed", "distance_fraction": "1.5"],
            ["direction": "down", "element_id": "feed", "distance_fraction": "0"]
        ] {
            let (result, swipes) = await run(arguments)
            XCTAssertTrue(result.isError, "\(arguments)")
            XCTAssertTrue(swipes.isEmpty, "\(arguments)")
        }
    }

    func testAShareTooShortToBeASwipeIsRefused() async {
        let strip = ElementInfo(id: "strip", label: "", type: .other, frame: Rect(x: 0, y: 0, width: 300, height: 12))
        let (result, swipes) = await run(
            ["direction": "down", "element_id": "strip", "distance_fraction": "0.5"], element: strip
        )
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.contains("under the 10-point minimum"), result.content)
        XCTAssertTrue(swipes.isEmpty)
    }

    // MARK: - a start under a bar

    private static let window = Rect(x: 0, y: 0, width: 400, height: 800)
    /// A scroll view whose frame runs under the navigation bar and the tab bar, as a SwiftUI list's does.
    private static let fullList = ElementInfo(id: "feed", label: "", type: .scrollView, frame: window)

    private func screen(bars: [ViewNode]) -> ViewNode {
        let list = ViewNode(id: "feed", label: "", type: .scrollView, frame: Self.window)
        return ViewNode(id: "root", type: .other, frame: Self.window, children: bars + [list])
    }

    private func runOver(
        _ bars: [ViewNode],
        _ arguments: [String: String]
    ) async -> (result: ToolResult, swipes: [(from: Point, to: Point)]) {
        let driver = DuplicateElementsDriver([Self.fullList])
        await driver.setHierarchy(screen(bars: bars))
        let result = await ToolCatalog(executor: DriverToolExecutor(driver: driver))
            .execute(toolName: "swipe_in_direction", arguments: arguments)
        return await (result, driver.swipes)
    }

    private static let navigationBar = ViewNode(
        id: "", label: "Inbox", type: .navigationBar, frame: Rect(x: 0, y: 0, width: 400, height: 150)
    )

    /// The bar comes before the list in the tree, as SwiftUI lists it, and is still drawn over it.
    func testAStartUnderTheNavigationBarIsRefusedWithAFractionThatClearsIt() async throws {
        let (result, swipes) = await runOver(
            [Self.navigationBar], ["direction": "down", "element_id": "feed", "distance_fraction": "0.7"]
        )
        XCTAssertTrue(result.isError, result.content)
        XCTAssertTrue(swipes.isEmpty, "nothing is sent")
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["failure_kind"], .string("start_covered"))
        XCTAssertEqual(fields["dispatch_status"], .string("not_dispatched"))
        XCTAssertEqual(fields["suggested_distance_fraction"], .double(0.6))
        XCTAssertTrue(result.content.contains("(200, 120), under navigationBar 'Inbox'"), result.content)
        XCTAssertTrue(result.content.contains("0.6 or less"), result.content)
    }

    /// Above the navigation bar is the status bar, which is not in the app's tree; a swipe down from
    /// there opens Notification Center.
    func testAStartAboveTheNavigationBarIsRefusedToo() async {
        let bar = ViewNode(
            id: "",
            label: "Inbox",
            type: .navigationBar,
            frame: Rect(x: 0, y: 60, width: 400, height: 90)
        )
        let (result, swipes) = await runOver(
            [bar],
            ["direction": "down", "element_id": "feed", "distance_fraction": "0.95"]
        )
        XCTAssertTrue(result.isError, result.content)
        XCTAssertTrue(swipes.isEmpty)
        XCTAssertTrue(result.content.contains("(200, 20), above navigationBar 'Inbox'"), result.content)
        XCTAssertEqual(result.structuredContent?.objectValue?["suggested_distance_fraction"], .double(0.6))
    }

    func testAStartClearOfTheBarSwipes() async {
        let (result, swipes) = await runOver(
            [Self.navigationBar], ["direction": "down", "element_id": "feed", "distance_fraction": "0.5"]
        )
        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(swipes.first?.from, Point(x: 200, y: 200))
    }

    func testAnUpSwipeStartingOnTheTabBarIsRefused() async {
        let tabBar = ViewNode(
            id: "",
            label: "Tab Bar",
            type: .tabBar,
            frame: Rect(x: 0, y: 720, width: 400, height: 80)
        )
        let (result, swipes) = await runOver(
            [tabBar], ["direction": "up", "element_id": "feed", "distance_fraction": "0.9"]
        )
        XCTAssertTrue(result.isError, result.content)
        XCTAssertTrue(swipes.isEmpty)
        XCTAssertEqual(result.structuredContent?.objectValue?["suggested_distance_fraction"], .double(0.8))
    }
}
