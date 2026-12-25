import AmooCore
@testable import AmooTools
import XCTest

final class TapPositionTests: XCTestCase {
    private let row = ElementInfo(id: "row", label: "Row", frame: Rect(x: 0, y: 100, width: 200, height: 40))

    private func tree(child: ViewNode) -> ViewNode {
        ViewNode(id: "app", label: "", frame: Rect(x: 0, y: 0, width: 400, height: 800), children: [
            ViewNode(id: "row", label: "Row", type: .cell, frame: row.frame, children: [child])
        ])
    }

    func testAPositionMovesTheHitPointAcrossTheFrame() throws {
        let position = try XCTUnwrap(TapPosition.parse(["position_x": "0.1", "position_y": "0.5"]))
        XCTAssertEqual(try position.applied(to: row).hitPoint, Point(x: 20, y: 120))
        XCTAssertNil(try TapPosition.parse([:]))
        for bad in [["position_x": "0.5"], ["position_x": "2", "position_y": "0"]] {
            XCTAssertThrowsError(try TapPosition.parse(bad))
        }
    }

    func testAControlUnderTheTapPointIsFound() {
        let toggle = ViewNode(
            id: "toggle", label: "", type: .switchControl, frame: Rect(x: 80, y: 105, width: 40, height: 30)
        )
        let centre = Point(x: 100, y: 120)
        XCTAssertEqual(TapHittability.nestedControl(of: row, at: centre, in: tree(child: toggle))?.id, "toggle")
        XCTAssertNil(TapHittability.nestedControl(of: row, at: Point(x: 10, y: 120), in: tree(child: toggle)))
    }

    func testTextAndAWrappingControlAreNotWarnedAbout() {
        let text = ViewNode(id: "title", label: "", type: .staticText, frame: row.frame)
        let wrapper = ViewNode(id: "row.button", label: "", type: .button, frame: row.frame)
        for child in [text, wrapper] {
            let found = TapHittability.nestedControl(of: row, at: Point(x: 100, y: 120), in: tree(child: child))
            XCTAssertNil(found)
        }
    }
}
