// swiftlint:disable multiline_arguments
import AmooCore
@testable import AmooTools
import Foundation
import XCTest

/// `find_elements` shows an element's selected state to the caller, keeps "not selected" apart from
/// "not reported", and leaves the recorded description, which feeds code generation, untouched.
final class FindElementsSelectionTests: XCTestCase {
    private static let on = ElementInfo(
        id: "day.on", label: "Monday", type: .button,
        frame: Rect(x: 0, y: 100, width: 40, height: 40), isSelected: true
    )
    private static let off = ElementInfo(
        id: "day.off", label: "Tuesday", type: .button,
        frame: Rect(x: 50, y: 100, width: 40, height: 40), isSelected: false
    )
    private static let unreported = ElementInfo(
        id: "day.unknown", label: "Wednesday", type: .button,
        frame: Rect(x: 100, y: 100, width: 40, height: 40)
    )

    private func find(_ arguments: [String: String] = [:]) async -> ToolResult {
        let executor = DriverToolExecutor(driver: CalendarDriver([Self.on, Self.off, Self.unreported]))
        return await executor.execute(toolName: "find_elements", arguments: arguments)
    }

    private func rows(_ result: ToolResult) -> [String: [String: Value]] {
        let elements = result.structuredContent?.objectValue?["elements"]?.arrayValue ?? []
        var byID: [String: [String: Value]] = [:]
        for row in elements.compactMap(\.objectValue) {
            if let id = row["id"]?.stringValue {
                byID[id] = row
            }
        }
        return byID
    }

    func testCompactRowsKeepSelectedFalseAndOmitUnreportedState() async {
        let byID = await rows(find())
        XCTAssertEqual(byID["day.on"]?["selected"], .bool(true))
        XCTAssertEqual(byID["day.off"]?["selected"], .bool(false))
        XCTAssertEqual(byID["day.unknown"]?.keys.contains("selected"), false)
    }

    func testFullRowsAgreeWithCompactRowsOnSelectedState() async {
        let byID = await rows(find(["response_mode": "full"]))
        XCTAssertEqual(byID["day.off"]?["selected"], .bool(false))
        XCTAssertEqual(byID["day.unknown"]?.keys.contains("selected"), false)
    }

    func testTextLineShowsSelectedStateOnlyWhenKnown() async {
        let lines = await find().content.split(separator: "\n").map(String.init)
        let line = { (id: String) in lines.first { $0.contains("[\(id)]") } ?? "" }
        XCTAssertTrue(line("day.on").contains(" selected"), line("day.on"))
        XCTAssertFalse(line("day.on").contains("not selected"), line("day.on"))
        XCTAssertTrue(line("day.off").contains(" not selected"), line("day.off"))
        XCTAssertFalse(line("day.unknown").contains("selected"), line("day.unknown"))
    }

    func testRecordedDescriptionNeverCarriesSelectedState() async {
        for element in [Self.on, Self.off, Self.unreported] {
            let recorded = DriverToolExecutor.describe(element, includeValue: false)
            XCTAssertFalse(recorded.contains("selected"), recorded)
        }
        let result = await find()
        let recordedContent = result.recordedContent ?? ""
        XCTAssertTrue(recordedContent.contains("[day.on]"), recordedContent)
        XCTAssertFalse(recordedContent.contains("selected"), recordedContent)
        XCTAssertEqual(
            DriverToolExecutor.describe(Self.off, includeValue: false),
            "[day.off] Tuesday hitPoint: (70,120) pts 40x40"
        )
    }
}

// swiftlint:enable multiline_arguments
