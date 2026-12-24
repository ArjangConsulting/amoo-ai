@testable import TestCodeGenerator
import XCTest

/// Overloads share a name, so a call from one to another is no use of either.
final class UnusedHelpersTests: XCTestCase {
    private func swift(calling call: String) -> String {
        """
        final class ExampleTests: XCTestCase {
            func testExample() {
                \(call)
            }
        }

        private extension ExampleTests {
            func other() {}

            /// Polls.
            func isShown(_ name: String, timeout: Double) -> Bool {
                isShown(name)
            }

            func isShown(_ name: String) -> Bool {
                true
            }
        }

        """
    }

    func testUnusedSwiftOverloadsAreDroppedTogether() {
        let pruned = UnusedHelpers.removingSwift(from: swift(calling: "other()"))
        XCTAssertFalse(pruned.contains("isShown"), pruned)
        XCTAssertFalse(pruned.contains("Polls."), pruned)
        XCTAssertTrue(pruned.contains("    func other() {}\n}\n"), pruned)
    }

    func testAnOverloadCalledElsewhereKeepsThemAll() {
        let pruned = UnusedHelpers.removingSwift(from: swift(calling: #"_ = isShown("a", timeout: 1)"#))
        XCTAssertEqual(pruned.components(separatedBy: "func isShown(").count, 3, pruned)
        XCTAssertFalse(pruned.contains("func other"), pruned)
    }

    func testUnusedKotlinOverloadsAreDroppedTogether() {
        let source = """
        class ExampleTest {
            private fun find(id: String): Boolean = find(id, 0)

            private fun find(id: String, index: Int): Boolean {
                return index == 0
            }

            @Test
            fun example() {
                press()
            }
        }

        """
        let pruned = UnusedHelpers.removingKotlin(from: source)
        XCTAssertFalse(pruned.contains("find"), pruned)
        XCTAssertTrue(pruned.contains("fun example()"), pruned)
        XCTAssertEqual(UnusedHelpers.removingKotlin(from: source, keeping: ["find"]), source)
    }
}
