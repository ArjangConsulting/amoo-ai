import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// `codeStyle.maxIdentifierLength` shortens the names the generator makes up, element locals and step
/// functions, for a target whose lint limits an identifier's length.
final class IdentifierLengthTests: XCTestCase {
    private func names(_ bases: [String], limit: Int?) throws -> [String] {
        let context = StudioTestContext(codeStyle: .init(maxIdentifierLength: limit))
        var allocator = try LocalNameAllocator(for: context)
        return bases.map { allocator.next($0) }
    }

    func testANameAtTheLimitStaysAndOneOverLosesWholeWordsBeforeItsRole() throws {
        let fits = "monthlyNewsletterSubscriptionStatusRowsX"
        XCTAssertEqual(fits.count, 40)
        XCTAssertEqual(try names([fits], limit: 40), [fits])
        let over = "monthlyNewsletterSubscriptionStatusButton"
        XCTAssertEqual(over.count, 41)
        XCTAssertEqual(try names([over], limit: 40), ["monthlyNewsletterSubscriptionButton"])
        XCTAssertEqual(try names([over], limit: nil), [over])
        XCTAssertEqual(
            try names(["monthlyNewsletterSubscriptionStatusChangesNow"], limit: 40),
            ["monthlyNewsletterSubscriptionStatus"]
        )
        // A query's local ends in `Elements`, which says it holds more than one.
        XCTAssertEqual(
            try names(["monthlyNewsletterSubscriptionStatusElements"], limit: 40),
            ["monthlyNewsletterSubscriptionElements"]
        )
    }

    func testOneWordTooLongIsCutAtItsEnd() throws {
        XCTAssertEqual(
            try names([String(repeating: "a", count: 30) + "Button"], limit: 20),
            [String(repeating: "a", count: 14) + "Button"]
        )
        XCTAssertEqual(
            try names([String(repeating: "b", count: 30)], limit: 20),
            [String(repeating: "b", count: 20)]
        )
    }

    /// What is left of a name can be a keyword, which takes `Element` as any other keyword does.
    func testAShortenedNameIsNeverAKeyword() throws {
        XCTAssertEqual(try names(["continueInternationalization"], limit: 20), ["continueElement"])
        XCTAssertEqual(try names(["associatedtypeInternationalization"], limit: 20), ["associatedtypElement"])
    }

    func testNamesShortenedAlikeAreNumberedWithinTheLimit() throws {
        let bases = (0 ..< 11).map { "monthlyNewsletterSubscription\(["Alpha", "Beta", "Gamma"][$0 % 3])Status" }
        let made = try names(bases, limit: 29)
        XCTAssertEqual(made[0], "monthlyNewsletterSubscription")
        XCTAssertEqual(made[1], "monthlyNewsletter2")
        XCTAssertEqual(made[10], "monthlyNewsletter11")
        XCTAssertEqual(Set(made).count, 11)
        XCTAssertTrue(made.allSatisfy { $0.count <= 29 }, "\(made)")

        let word = String(repeating: "c", count: 20)
        let cut = try names(Array(repeating: word, count: 11), limit: 20)
        XCTAssertEqual(cut[8], String(repeating: "c", count: 19) + "9")
        XCTAssertEqual(cut[9], String(repeating: "c", count: 18) + "10")
        XCTAssertEqual(Set(cut).count, 11)
    }

    private func test(
        platform: Platform = .ios,
        style: StudioTestContext.CodeStyle?,
        selectorExpressions: [String: String] = [:]
    ) -> StudioAuthoredTest {
        let operations = (0 ..< 12).map { index in
            StudioToolOperation(
                id: "step-\(index)",
                tool: "tap_element",
                arguments: ["id": "app.monthly_newsletter_subscription_preferences_\(index % 6)_button"]
            )
        }
        return StudioAuthoredTest(
            formatVersion: 1,
            name: "Newsletter",
            description: "",
            platform: platform,
            steps: [],
            testContext: StudioTestContext(selectorExpressions: selectorExpressions, codeStyle: style),
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
        ).declaringGroups([StudioPlanGroup(
            id: "group-1",
            name: "subscribe-to-the-monthly-newsletter",
            flow: "subscribe.amoo.json",
            arguments: [:],
            firstAction: 0,
            lastAction: 11
        )])
    }

