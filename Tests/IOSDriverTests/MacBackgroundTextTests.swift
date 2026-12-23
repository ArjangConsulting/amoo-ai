#if os(macOS)
import AmooCore
import ApplicationServices
import Carbon.HIToolbox
@testable import IOSDriver
import XCTest

/// Typing, replacing, clearing and single keys sent to an app that is not in front.
final class MacBackgroundTextTests: XCTestCase {
    private let appID = FakeMacApp.appID
    private let point = Point(x: 10, y: 20)

    func testTypingGoesToTheFocusedElement() async throws {
        let field = FakeMacElement(kAXTextFieldRole, contents: "Hi ")
        let app = FakeMacApp(focused: field)

        let result = try await app.input.typeText("Zoë", appID: appID)

        XCTAssertEqual(result, .done)
        XCTAssertEqual(field.contents, "Hi Zoë")
    }

    func testWithoutKeyboardFocusNothingIsPosted() async throws {
        let app = FakeMacApp()
        let expected = MacBackgroundResult.needsForeground(reason: "nothing in \(appID) has keyboard focus")

        let typed = try await app.input.typeText("hello", appID: appID)
        let cleared = try await app.input.clearText(characterCount: 2, appID: appID)

        XCTAssertEqual(typed, expected)
        XCTAssertEqual(cleared, expected)
        XCTAssertEqual(app.strokes, [])
    }

    func testAnAppThatIsNotRunningGetsNoKeys() async throws {
        let app = FakeMacApp(focused: FakeMacElement(kAXTextFieldRole))
        let other = "com.example.other"

        let results = try await [
            app.input.typeText("a", appID: other),
            app.input.replaceText(at: point, with: "a", appID: other),
            app.input.clearText(characterCount: nil, appID: other),
            app.input.pressKey(.tab, modifiers: [], appID: other)
        ]

        for result in results {
            XCTAssertEqual(result, .needsForeground(reason: "com.example.other is not running"))
        }
        XCTAssertEqual(app.strokes, [])
    }

    /// The hit test may return something inside the field; the field around it is the one replaced.
    func testReplacingFocusesTheFieldAndTypesOverItsOldText() async throws {
        let field = FakeMacElement(kAXTextFieldRole, contents: "old text")
        let app = FakeMacApp(hit: FakeMacElement(kAXStaticTextRole, in: field), focused: field)

        let result = try await app.input.replaceText(at: point, with: "new", appID: appID)

        XCTAssertEqual(result, .done)
        XCTAssertTrue(field.isFocused)
        XCTAssertEqual(field.contents, "new")
        XCTAssertEqual(app.hitTests, [CGPoint(x: 1010, y: 520)])
    }

    func testReplacingWithNothingDeletesTheOldTextInOneKey() async throws {
        let field = FakeMacElement(kAXTextAreaRole, contents: "old text")
        let app = FakeMacApp(hit: field)

        let result = try await app.input.replaceText(at: point, with: "", appID: appID)

        XCTAssertEqual(result, .done)
        XCTAssertEqual(field.contents, "")
        XCTAssertEqual(app.strokes, [MacKeyStroke(code: MacKeyCode.delete)])
    }

    /// A secure field shows bullets, so what was typed is checked by its length.
    func testASecureFieldIsCheckedByLength() async throws {
        let field = FakeMacElement(kAXTextFieldRole, contents: "old", isSecure: true)

        let result = try await FakeMacApp(hit: field).input.replaceText(at: point, with: "secret", appID: appID)

        XCTAssertEqual(result, .done)
        XCTAssertEqual(field.contents, "secret")
    }

    func testAFieldThatNeverShowsTheTextIsNotReportedAsDone() async throws {
        let app = FakeMacApp(hit: FakeMacElement(kAXTextFieldRole, contents: "old"))
        app.takesKeys = false

        let result = try await app.input.replaceText(at: point, with: "new", appID: appID)

        XCTAssertEqual(result, .needsForeground(reason: "the text field did not read back what was typed"))
    }

