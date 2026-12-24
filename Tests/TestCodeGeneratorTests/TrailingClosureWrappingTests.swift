@testable import TestCodeGenerator
import XCTest

/// A call that ends in a closure has to fit the line limit, its opening line included.
final class TrailingClosureWrappingTests: XCTestCase {
    private let call = "waitAnsweringSystemPrompts([.savePassword], "
        + "timeout: timeout ?? defaultTimeout, lookFirst: false)"

    private func wrapped(_ line: String) -> [String] {
        StatementWrapping.wrapping(line, limit: 100, language: .swift).components(separatedBy: "\n")
    }

    func testTheCallBeforeAClosureIsWrappedWhenItDoesNotFit() {
        for (start, end) in [("_ = ", ""), ("", ",")] {
            let lines = wrapped("        \(start)\(call) { element.waitForExistence(timeout: $0) }\(end)")
            XCTAssertTrue(lines.allSatisfy { $0.count <= 100 }, lines.joined(separator: "\n"))
            XCTAssertEqual(lines.first, "        \(start)waitAnsweringSystemPrompts(")
            XCTAssertEqual(lines.last, "        }\(end)")
        }
    }

    func testAnOpeningLineThatEndsInABraceIsWrapped() {
        let lines = wrapped("        _ = \(call) {")
        XCTAssertTrue(lines.allSatisfy { $0.count <= 100 }, lines.joined(separator: "\n"))
        XCTAssertEqual(lines.last, "        ) {")
    }
}
