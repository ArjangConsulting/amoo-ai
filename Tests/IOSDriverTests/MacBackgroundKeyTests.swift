#if os(macOS)
import AmooCore
import ApplicationServices
@testable import IOSDriver
import XCTest

/// The rules that keep background input from doing a step twice or leaving old text behind.
final class MacBackgroundKeyTests: XCTestCase {
    /// Only a press that surely never reached the app may be clicked again in the foreground.
    func testOnlyAnUndeliveredPressFallsBackToTheForeground() throws {
        XCTAssertEqual(
            try SystemMacBackgroundInput.pressFailed(.actionUnsupported, role: "AXButton", appID: "com.example.notes"),
            .needsForeground(reason: "pressing AXButton failed (AXError -25206)")
        )
        for status in [AXError.cannotComplete, .failure] {
            XCTAssertThrowsError(
                try SystemMacBackgroundInput.pressFailed(status, role: "AXButton", appID: "com.example.notes")
            ) { error in
                XCTAssertTrue(String(describing: error).contains("not repeated in the foreground"), "\(error)")
            }
        }
    }

    func testTextIsTypedCharacterByCharacterWithReturnAndTabByKey() {
        XCTAssertEqual(SystemMacBackgroundInput.strokes(for: "a\nb\t"), [
            MacKeyStroke(code: MacKeyCode.unicodeCarrier, characters: "a"),
            MacKeyStroke(code: MacKeyCode.returnKey),
            MacKeyStroke(code: MacKeyCode.unicodeCarrier, characters: "b"),
            MacKeyStroke(code: MacKeyCode.tab)
        ])
    }

    /// A cancelled step stops between strokes instead of typing the rest at full speed.
    func testCancellingStopsTypingAtTheNextStroke() async {
        let posted = PostedStrokes()
        let strokes = SystemMacBackgroundInput.strokes(for: "hello")

        let typing = Task {
            try await SystemMacBackgroundInput.send(strokes) { stroke in
                await posted.append(stroke)
                if await posted.count == 2 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }

        let result = await typing.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        let sent = await posted.all
        XCTAssertEqual(sent, Array(strokes.prefix(2)))
    }

    /// Selecting a field's contents needs their length; a guess could leave old text in place.
    func testAFieldWhoseLengthCannotBeReadHasNoLength() {
        XCTAssertEqual(MacAX.contentLength(numberOfCharacters: 4, value: nil), 4)
        XCTAssertEqual(MacAX.contentLength(numberOfCharacters: nil, value: "héllo"), 5)
        XCTAssertEqual(MacAX.contentLength(numberOfCharacters: 0, value: nil), 0)
        XCTAssertNil(MacAX.contentLength(numberOfCharacters: nil, value: nil))
    }
}

private actor PostedStrokes {
    private(set) var all: [MacKeyStroke] = []

    var count: Int {
        all.count
    }

    func append(_ stroke: MacKeyStroke) {
        all.append(stroke)
    }
}
#endif
