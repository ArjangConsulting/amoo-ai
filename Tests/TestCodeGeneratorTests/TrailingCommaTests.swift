import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import TestCommons
import XCTest

/// `codeStyle.trailingCommas` ends the last entry of a wrapped Swift collection literal with a comma,
/// for a target whose SwiftLint `trailing_comma` rule is set to `mandatory_comma`.
final class TrailingCommaTests: XCTestCase {
    private func wrapped(_ source: String, limit: Int = 30, commas: Bool = true) -> String {
        StatementWrapping.wrapping(source, limit: limit, language: .swift, trailingCommas: commas)
    }

    func testAnAppendedLiteralEndsWithACommaOnlyWhenAsked() {
        let source = #"    app.launchArguments += ["-First", "one"]"#
        XCTAssertEqual(wrapped(source), """
            app.launchArguments += [
                "-First",
                "one",
            ]
        """)
        XCTAssertEqual(wrapped(source, commas: false), """
            app.launchArguments += [
                "-First",
                "one"
            ]
        """)
    }

    func testASingleElementTakesTheComma() {
        XCTAssertEqual(wrapped(#"app.launchArguments = ["-AVeryLongFlag"]"#), """
        app.launchArguments = [
            "-AVeryLongFlag",
        ]
        """)
    }

    func testANestedLiteralTakesItsOwnComma() {
        XCTAssertEqual(wrapped(#"let rows = ["first": ["alpha"], "other": [:]]"#), """
        let rows = [
            "first": ["alpha"],
            "other": [:],
        ]
        """)
        XCTAssertEqual(wrapped("let rows = [[alphaValue, betaValue, gammaValue], [deltaValue]]"), """
        let rows = [
            [
                alphaValue,
                betaValue,
                gammaValue,
            ],
            [deltaValue],
        ]
        """)
    }

    /// A call's last argument takes no comma, its literal argument does; an empty `[:]` never breaks.
    func testCallsAndEmptyLiteralsTakeNone() {
        XCTAssertEqual(wrapped(#"relaunch(arguments: ["-First", "-Second"], environment: [:])"#), """
        relaunch(
            arguments: [
                "-First",
                "-Second",
            ],
            environment: [:]
        )
        """)
        XCTAssertEqual(wrapped("app.launchEnvironmentOfTheTest = [:]"), "app.launchEnvironmentOfTheTest = [:]")
    }

    private func generated(_ style: StudioTestContext.CodeStyle) throws -> String {
        try XCUITestEmitter().generate(test(style: style)).source
    }

    private func test(style: StudioTestContext.CodeStyle) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Relaunch",
            description: "",
            platform: .ios,
            steps: [],
            requirements: StudioTestRequirements(
                launchArguments: ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-UITestMode", "enabled"],
                launchEnvironment: ["APP_MOCK_SERVER_URL": "http://127.0.0.1:8080", "APP_UI_TEST_MODE": "enabled"]
            ),
            testContext: StudioTestContext(codeStyle: style),
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                .init(id: "1", tool: "assert_visible", arguments: ["id": "home.title"]),
                .init(id: "2", tool: "set_text", arguments: ["id": "home.search", "value": "milk"]),
                .init(id: "3", tool: "dismiss_keyboard", arguments: ["method": "return"]),
                .init(id: "4", tool: "scroll_to_element", arguments: ["id": "result.row", "direction": "down"])
            ])
        ).answeringSystemDialogs(true)
    }

    func testAGeneratedFilePassesMandatoryCommas() throws {
        let source = try generated(.init(maxLineLength: 80, trailingCommas: true))
        XCTAssertTrue(source.contains("            \"enabled\",\n        ]\n"), source)
        // The pasted helpers' literals span lines before any wrapping.
        XCTAssertTrue(source.contains(".textView,\n"), source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
        guard let swiftlint = CompileVerification.commandPath("swiftlint") else {
            throw XCTSkip("swiftlint not installed — skipping the trailing comma check.")
        }
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let file = scratch.url.appending(path: "RelaunchTest.swift")
        let configuration = scratch.url.appending(path: "strict.yml")
        try source.write(to: file, atomically: true, encoding: .utf8)
        try "only_rules:\n  - trailing_comma\ntrailing_comma:\n  mandatory_comma: true\n"
            .write(to: configuration, atomically: true, encoding: .utf8)
        let result = CompileVerification.run(
            swiftlint, ["lint", "--strict", "--quiet", "--no-cache", "--config", configuration.path, file.path]
        )
        XCTAssertEqual(result.exitCode, 0, "\(result.output)\n\(source)")
    }

    func testItDoesNothingWithoutALineLimit() throws {
        XCTAssertEqual(try generated(.init(trailingCommas: true)), try generated(.init()))
    }

    /// A parameter's array type is not a literal: breaking it reads badly, and a comma in it does not
    /// compile. A list of values under the same label still breaks.
    func testAParametersArrayTypeIsNeverBroken() {
        for type in [
            "[AVeryLongElementTypeName]", "[Library.VeryLongElementTypeName]", "[any VeryLongProtocolName]",
            "[String: AVeryLongValueTypeName]", "[[AVeryLongElementTypeName]]", "[AVeryLongElementTypeName?]",
            "[Array<AVeryLongElementTypeName>]", "[(AVeryLongElementTypeName) -> Void]"
        ] {
            for commas in [false, true] {
                XCTAssertEqual(wrapped("    elements: \(type),", commas: commas), "    elements: \(type),")
            }
        }
        XCTAssertEqual(wrapped("    elements: [Identifier.firstElement],"), """
            elements: [
                Identifier.firstElement,
            ],
        """)
    }

    /// Only what amoo pastes gets commas; code the repository or an extension wrote stays as written.
    func testCodeTheRepositoryWroteIsLeftAlone() throws {
        let member = """
        private func hosts(
            _ names: [
                String
            ]
        ) -> [String] {
            let all: [String] = [
                "first",
                "second"
                // the rest is optional
            ]
            let count = { [
                weak self
            ] in self?.name.count ?? 0 }
            return count() > 0 ? all : names
        }
        """
        var test = test(style: .init(maxLineLength: 100, trailingCommas: true))
        test.extensionCode = StudioExtensionCode(members: [member])
        let source = try XCUITestEmitter().generate(test).source
        let written = member.split(separator: "\n").dropFirst().map { "    \($0)" }.joined(separator: "\n")
        XCTAssertTrue(source.contains(written), source)
        XCTAssertTrue(source.contains(".textView,\n"), source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }
}
