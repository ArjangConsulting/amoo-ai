import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A `swipe_in_direction` that records `distance`, `duration_ms` or a start point replays them,
/// from the element's centre else the screen's, or is refused naming the argument; it never
/// becomes a plain `swipeUp()` that travels and lasts as the toolkit likes.
final class SwipeGeometryCodegenTests: XCTestCase {
    private func test(_ operations: [StudioToolOperation], platform: Platform) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Swipes",
            description: "",
            platform: platform,
            steps: [],
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
        )
    }

    private func swipe(_ arguments: [String: String]) -> StudioToolOperation {
        StudioToolOperation(id: "step-0", tool: "swipe_in_direction", arguments: arguments)
    }

    func testXCUITestReplaysTheRecordedTravelAndDurationFromTheElementOrTheScreen() throws {
        let source = try XCUITestEmitter().generate(test([
            swipe(["direction": "up", "element_id": "list", "distance": "250", "duration_ms": "1500"]),
            swipe(["direction": "left", "duration_ms": "800"]),
            swipe(["direction": "down", "from_x": "40", "from_y": "300", "distance": "120.5"])
        ], platform: .ios)).source
        XCTAssertTrue(source.contains(
            "swipe(from: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),"
                + " by: CGVector(dx: 0, dy: -250), milliseconds: 1500)"
        ), source)
        XCTAssertTrue(source.contains(
            "swipe(from: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),"
                + " by: CGVector(dx: -300, dy: 0), milliseconds: 800)"
        ), source)
        XCTAssertTrue(source.contains(
            ".withOffset(CGVector(dx: 40, dy: 300)), by: CGVector(dx: 0, dy: 120.5), milliseconds: 400)"
        ), source)
        XCTAssertTrue(source.contains("func swipe(from start: XCUICoordinate"), source)
        XCTAssertFalse(source.contains("swipeUp()"), source)
        try CompileVerification.verifySwiftCompiles(source)
    }

    func testASwipeWithoutGeometryKeepsTheToolkitSwipe() throws {
        let operations = [swipe(["direction": "left", "element_id": "card"])]
        let ios = try XCUITestEmitter().generate(test(operations, platform: .ios)).source
        XCTAssertTrue(ios.contains("card.swipeLeft()"), ios)
        XCTAssertFalse(ios.contains("func swipe(from"), ios)
        let espresso = try EspressoEmitter().generate(test(operations, platform: .android)).source
        XCTAssertTrue(espresso.contains("perform(swipeLeft())"), espresso)
        XCTAssertFalse(espresso.contains("fun swipeBy("), espresso)
        let compose = try ComposeEspressoEmitter().generate(test(operations, platform: .android)).source
        XCTAssertTrue(compose.contains("performTouchInput { swipeLeft() }"), compose)
    }

    func testKotlinReplaysTheRecordedTravelInDpAndItsDuration() throws {
        let operations = [swipe(["direction": "up", "element_id": "list", "distance": "250", "duration_ms": "1500"])]
        let espresso = try EspressoEmitter().generate(test(operations, platform: .android)).source
        XCTAssertTrue(espresso.contains("perform(swipeBy(0f, -250f, 1500L))"), espresso)
        let compose = try ComposeEspressoEmitter().generate(test(operations, platform: .android)).source
        XCTAssertTrue(compose.contains(
            "swipe(start = center, end = center + Offset(0.dp.toPx(), -250.dp.toPx()), durationMillis = 1500L)"
        ), compose)
    }

    func testAFractionSwipeTravelsThatShareOfTheElementOnEveryToolkit() throws {
        let operations = [
            swipe(["direction": "down", "element_id": "feed", "distance_fraction": "0.7"]),
            swipe(["direction": "left", "element_id": "feed", "distance_fraction": "0.5", "duration_ms": "900"])
        ]
        let ios = try XCUITestEmitter().generate(test(operations, platform: .ios)).source
        XCTAssertTrue(ios.contains(
            ".coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)), by: CGVector(dx: 0, dy: feed"
        ), ios)
        XCTAssertTrue(ios.contains(".frame.height * 0.7), milliseconds: 400)"), ios)
        XCTAssertTrue(
            ios.contains(".coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)), by: CGVector(dx: -feed"),
            ios
        )
        XCTAssertTrue(ios.contains(".frame.width * 0.5, dy: 0), milliseconds: 900)"), ios)
        try CompileVerification.verifySwiftCompiles(ios)
        let espresso = try EspressoEmitter().generate(test(operations, platform: .android)).source
        XCTAssertTrue(espresso.contains("perform(swipeAcross(0.5f, 0.15f, 0.5f, 0.85f, 400L))"), espresso)
        XCTAssertTrue(espresso.contains("perform(swipeAcross(0.75f, 0.5f, 0.25f, 0.5f, 900L))"), espresso)
        XCTAssertFalse(espresso.contains("fun swipeBy("), espresso)
        try CompileVerification.verifyKotlinCompiles(espresso)
        let compose = try ComposeEspressoEmitter().generate(test(operations, platform: .android)).source
        XCTAssertTrue(compose.contains(
            "swipe(start = percentOffset(0.5f, 0.15f), end = percentOffset(0.5f, 0.85f), durationMillis = 400L)"
        ), compose)
        XCTAssertFalse(compose.contains("import androidx.compose.ui.geometry.Offset"), compose)
        XCTAssertFalse(compose.contains("import androidx.compose.ui.unit.dp"), compose)
        try CompileVerification.verifyKotlinCompiles(compose)
    }

    func testAFractionNeedsAnElementAndNoOtherTravel() {
        let cases: [([String: String], String)] = [
            (["direction": "down", "distance_fraction": "0.5"], "element_id"),
            (["direction": "down", "element_id": "feed", "distance_fraction": "0.5", "distance": "300"], "distance"),
            (["direction": "down", "element_id": "feed", "distance_fraction": "1.5"], "distance_fraction"),
            (["direction": "down", "element_id": "feed", "distance_fraction": "0"], "distance_fraction")
        ]
        for (arguments, argument) in cases {
            for (emitter, platform) in [
                (XCUITestEmitter() as any StudioCodeEmitting, Platform.ios),
                (EspressoEmitter(), .android),
                (ComposeEspressoEmitter(), .android)
            ] {
                XCTAssertThrowsError(try emitter.generate(test([swipe(arguments)], platform: platform))) { error in
                    XCTAssertTrue("\(error)".contains(argument), "\(arguments): \(error)")
                }
            }
        }
    }

    func testAnArgumentAToolkitCannotHonourIsRefusedByName() {
        let point = [swipe(["direction": "up", "from_x": "40", "from_y": "300"])]
        for emitter in [EspressoEmitter() as any StudioCodeEmitting, ComposeEspressoEmitter()] {
            XCTAssertThrowsError(try emitter.generate(test(point, platform: .android))) { error in
                XCTAssertTrue("\(error)".contains("from_x"), "\(error)")
            }
        }
        let cases: [([String: String], String)] = [
            (["direction": "up", "distance": "far"], "distance"),
            (["direction": "up", "duration_ms": "0"], "duration_ms"),
            (["direction": "up", "duration_ms": "1.5"], "duration_ms"),
            (["direction": "up", "from_x": "40"], "from_y"),
            (["distance": "100"], "direction")
        ]
        for (arguments, argument) in cases {
            XCTAssertThrowsError(try XCUITestEmitter().generate(test([swipe(arguments)], platform: .ios))) { error in
                XCTAssertTrue("\(error)".contains(argument), "\(arguments): \(error)")
            }
        }
    }
}
