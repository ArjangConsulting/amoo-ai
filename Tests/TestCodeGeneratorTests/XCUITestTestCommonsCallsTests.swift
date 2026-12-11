// swiftlint:disable multiline_arguments
import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// With TestCommonsXCUI in use, a generated XCUITest calls the library's text-input, keyboard and
/// scroll helpers instead of pasting its own; what the library cannot do keeps the pasted helper.
final class XCUITestTestCommonsCallsTests: XCTestCase {
    private func generate(_ operations: [StudioToolOperation], shared: Bool = true) throws -> String {
        let test = StudioAuthoredTest(
            formatVersion: 1, name: "Search", description: "", platform: .ios,
            steps: [.init(id: "step-1", instruction: "Search", expected: "Results")],
            testContext: StudioTestContext(useTestCommons: shared),
            compiledPlan: .init(compiler: "session-compiler", compilerVersion: "1", toolOperations: operations)
        )
        return try XCUITestEmitter().generate(test).source
    }

    static let operations: [StudioToolOperation] = [
        .init(id: "op-1", tool: "set_text", arguments: ["id": "search.query", "value": "coffee"]),
        .init(id: "op-2", tool: "dismiss_keyboard", arguments: [:]),
        .init(id: "op-3", tool: "set_text", arguments: ["id": "note.body", "value": "hi"]),
        .init(id: "op-4", tool: "dismiss_keyboard", arguments: ["method": "return"]),
        .init(id: "op-5", tool: "scroll_to_element", arguments: ["id": "row.last", "direction": "down"]),
        .init(id: "op-6", tool: "scroll_to_element", arguments: ["id": "row.first", "direction": "up"]),
        .init(id: "op-7", tool: "scroll_to_element", arguments: ["id": "card.prev", "direction": "left"]),
        .init(id: "op-8", tool: "scroll_to_element", arguments: ["id": "card.next", "direction": "right"]),
        .init(id: "op-9", tool: "set_text", arguments: [
            "id": "profile.name", "value": "Sara", "element_type": "textField", "toolkit_type": "textField"
        ]),
        .init(id: "op-10", tool: "set_text", arguments: [
            "id": "sign_in.password", "value": "secret", "element_type": "secureTextField"
        ])
    ]

    func testTheLibrarysHelpersReplaceThePastedOnes() throws {
        let source = try generate(Self.operations)
        for call in [
            "textInput(in: app.descendants(matching: .any).matching(identifier: \"search.query\"), timeout: 5.0)",
            "dismissKeyboard(in: app, by: .hideKey(labels: [\"Hide keyboard\", \"Dismiss keyboard\"]), timeout:"
                + " defaultTimeout)",
            "dismissKeyboard(in: app, by: .returnKey(), timeout: defaultTimeout)",
            "app.scrollVerticallyUntilHittable(lastRow, maxAttempts: 8, in: app)",
            "app.scrollVerticallyUntilHittable(firstRow, maxAttempts: 8, revealingAbove: true, in: app)",
            "maxAttempts: 8, direction: .rightToLeft, in: app)",
            "app.scrollHorizontallyUntilHittable(nextCard, maxAttempts: 8, in: app)"
        ] {
            XCTAssertTrue(source.contains(call), "\(call)\n\(source)")
        }
        for pasted in [
            "func textInput(", "func dismissKeyboard(", "func keyboardIsShown(", "func scrollToElement("
        ] {
            XCTAssertFalse(source.contains(pasted), "\(pasted)\n\(source)")
        }
    }

    /// Compiles the calls against a TestCommonsXCUI 0.7.0 (or later) simulator build, when one is given.
    func testTheLibraryCallsCompileAgainstTheLibrary() throws {
        guard let modulePath = ProcessInfo.processInfo.environment["TESTCOMMONS_XCUI_MODULE_PATH"] else {
            throw XCTSkip("Set TESTCOMMONS_XCUI_MODULE_PATH to the built iOS Simulator module directory")
        }
        try CompileVerification.verifySwiftCompiles(
            generate(Self.operations), additionalImportPaths: [modulePath], swiftVersion: 6
        )
    }

    /// A field the run proved plain is filled by the library, which checks the value it ends with; a
    /// secure field, whose value cannot be read back, and a field of unknown type keep the pasted helper.
    func testAProvenPlainFieldIsFilledByTheLibrary() throws {
        let plain = try generate([Self.operations[8]])
        XCTAssertTrue(plain.contains(
            "TestCommonsXCUI.replaceText(in: nameField, with: \"Sara\", timeout: 5.0, named: \"nameField\")"
        ), plain)
        XCTAssertFalse(plain.contains("func replaceText("), plain)
        XCTAssertFalse(plain.contains("waitForHittability(nameField"), "the library waits for the field itself")

        for operation in [Self.operations[9], Self.operations[0]] {
            let pasted = try generate([operation])
            XCTAssertTrue(pasted.contains("func replaceText("), pasted)
            XCTAssertFalse(pasted.contains("TestCommonsXCUI.replaceText("), pasted)
        }
        let search = StudioToolOperation(id: "op-1", tool: "set_text", arguments: [
            "id": "q", "value": "tea", "element_type": "textField", "toolkit_type": "searchField"
        ])
        XCTAssertTrue(try generate([search]).contains("TestCommonsXCUI.replaceText("))
    }

    /// A qualified library call next to a pasted one: the pasted helper stays for the secure field.
    func testAPlainAndASecureFieldTogetherKeepBoth() throws {
        let source = try generate([Self.operations[8], Self.operations[9]])
        XCTAssertTrue(source.contains("TestCommonsXCUI.replaceText(in: nameField"), source)
        XCTAssertTrue(source.contains("replaceText(in: passwordField, with: \"secret\")"), source)
        XCTAssertTrue(source.contains("func replaceText("), source)
    }

    func testWithoutTheLibraryAPlainFieldUsesThePastedHelper() throws {
        let source = try generate([Self.operations[8]], shared: false)
        XCTAssertTrue(source.contains("replaceText(in: nameField, with: \"Sara\")"), source)
        XCTAssertFalse(source.contains("TestCommonsXCUI"), source)
    }

    /// The library scroll needs an id to find the scroll view and has no distance cap, so a label
    /// selector or a recorded distance keeps the pasted helper.
    func testWhatTheLibraryCannotScrollKeepsThePastedHelper() throws {
        let source = try generate([
            .init(id: "op-1", tool: "scroll_to_element", arguments: ["label": "Last row", "direction": "down"]),
            .init(id: "op-2", tool: "scroll_to_element", arguments: [
                "id": "row.far", "direction": "down", "distance": "200"
            ])
        ])
        XCTAssertTrue(source.contains("func scrollToElement("), source)
        XCTAssertFalse(source.contains("UntilHittable("), source)
    }

    func testWithoutTheLibraryThePastedHelpersStay() throws {
        let source = try generate(Self.operations, shared: false)
        for pasted in [
            "func textInput(", "func dismissKeyboard(", "func scrollToElement(", "dismissKeyboard(usingReturnKey: true)"
        ] {
            XCTAssertTrue(source.contains(pasted), "\(pasted)\n\(source)")
        }
        XCTAssertFalse(source.contains("TestCommonsXCUI"), source)
    }
}

// swiftlint:enable multiline_arguments
