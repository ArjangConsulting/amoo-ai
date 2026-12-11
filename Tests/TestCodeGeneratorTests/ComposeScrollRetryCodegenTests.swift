import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `performScrollToNode` scans a lazy list once and throws when no item matches, and the scroll
/// container lookup throws while the screen has no scroll node yet. An item composed only after an
/// async state change (a dialog closing, the list rebuilding) fails a single attempt, while the
/// runtime's `scroll_to_element` retries until the step's timeout. The generated scroll retries too.
final class ComposeScrollRetryCodegenTests: XCTestCase {
    /// The generated source with each line's indentation dropped, as the launch block nests the body.
    private func generate(_ operations: [StudioToolOperation], shared: Bool = false) throws -> String {
        try generateIndented(operations, shared: shared)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
    }

    private func generateIndented(_ operations: [StudioToolOperation], shared: Bool = false) throws -> String {
        try ComposeEspressoEmitter(useTestCommons: shared).generate(StudioAuthoredTest(
            formatVersion: 1,
            name: "Scroll Retry",
            description: "",
            platform: .android,
            steps: [.init(id: "step-1", instruction: "Find the row", expected: "It is shown")],
            compiledPlan: .init(compiler: "ai", compilerVersion: "1", toolOperations: operations)
        )).source
    }

    private func retriedScroll(_ matcher: String, timeout: Int, receiver: String = "") -> String {
        """
        composeTestRule.waitUntil(timeoutMillis = \(timeout)L) {
        runCatching { \(receiver)scrollContainer(vertical = true).performScrollToNode(\(matcher)) }.isSuccess
        }
        """
    }

    func testScrollToElementRetriesTheScrollUntilTheStepTimeout() throws {
        let source = try generate([
            .init(id: "1", tool: "scroll_to_element", arguments: ["id": "row-42", "timeout_ms": "8000"])
        ])
        let row = #"hasTestTag("row-42")"#

        let scroll = try XCTUnwrap(source.range(of: retriedScroll(row, timeout: 8000)), source)
        let display = try XCTUnwrap(source.range(of: ".assertIsDisplayed()"), source)
        XCTAssertLessThan(scroll.upperBound, display.lowerBound)
        XCTAssertEqual(source.components(separatedBy: "performScrollToNode(").count, 2, source)
    }

    func testScrollToElementWithoutATimeoutUsesTheDefault() throws {
        let source = try generate([.init(id: "1", tool: "scroll_to_element", arguments: ["label": "Row"])])

        XCTAssertTrue(
            source.containsUnwrapped(retriedScroll(
                #"(hasText("Row") or hasContentDescription("Row"))"#,
                timeout: 5000
            )),
            source
        )
    }

    func testSharedScrollToElementRetriesThroughTheLibraryHelper() throws {
        let source = try generate(
            [.init(id: "1", tool: "scroll_to_element", arguments: ["id": "row-42"])],
            shared: true
        )

        XCTAssertTrue(
            source.containsUnwrapped(retriedScroll(
                #"hasTestTag("row-42")"#,
                timeout: 5000,
                receiver: "composeTestRule."
            )),
            source
        )
        XCTAssertTrue(source.contains("import io.github.maniramezan.testcommons.compose.scrollContainer"), source)
    }

    func testARecordedScrollRetriesForTheNextTargetWithinItsTimeout() throws {
        let source = try generate([
            .init(id: "1", tool: "scroll", arguments: ["direction": "down"]),
            .init(id: "2", tool: "tap_element", arguments: ["id": "row-42", "timeout_ms": "7000"])
        ])

        XCTAssertTrue(source.containsUnwrapped(retriedScroll(#"hasTestTag("row-42")"#, timeout: 7000)), source)
    }

    func testARecordedScrollWithItsOwnTimeoutKeepsIt() throws {
        let source = try generate(
            [
                .init(id: "1", tool: "scroll", arguments: ["direction": "down", "timeout_ms": "3000"]),
                .init(id: "2", tool: "tap_element", arguments: ["id": "row-42", "timeout_ms": "7000"])
            ],
            shared: true
        )

        XCTAssertTrue(
            source.containsUnwrapped(retriedScroll(
                #"hasTestTag("row-42")"#,
                timeout: 3000,
                receiver: "composeTestRule."
            )),
            source
        )
    }

    func testRetriedScrollsCompile() throws {
        let operations: [StudioToolOperation] = [
            .init(id: "1", tool: "scroll_to_element", arguments: ["id": "row-42", "timeout_ms": "8000"]),
            .init(id: "2", tool: "scroll", arguments: ["direction": "down"]),
            .init(id: "3", tool: "tap_element", arguments: ["label": "Row"])
        ]
        try CompileVerification.verifyKotlinCompiles(generateIndented(operations))
        try CompileVerification.verifyKotlinCompiles(generateIndented(operations, shared: true))
    }
}
