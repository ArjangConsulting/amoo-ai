import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// The registry's names are the names of the helpers the emitter pastes.
final class XCUITestWaitTests: XCTestCase {
    func testEveryWaitIsCalledAndPasted() throws {
        let steps: [(String, [String: String])] = [
            ("wait_for_element", ["id": "home.title"]),
            ("tap_element", ["id": "home.menu"]),
            ("assert_visible", ["id": "menu.title"]),
            ("assert_selected", ["id": "menu.first", "expected": "true"]),
            ("assert_enabled", ["id": "menu.second", "expected": "false"]),
            ("assert_selected_count", ["parent_id": "menu", "expected": "1"]),
            ("assert_not_visible", ["id": "spinner"])
        ]
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Menu",
            description: "",
            platform: .ios,
            steps: [],
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: steps.enumerated().map {
                    .init(id: "op-\($0.offset)", tool: $0.element.0, arguments: $0.element.1)
                }
            )
        )
        let source = try XCUITestEmitter().generate(test).source
        for wait in XCUITestWait.allCases {
            XCTAssertTrue(source.contains("        \(wait.callPrefix)"), "\(wait) is not called:\n\(source)")
            XCTAssertTrue(source.contains("func \(wait.callPrefix)"), "\(wait) is not pasted:\n\(source)")
        }
    }
}
