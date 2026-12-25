import AmooCore
@testable import AmooTools
import XCTest

final class ScreenChangeNoteTests: XCTestCase {
    private func screen(_ ids: [String]) -> ViewNode {
        ViewNode(id: "app", label: "", children: ids.map { ViewNode(id: $0, label: "") })
    }

    func testNewIdentifiersAreListed() throws {
        let note = try XCTUnwrap(DriverToolExecutor.screenChangeNote(
            before: screen(["list"]), now: screen(["list", "sheet.title", "sheet.close"])
        ))
        XCTAssertTrue(note.contains("sheet.title, sheet.close."), note)
    }

    func testAnUnchangedScreenSaysNothing() {
        XCTAssertNil(DriverToolExecutor.screenChangeNote(before: screen(["a", "b"]), now: screen(["a"])))
    }
}
