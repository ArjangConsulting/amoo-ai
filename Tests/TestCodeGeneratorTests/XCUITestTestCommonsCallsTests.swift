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
        .init(id: "op-8", tool: "scroll_to_element", arguments: ["id": "card.next", "direction": "right"])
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
