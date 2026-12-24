// swiftlint:disable multiline_arguments
import AmooCore
import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A step the flow marks `"optional": true` skips, instead of failing the test, when its element is absent.
final class OptionalStepCodegenTests: XCTestCase {
    /// One optional step of every kind among required ones.
    static func operations(_ platform: Platform) -> [StudioToolOperation] {
        [
            .init(id: "op-0", tool: "tap_element", arguments: ["id": "home.tab"]),
            optional("op-1", "tap_element", ["id": "promo.close", "timeout_ms": "3000"]),
            optional("op-2", "tap_element", ["label": "Not now", "timeout_ms": "3000"]),
            optional("op-3", "set_text", ["id": "coupon.field", "value": "SAVE10", "timeout_ms": "2000"]),
            optional("op-4", "assert_visible", ["id": "tooltip.title", "timeout_ms": "1500"]),
            optional("op-5", "assert_not_visible", ["id": "spinner", "timeout_ms": "1500"]),
            optional("op-6", "assert_text", ["id": "tooltip.title", "value": "Welcome"]),
            optional("op-7", "assert_selected", ["id": "tab.home", "expected": "true"]),
            optional("op-8", "assert_enabled", ["id": "tooltip.next", "expected": "true"]),
            optional("op-9", "swipe_in_direction", ["direction": "up", "element_id": "promo.list"]),
            optional("op-10", "swipe_in_direction", ["direction": "up"]),
            optional("op-11", "scroll_to_element", ["id": "promo.row", "direction": "down"]),
            optional("op-12", "press_back", [:]),
            optional("op-13", "dismiss_keyboard", ["method": "return"]),
            optional("op-14", "tap_element", ["id": "filter.open", "timeout_ms": "2000"]),
            optional("op-14", "assert_visible", ["id": "filter.panel", "first": "true", "timeout_ms": "2500"]),
            optional(
                "op-15",
                "assert_selected_count",
                ["parent_id": "tab.bar", "expected": platform == .ios ? "1" : "0"]
            ),
            .init(id: "op-17", tool: "assert_visible", arguments: ["id": "home.title", "timeout_ms": "4000"])
        ] + (platform == .ios ? [optional("op-18", "relaunch_application", [:])] : [])
    }

    static func optional(_ id: String, _ tool: String, _ arguments: [String: String]) -> StudioToolOperation {
        .init(id: id, tool: tool, arguments: arguments, optional: true)
    }

