import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Kotlin reads `?.` as one token, so a wrapped chain breaks before it, never inside it.
final class KotlinSafeCallWrappingTests: XCTestCase {
    func testAChainBreaksBeforeASafeCall() {
        let line = "    val name = view.findSomething(argument)?.describeInDetail(argument)?.toString()"
        let wrapped = StatementWrapping.wrapping(line, limit: 40, language: .kotlin)
        XCTAssertEqual(wrapped, """
            val name =
                view
                    .findSomething(argument)
                    ?.describeInDetail(argument)
                    ?.toString()
        """)
    }

    /// Swift's `?` ends the receiver, and a line cannot start with it.
    func testASwiftOptionalChainKeepsItsQuestionMark() {
        let line = "    model.findSomething(argument)?.describeInDetail(argument)?.finish(argument)"
        let wrapped = StatementWrapping.wrapping(line, limit: 40, language: .swift)
        XCTAssertFalse(wrapped.contains("\n            ?"), wrapped)
        XCTAssertTrue(wrapped.contains("?\n"), wrapped)
    }

    /// Every pasted helper and step of both emitters, under a limit narrow enough to split their chains.
    func testNarrowlyWrappedKotlinCompiles() throws {
        let steps: [(String, [String: String])] = [
            ("tap_element", ["id": "submit"]),
            ("scroll", ["direction": "down"]),
            ("assert_state_description", ["id": "toggle", "contains": "On"]),
            ("press_home", [:]),
            ("activate_application", [:])
        ]
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Narrow",
            description: "",
            platform: .android,
            steps: [],
            testContext: StudioTestContext(codeStyle: .init(maxLineLength: 50)),
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: steps.enumerated().map {
                    .init(id: "op-\($0.offset)", tool: $0.element.0, arguments: $0.element.1)
                }
            )
        )
        for source in try [EspressoEmitter().generate(test).source, ComposeEspressoEmitter().generate(test).source] {
            XCTAssertNil(source.range(of: #"\?\n\s*\."#, options: .regularExpression), source)
            XCTAssertNotNil(source.range(of: #"\n\s*\?\."#, options: .regularExpression), source)
            try CompileVerification.verifyKotlinCompiles(source)
        }
    }
}