    /// The names a Swift file declares for its elements and step functions.
    private func declared(in source: String, _ pattern: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
            Range(match.range(at: 1), in: source).map { String(source[$0]) }
        }
    }

    func testAnXCUITestKeepsElementsAndStepFunctionsWithinTheLimit() throws {
        let mapped = [
            "app.monthly_newsletter_subscription_preferences_0_button":
                "AppID.Newsletter.monthlySubscriptionPreferencesPrimaryButton"
        ]
        for (style, expressions) in [
            (StudioTestContext.CodeStyle(maxIdentifierLength: 24), [:]),
            (.init(maxIdentifierLength: 24), mapped),
            (.init(maxBodyLines: 12, maxIdentifierLength: 24), [:])
        ] {
            let source = try XCUITestEmitter().generate(test(style: style, selectorExpressions: expressions)).source
            let locals = try declared(in: source, #"\n        let (\w+) = app\."#)
            XCTAssertFalse(locals.isEmpty, source)
            XCTAssertTrue(locals.allSatisfy { $0.count <= 24 }, "\(locals)")
            if style.maxBodyLines != nil {
                let calls = try declared(in: source, #"\n        try (\w+)\(\)"#)
                XCTAssertEqual(calls.first, "subscribeToTheMonthly", source)
                XCTAssertGreaterThan(calls.count, 1, source)
                XCTAssertTrue(calls.allSatisfy { $0.count <= 24 }, "\(calls)")
            }
            let stub = """

            enum AppID { enum Newsletter { static let monthlySubscriptionPreferencesPrimaryButton = "primary" } }
            """
            try CompileVerification.verifySwiftCompiles(source + stub, swiftVersion: 6)
        }
    }

    func testKotlinStepFunctionsStayWithinTheLimit() throws {
        let style = StudioTestContext.CodeStyle(maxBodyLines: 8, maxIdentifierLength: 24)
        for emitter in [EspressoEmitter() as any StudioCodeEmitting, ComposeEspressoEmitter()] {
            let source = try emitter.generate(test(platform: .android, style: style)).source
            let functions = try declared(in: source, #"\n    private fun (subscribe\w*)\(\)"#)
            XCTAssertEqual(functions.first, "subscribeToTheMonthly", source)
            XCTAssertGreaterThan(functions.count, 1, source)
            XCTAssertTrue(functions.allSatisfy { $0.count <= 24 }, "\(functions)")
        }
    }

    func testTheSourceMapStillFindsShortenedStatements() throws {
        let mapped = try XCUITestEmitter().generateMapped(test(style: .init(maxIdentifierLength: 24)))
        XCTAssertEqual(mapped.sourceMap.map(\.operationId), (0 ..< 12).map { "step-\($0)" }, mapped.source)
    }

    /// A limit too short to say anything is refused, also where no name would need it.
    func testALimitBelowTwentyIsRefusedOnEveryEmitter() throws {
        let emitters: [(any StudioCodeEmitting, Platform)] = [
            (XCUITestEmitter(), .ios), (EspressoEmitter(), .android), (ComposeEspressoEmitter(), .android)
        ]
        for (emitter, platform) in emitters {
            XCTAssertNoThrow(try emitter.generate(test(platform: platform, style: .init(maxIdentifierLength: 20))))
            let refused = test(platform: platform, style: .init(maxIdentifierLength: 19))
            XCTAssertThrowsError(try emitter.generate(refused)) { error in
                guard case let TestCodeGeneratorError.invalidContextValue(key, _) = error else {
                    return XCTFail("\(error)")
                }
                XCTAssertEqual(key, "codeStyle.maxIdentifierLength")
            }
        }
    }

    /// A first-match wait written into its statement frees its name, and the lookup numbered only
    /// because of it takes the name back, also when the number shortened the name further.
    func testALookupNumberedOnlyForAnInlinedWaitTakesTheNameBack() throws {
        let id = "app.monthly_newsletter_subscription_field"
        for limit in [nil, 20, 24, 34, 40] {
            let test = StudioAuthoredTest(
                formatVersion: 1,
                name: "Newsletter",
                description: "",
                platform: .ios,
                steps: [],
                testContext: StudioTestContext(codeStyle: .init(maxIdentifierLength: limit)),
                compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: [
                    .init(id: "1", tool: "wait_for_element", arguments: ["id": id, "first": "true"]),
                    .init(id: "2", tool: "tap_element", arguments: ["id": id])
                ])
            )
            let source = try XCUITestEmitter().generate(test).source
            var allocator = try LocalNameAllocator(for: test.testContext)
            let name = allocator.next("monthlyNewsletterSubscriptionField")
            XCTAssertEqual(try declared(in: source, #"\n        let (\w+) = app\."#), [name], source)
            XCTAssertTrue(source.contains("        \(name).tap()\n"), source)
        }
    }
}