    static func test(
        _ platform: Platform,
        _ operations: [StudioToolOperation]? = nil,
        context: StudioTestContext? = nil
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1, name: "Promo Flow", description: "", platform: platform,
            steps: [.init(id: "step-1", instruction: "Open", expected: "Opened")],
            testContext: context,
            compiledPlan: .init(
                compiler: "test", compilerVersion: "1", toolOperations: operations ?? Self.operations(platform)
            )
        )
    }

    private func generated(
        _ platform: Platform,
        _ operations: [StudioToolOperation],
        context: StudioTestContext? = nil,
        compose: Bool = true
    ) throws -> String {
        let test = Self.test(platform, operations, context: context)
        guard platform == .android else { return try XCUITestEmitter().generate(test).source }
        return compose
            ? try ComposeEspressoEmitter().generate(test).source : try EspressoEmitter().generate(test).source
    }

    private func count(_ text: String, in source: String) -> Int {
        source.components(separatedBy: text).count - 1
    }

    // MARK: - XCUITest

    func testAnOptionalTapLeavesItsBlockWhenTheElementIsAbsentInTheStatedTime() throws {
        let source = try generated(
            .ios,
            [Self.optional("a", "tap_element", ["id": "promo.close", "timeout_ms": "3000"])]
        )
        XCTAssertTrue(source.contains("""
                optionalStep("tap_element promo.close") {
                    let close = app.descendants(matching: .any)["promo.close"]
                    guard close.wait(for: \\.isHittable, toEqual: true, timeout: 3.0) else { return }
                    close.tap()
                }
        """), source)
        XCTAssertTrue(source.contains("@MainActor func optionalStep("), source)
        XCTAssertFalse(source.contains("optionalAsyncStep"), source)
    }

    func testOptionalTextEntryLooksForTheFieldOnceAndTypesOnlyIntoAHittableOne() throws {
        let source = try generated(.ios, [
            Self.optional("a", "set_text", ["id": "coupon.field", "value": "SAVE10", "timeout_ms": "2000"])
        ])
        let body = try XCTUnwrap(source.range(of: "optionalStep(\"set_text coupon.field\") {"))
        let after = source[body.upperBound...]
        let presence = try XCTUnwrap(after.range(of: ".firstMatch.waitForExistence(timeout: 2.0) else { return }"))
        let field = try XCTUnwrap(after.range(of: "= textInput("))
        let hittable = try XCTUnwrap(after.range(of: "toEqual: true, timeout: 2.0) else { return }"))
        let typing = try XCTUnwrap(after.range(of: "replaceText(in: "))
        XCTAssertLessThan(presence.lowerBound, field.lowerBound)
        XCTAssertLessThan(field.lowerBound, hittable.lowerBound)
        XCTAssertLessThan(hittable.lowerBound, typing.lowerBound)
    }

    /// `wait_for` compiles to `assert_visible`; nothing follows its wait, so it is only waited for.
    func testAnOptionalWaitIsOnlyWaitedForAndAnAbsenceCheckIsMade() throws {
        let source = try generated(.ios, [
            Self.optional("a", "assert_visible", ["id": "tooltip", "timeout_ms": "1500"]),
            Self.optional("b", "assert_not_visible", ["id": "spinner", "timeout_ms": "2500"])
        ])
        XCTAssertTrue(source.contains("            _ = isOnScreen(tooltip, timeout: 1.5)\n        }"), source)
        // An element that stays is present, so the check is made and its failure recorded.
        XCTAssertTrue(
            source.contains(#"XCTAssertTrue(spinner.wait(for: \.exists, toEqual: false, timeout: 2.5))"#),
            source
        )
        XCTAssertFalse(source.contains("waitForVisibility(tooltip"), source)
    }

    /// The present element's own check still runs, and a failure of it is an expected one.
    func testAnOptionalAssertionOnAPresentElementIsStillMade() throws {
        let source = try generated(.ios, [Self.optional("a", "assert_text", ["id": "title", "value": "Hi"])])
        XCTAssertTrue(source.contains(".waitForExistence(timeout: 5.0) else { return }"), source)
        XCTAssertTrue(source.contains("            XCTAssertEqual("), source)
        XCTAssertTrue(source.contains("options.isStrict = false"), source)
        XCTAssertTrue(source.contains("continueAfterFailure = true"), source)
    }

    /// The app's own wait fails the test when it times out, so an optional step does not call it.
    func testBoundWaitsServeRequiredStepsOnly() throws {
        let context = StudioTestContext(waitBindings: [
            "waitForHittability": "expectHittable({{element}}, {{timeout}})",
            "waitForExistence": "expectExists({{element}}, {{timeout}})",
            "waitForAbsence": "expectGone({{element}}, {{timeout}})"
        ])
        let stubs = """

        @MainActor func expectHittable(_ element: XCUIElement, _ timeout: TimeInterval) {}
        @MainActor func expectExists(_ element: XCUIElement, _ timeout: TimeInterval) {}
        @MainActor func expectGone(_ element: XCUIElement, _ timeout: TimeInterval) {}
        """
        let source = try generated(.ios, Self.operations(.ios), context: context)
        XCTAssertTrue(source.contains("expectHittable(homeTab, 5.0)"), source)
        XCTAssertTrue(source.contains("expectHittable(homeTitle, 4.0)"), source)
        XCTAssertEqual(count("expectHittable(", in: source), 2, source)
        XCTAssertEqual(count("expectExists(", in: source), 0, source)
        XCTAssertEqual(count("expectGone(", in: source), 0, source)
        XCTAssertEqual(source.unreferencedSwiftHelpers, [], source)
        try CompileVerification.verifySwiftCompiles(source + stubs, swiftVersion: 6)
    }

    /// A local of the block is out of a later step's reach, so the later step declares its own.
    func testARequiredStepAfterAnOptionalOneOnTheSameElementKeepsItsOwnLookupAndWait() throws {
        for platform in [Platform.ios, .android] {
            let source = try generated(platform, [
                Self.optional("a", "assert_visible", ["id": "submit", "timeout_ms": "2000"]),
                .init(id: "b", tool: "assert_visible", arguments: ["id": "submit", "timeout_ms": "2000"]),
                Self.optional("c", "tap_element", ["id": "submit", "timeout_ms": "2000"]),
                .init(id: "d", tool: "tap_element", arguments: ["id": "submit", "timeout_ms": "2000"])
            ])
            if platform == .ios {
                XCTAssertTrue(source.contains("\n        waitForVisibility("), source)
                XCTAssertTrue(source.contains("\n        waitForHittability("), source)
                try CompileVerification.verifySwiftCompiles(source)
            } else {
                XCTAssertEqual(count("waitUntil(timeoutMillis = 2000L)", in: source), 4, source)
                try CompileVerification.verifyKotlinCompiles(source)
            }
        }
    }

    // MARK: - Expectations and look-ahead

    func testATapAndItsExpectationShareOneBlock() throws {
        let pair = [
            Self.optional("step-0", "tap_element", ["id": "filter.open"]),
            Self.optional("step-0", "assert_not_visible", ["id": "filter.panel", "first": "true"])
        ]
        for platform in [Platform.ios, .android] {
            for compose in [true, false] {
                let source = try generated(platform, pair, compose: compose)
                XCTAssertEqual(count("        optionalStep(\"", in: source), 1, source)
                XCTAssertTrue(source.contains("filter.panel"), source)
                XCTAssertFalse(source.contains("optional_expectation"), source)
            }
        }
    }

    /// A required tap's expectation is dropped only when the next step waits for the element as strictly.
    func testARequiredExpectationIsNotMergedIntoAnOptionalStep() throws {
        let source = try generated(.ios, [
            .init(id: "step-0", tool: "tap_element", arguments: ["id": "menu"]),
            .init(id: "step-0", tool: "assert_visible", arguments: ["id": "menu.item", "first": "true"]),
            Self.optional("step-1", "tap_element", ["id": "menu.item"])
        ])
        XCTAssertTrue(source.contains("\n        waitForVisibility("), source)
    }

    /// A Compose scroll that looks for the next step's element fails without it.
    func testARequiredComposeScrollDoesNotLookForAnOptionalStepsElement() throws {
        let scroll = StudioToolOperation(id: "a", tool: "scroll", arguments: ["direction": "down"])
        let tap = StudioToolOperation(id: "b", tool: "tap_element", arguments: ["id": "promo.row"])
        let required = try generated(.android, [scroll, tap])
        let optional = try generated(.android, [scroll, tap.markingOptional(true)])
        XCTAssertTrue(required.contains("performScrollToNode"), required)
        XCTAssertFalse(optional.contains("performScrollToNode"), optional)
    }

    // MARK: - Android

    func testAnOptionalAndroidStepRunsTheRequiredStatementInABlock() throws {
        let tap = StudioToolOperation(
            id: "a",
            tool: "tap_element",
            arguments: ["id": "promo.close", "timeout_ms": "3000"]
        )
        for compose in [true, false] {
            let source = try generated(.android, [tap.markingOptional(true)], compose: compose)
            XCTAssertTrue(source.contains(#"optionalStep("tap_element promo.close") {"#), source)
            XCTAssertTrue(source.contains("3000L"), source)
            // Compose's timeout is a plain Throwable, neither an Exception nor an AssertionError.
            XCTAssertTrue(source.contains("catch (failure: Throwable)"), source)
            XCTAssertTrue(source.contains("if (failure is Error && failure !is AssertionError) throw failure"), source)
            XCTAssertFalse(try generated(.android, [tap], compose: compose).contains("optionalStep"))
        }
    }

    // MARK: - Compilation

    func testOptionalStepsCompileAsXCUITestInEveryMode() throws {
        let contexts: [StudioTestContext?] = [
            nil,
            StudioTestContext(codeStyle: .init(maxLineLength: 80, explicitTypes: true, maxBodyLines: 40))
        ]
        for context in contexts {
            let source = try generated(.ios, Self.operations(.ios), context: context)
            XCTAssertEqual(source.unreferencedSwiftHelpers, [], source)
            try CompileVerification.verifySwiftCompiles(source, extraArguments: ["-strict-concurrency=complete"])
            try CompileVerification.verifySwiftCompiles(
                source, swiftVersion: 6, extraArguments: ["-default-isolation", "MainActor", "-warnings-as-errors"]
            )
        }
    }

    func testOptionalStepsCompileForMacOS() throws {
        let operations = Self.operations(.ios).filter { $0.tool != "press_back" }
        let source = try XCUITestEmitter(target: .macos).generate(Self.test(.macos, operations)).source
        XCTAssertTrue(source.contains("optionalStep("), source)
        try CompileVerification.verifySwiftCompiles(source, sdk: .macOS)
    }

    func testOptionalStepsCompileAsKotlinWithARelaunch() throws {
        let context = StudioTestContext(relaunchHelper: "relaunchApp()", codeStyle: .init(maxLineLength: 80))
        let operations = Self.operations(.android) + [Self.optional("r", "relaunch_application", [:])]
        for compose in [true, false] {
            let source = try generated(.android, operations, context: context, compose: compose)
            XCTAssertTrue(source.contains(#"optionalStep("relaunch_application") {"#), source)
            try CompileVerification.verifyKotlinCompiles(source + "\nfun relaunchApp() = Unit\n")
        }
    }

    /// A missing line in a wrapped `guard` would make the map lose the step.
    func testSourceMapsCoverOptionalSteps() throws {
        for (emitter, platform) in [
            (XCUITestEmitter() as any StudioCodeEmitting, Platform.ios),
            (EspressoEmitter(), .android), (ComposeEspressoEmitter(), .android)
        ] {
            let mapped = try emitter.generateMapped(Self.test(platform))
            // A tap and the check it carries are one entry.
            XCTAssertEqual(mapped.sourceMap.count, Self.operations(platform).count - 1, "\(mapped.sourceMap)")
            XCTAssertTrue(zip(mapped.sourceMap, mapped.sourceMap.dropFirst()).allSatisfy { $0.endLine < $1.startLine })
        }
    }

    // MARK: - Plan field

    func testTheFlagIsWrittenOnlyWhenTrueAndReadWhenAbsent() throws {
        let encoder = JSONEncoder()
        let required = StudioToolOperation(id: "a", tool: "tap_element", optional: false)
        XCTAssertNil(required.optional)
        XCTAssertFalse(try XCTUnwrap(String(bytes: encoder.encode(required), encoding: .utf8)).contains("optional"))
        let optional = required.markingOptional(true)
        let decoded = try JSONDecoder().decode(StudioToolOperation.self, from: encoder.encode(optional))
        XCTAssertTrue(decoded.isOptional)
        XCTAssertTrue(decoded.bindingHelper("dismissPromo()").referencing(["id": "x"]).isOptional)
    }
}

// swiftlint:enable multiline_arguments
