#if os(macOS)
import AmooCore
import ApplicationServices
@testable import IOSDriver
import XCTest

/// When a press at a point may happen in the background, and on which element.
final class MacBackgroundPressTests: XCTestCase {
    private let point = Point(x: 10, y: 20)

    /// A click on a button's label presses the button, at the point's place on the app's own display.
    func testAPressOnALabelPressesTheButtonAroundIt() async throws {
        let button = FakeMacElement.button()
        let app = FakeMacApp(hit: FakeMacElement(kAXStaticTextRole, in: button))

        let result = try await press(app)

        XCTAssertEqual(result, .done)
        XCTAssertEqual(button.pressCount, 1)
        XCTAssertEqual(app.hitTests, [CGPoint(x: 1010, y: 520)])
    }

    func testAPressNeedsARunningAppWithAnElementAtThePoint() async throws {
        let app = FakeMacApp()

        let missingApp = try await app.input.press(at: point, appID: "com.example.other")
        let missingElement = try await press(app)

        XCTAssertEqual(missingApp, .needsForeground(reason: "com.example.other is not running"))
        XCTAssertEqual(missingElement, .needsForeground(reason: "com.example.notes has no element at (10, 20)"))
    }

    /// A click would land on the covering window, so the press must not reach past it.
    func testACoveredControlIsNotPressed() async throws {
        let button = FakeMacElement.button()
        let app = FakeMacApp(hit: button)
        app.cover = "Dock"

        let result = try await press(app)

        XCTAssertEqual(result, .needsForeground(reason: "Dock has a window over (10, 20), so a click lands there"))
        XCTAssertEqual(button.pressCount, 0)
    }

    /// A menu tracks modally until it closes, so pressing one in the background would block.
    func testAControlThatOpensAMenuIsNotPressed() async throws {
        for role in [kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuBarItemRole] {
            let menu = FakeMacElement(role, actions: [kAXPressAction])

            let result = try await press(FakeMacApp(hit: menu))

            XCTAssertEqual(
                result,
                .needsForeground(reason: "\(role) opens a menu, which needs com.example.notes in front")
            )
            XCTAssertEqual(menu.pressCount, 0, role)
        }
    }

    /// A click on a text field puts the caret where it landed; it does not press anything.
    func testAPressOnATextFieldFocusesItWithTheCaretUnderThePoint() async throws {
        let field = FakeMacElement(kAXTextFieldRole, actions: [kAXPressAction])

        let result = try await press(FakeMacApp(hit: field))

        XCTAssertEqual(result, .done)
        XCTAssertTrue(field.isFocused)
        XCTAssertEqual(field.caretPoints, [CGPoint(x: 1010, y: 520)])
        XCTAssertEqual(field.pressCount, 0)
    }

    func testATextFieldThatRefusesFocusGoesToTheForeground() async throws {
        let field = FakeMacElement(kAXTextAreaRole)
        field.focusStatus = .cannotComplete

        let result = try await press(FakeMacApp(hit: field))

        XCTAssertEqual(result, .needsForeground(reason: "the AXTextArea would not take focus (AXError -25204)"))
        XCTAssertEqual(field.caretPoints, [])
    }

    /// The search for a control stops at the window: pressing that is not what a click on its content does.
    func testAnElementWithNoPressActionNeverPressesItsWindow() async throws {
        let window = FakeMacElement(kAXWindowRole, actions: [kAXPressAction])

        let result = try await press(FakeMacApp(hit: FakeMacElement(kAXImageRole, in: window)))

        XCTAssertEqual(
            result,
            .needsForeground(reason: "the AXImage at (10, 20) has no accessibility press action")
        )
        XCTAssertEqual(window.pressCount, 0)
    }

    func testAControlTooFarAboveThePointIsNotPressed() async throws {
        let limit = SystemMacBackgroundInput.maxAncestorsWalked
        for (depth, expectedPresses) in [(limit, 1), (limit + 1, 0)] {
            let button = FakeMacElement.button()
            let hit = (0 ..< depth).reduce(button) { parent, _ in FakeMacElement(kAXGroupRole, in: parent) }

            let result = try await press(FakeMacApp(hit: hit))

            XCTAssertEqual(result == .done, expectedPresses == 1, "depth \(depth)")
            XCTAssertEqual(button.pressCount, expectedPresses, "depth \(depth)")
        }
    }

    /// Only a press that surely never reached the app may be repeated by a foreground click.
    func testAFailedPressFallsBackOnlyWhenItWasNotDelivered() async throws {
        let refused = FakeMacElement.button()
        refused.pressStatus = .actionUnsupported
        let unanswered = FakeMacElement.button()
        unanswered.pressStatus = .cannotComplete

        let result = try await press(FakeMacApp(hit: refused))

        XCTAssertEqual(result, .needsForeground(reason: "pressing AXButton failed (AXError -25206)"))
        do {
            _ = try await press(FakeMacApp(hit: unanswered))
            XCTFail("A press with no answer must not be repeated")
        } catch {
            XCTAssertTrue(String(describing: error).contains("may have gone through"), "\(error)")
        }
        XCTAssertEqual(unanswered.pressCount, 1)
    }

    private func press(_ app: FakeMacApp) async throws -> MacBackgroundResult {
        try await app.input.press(at: point, appID: FakeMacApp.appID)
    }
}
#endif