    /// Typing without the old text selected would leave it in place, so nothing is typed.
    func testReplacingTypesNothingIntoAFieldItCannotPrepare() async throws {
        let notAField = FakeMacApp(hit: FakeMacElement.button())
        let unfocusable = FakeMacElement(kAXTextFieldRole)
        unfocusable.focusStatus = .attributeUnsupported
        let unselectable = FakeMacElement(kAXTextFieldRole)
        unselectable.exposesLength = false

        for (app, reason) in [
            (notAField, "no text field of com.example.notes at (10, 20)"),
            (FakeMacApp(hit: unfocusable), "the text field would not take focus (AXError -25205)"),
            (FakeMacApp(hit: unselectable), "the text field's contents could not be selected")
        ] {
            let result = try await app.input.replaceText(at: point, with: "new", appID: appID)

            XCTAssertEqual(result, .needsForeground(reason: reason))
            XCTAssertEqual(app.strokes, [], reason)
        }
    }

    func testClearingDeletesTheGivenCountOrEverything() async throws {
        // swiftlint:disable:next large_tuple
        for (count, left, keys) in [(2, "hel", 2), (0, "hello", 0), (-1, "hello", 0), (nil, "", 1)] as [(
            Int?,
            String,
            Int
        )] {
            let field = FakeMacElement(kAXTextFieldRole, contents: "hello")
            let app = FakeMacApp(focused: field)

            let result = try await app.input.clearText(characterCount: count, appID: appID)

            XCTAssertEqual(result, .done)
            XCTAssertEqual(field.contents, left)
            XCTAssertEqual(app.strokes, Array(repeating: MacKeyStroke(code: MacKeyCode.delete), count: keys))
        }
    }

    func testClearingEverythingNeedsASelectableElement() async throws {
        let field = FakeMacElement(kAXTextFieldRole, contents: "hello")
        field.exposesLength = false
        let app = FakeMacApp(focused: field)

        let result = try await app.input.clearText(characterCount: nil, appID: appID)

        XCTAssertEqual(
            result,
            .needsForeground(reason: "the focused element's contents could not be selected")
        )
        XCTAssertEqual(field.contents, "hello")
    }

    func testAShortcutNeedsTheAppInFront() async throws {
        let app = FakeMacApp(focused: FakeMacElement(kAXTextFieldRole))

        let result = try await app.input.pressKey(.character("a"), modifiers: [.command], appID: appID)

        XCTAssertEqual(
            result,
            .needsForeground(
                reason: "keyboard shortcuts go through the menu bar, which needs com.example.notes in front"
            )
        )
        XCTAssertEqual(app.strokes, [])
    }

    /// Checked against Carbon's own constants, since a wrong code presses another key.
    func testEachNamedKeyIsPostedByItsSystemKeyCode() async throws {
        let keys: [(KeyboardKey, Int)] = [
            (.leftArrow, kVK_LeftArrow), (.rightArrow, kVK_RightArrow), (.upArrow, kVK_UpArrow),
            (.downArrow, kVK_DownArrow), (.returnKey, kVK_Return), (.escape, kVK_Escape), (.tab, kVK_Tab),
            (.space, kVK_Space), (.delete, kVK_Delete), (.home, kVK_Home), (.end, kVK_End),
            (.pageUp, kVK_PageUp), (.pageDown, kVK_PageDown)
        ]
        for (key, code) in keys {
            let app = FakeMacApp()

            let result = try await app.input.pressKey(key, modifiers: [], appID: appID)

            XCTAssertEqual(result, .done)
            XCTAssertEqual(app.strokes, [MacKeyStroke(code: CGKeyCode(code))], key.name)
        }
    }

    func testACharacterKeyIsPostedAsItsText() async throws {
        let app = FakeMacApp()

        let result = try await app.input.pressKey(.character("é"), modifiers: [], appID: appID)

        XCTAssertEqual(result, .done)
        XCTAssertEqual(app.strokes, [MacKeyStroke(code: MacKeyCode.unicodeCarrier, characters: "é")])
    }
}
#endif
