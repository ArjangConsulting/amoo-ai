import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A flow that asked amoo to answer system prompts (`dismiss_system_dialogs`) generates a test that
/// answers "Save Password?" the same way, so it does not depend on the simulator's AutoFill setting.
final class SystemPromptCodegenTests: XCTestCase {
    private func makeTest(
        platform: Platform = .ios,
        answering: Bool,
        context: StudioTestContext? = nil,
        extra: [StudioToolOperation] = []
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Sign In",
            description: "",
            platform: platform,
            steps: [.init(id: "step-1", instruction: "Sign in", expected: "Home")],
            testContext: context,
            compiledPlan: .init(compiler: "session-compiler", compilerVersion: "1", toolOperations: [
                .init(id: "op-1", tool: "tap_element", arguments: ["id": "sign_in.submit"]),
                .init(id: "op-2", tool: "assert_visible", arguments: ["id": "home.title"]),
                .init(id: "op-3", tool: "assert_not_visible", arguments: ["id": "sign_in.submit"]),
                // Waits for existence, so each of the three waits is called and kept.
                .init(id: "op-4", tool: "assert_enabled", arguments: ["id": "home.title", "expected": "true"])
            ] + extra)
        ).answeringSystemDialogs(answering)
    }

    func testWaitsAnswerThePromptAndCompileWithoutWarnings() throws {
        let source = try XCUITestEmitter().generate(makeTest(answering: true)).source

        let answer = "func answerSystemPasswordPrompt(\n"
            + "        onlyWhileItsServiceRuns: Bool = false\n    ) -> Bool {"
        XCTAssertTrue(source.contains(answer), source)
        XCTAssertTrue(source.contains(#"bundleIdentifier: "com.apple.SafariViewService""#), source)
        XCTAssertFalse(source.contains(#"buttons["Save"]"#), "never presses Save")
        for condition in [
            "element.waitForExistence(timeout: timeout ?? defaultTimeout)",
            "element.wait(for: \\.isHittable, toEqual: true, timeout: timeout ?? defaultTimeout)",
            "element.wait(for: \\.exists, toEqual: false, timeout: timeout ?? defaultTimeout)"
        ] {
            let wrapped = XCUITestEmitter.answering(condition, indent: "            ")
            XCTAssertTrue(source.contains("\(wrapped),"), "\(condition)\n\(source)")
            XCTAssertTrue(wrapped.contains("timeout: $0"), wrapped)
        }
        let shortWait = "let first: TimeInterval = answeredFirst ? timeout : min(timeout, 2)"
        XCTAssertTrue(source.contains(shortWait), "looks for a prompt after a short wait")
        XCTAssertTrue(source.contains("XCTContext.runActivity(named: \"Answered"), "an answer shows in the results")
        XCTAssertTrue(source.contains("screenshot.lifetime = .keepAlways"), source)
        XCTAssertTrue(source.contains("for timeout in [2.0, 3.0] {"), "a dropped press is made again")
        XCTAssertTrue(source.contains("guard (try? button.snapshot()) != nil else {"), "a closed prompt is fine")
        XCTAssertTrue(source.contains("(try? prompt.snapshot())?.label"), "naming a closed prompt never fails")
        XCTAssertTrue(source.contains("guard timeout > first else {"), "a short wait looks for a prompt once")
        XCTAssertTrue(
            source.contains("waitAnsweringSystemPrompt(timeout: timeout ?? defaultTimeout, lookFirst: true) {"),
            "a hittability wait looks for a prompt before XCTest evaluates hittability under it"
        )
        XCTAssertTrue(source.contains("answerSystemPasswordPrompt(onlyWhileItsServiceRuns: true)"), source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6, extraArguments: ["-warnings-as-errors"])
    }

    /// SpringBoard draws the Apple Account prompt, and it draws permission alerts too: only a prompt with
    /// a known title is answered, and Settings is never pressed. Safari's view service need not run.
    func testAnAppleAccountPromptInSpringBoardIsAnsweredAndAPermissionAlertIsNot() throws {
        let source = try XCUITestEmitter().generate(makeTest(answering: true)).source

        XCTAssertTrue(source.contains(#"XCUIApplication(bundleIdentifier: "com.apple.springboard")"#), source)
        XCTAssertTrue(source.contains("""
                if onlyWhileItsServiceRuns, service.state == .notRunning || service.state == .unknown {
                    hosts = [springboard]
                }
        """), source)
        for title in ["Apple Account Verification", "Apple Account Required", "Apple ID Verification"] {
            XCTAssertTrue(source.contains("\n                \"\(title)\""), "\(title) is on its own line")
        }
        XCTAssertTrue(
            source.contains(".matching(systemPasswordPromptPredicate(inSpringBoard: host === springboard))"),
            "only a known title matches"
        )
        XCTAssertTrue(source.contains(#"for label in ["Not Now", "Cancel", "No Thanks", "Don't Save"] {"#), source)
        for label in ["Settings", "Allow", "Don't Allow", "Don’t Allow", "OK"] {
            XCTAssertFalse(source.contains("\"\(label)\""), "never presses \(label)")
        }
    }

    /// A sheet still sliding in is not hittable yet: the press waits for it instead of giving up.
    func testAPressWaitsForTheButtonToBecomeHittable() throws {
        let source = try XCUITestEmitter().generate(makeTest(answering: true)).source

        XCTAssertTrue(source.contains("if button.exists && button.isEnabled {"), source)
        XCTAssertTrue(source.contains("button.wait(for: \\.isHittable, toEqual: true, timeout: timeout)"), source)
        XCTAssertFalse(source.contains("button.isHittable"), source)
    }

    /// The harness functions the binding tests call, as a team's base class would provide them.
    private static let harness = """

    extension XCTestCase {
        @MainActor
        func waitAnsweringPrompts(timeout: TimeInterval, lookFirst: Bool, _ condition: (TimeInterval) -> Bool) -> Bool {
            condition(timeout)
        }

        @MainActor
        func dismissSystemPrompt(onlyWhileItsServiceRuns: Bool, in app: XCUIApplication) -> Bool {
            false
        }
    }
    """

    func testABoundWaitAnsweringHelperLeavesNothingPastedAndEachWaitCallsTheHarness() throws {
        let context = StudioTestContext(systemDialogBindings: .init(
            waitAnsweringSystemPrompt: "waitAnsweringPrompts(timeout: {{timeout}}, lookFirst: {{lookFirst}})"
                + " {{condition}}"
        ))
        let source = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source

        XCTAssertFalse(source.contains("func waitAnsweringSystemPrompt("), source)
        XCTAssertFalse(source.contains("func answerSystemPasswordPrompt("), source)
        XCTAssertTrue(source.contains(
            "waitAnsweringPrompts(timeout: timeout ?? defaultTimeout, lookFirst: false)"
                + " { element.waitForExistence(timeout: $0) }"
        ), source)
        XCTAssertTrue(source.contains("lookFirst: true) { element.wait(for: \\.isHittable"), source)
        try CompileVerification.verifySwiftCompiles(source + Self.harness, swiftVersion: 6)
    }

    func testABoundAnswerHelperKeepsTheWaitHelperCallingTheHarness() throws {
        let context = StudioTestContext(systemDialogBindings: .init(
            answerSystemPasswordPrompt: "dismissSystemPrompt(onlyWhileItsServiceRuns: {{onlyWhileItsServiceRuns}},"
                + " in: {{app}})"
        ))
        let source = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source

        XCTAssertTrue(source.contains("func waitAnsweringSystemPrompt("), source)
        XCTAssertFalse(source.contains("func answerSystemPasswordPrompt("), source)
        XCTAssertFalse(source.contains("SafariViewService"), source)
        XCTAssertFalse(source.contains("com.apple.springboard"), source)
        XCTAssertFalse(source.contains("systemPasswordPromptPredicate"), "the bound helper replaces its steps too")
        XCTAssertFalse(source.contains("pressSystemPromptButton"), source)
        XCTAssertTrue(
            source.contains("lookFirst\n            && dismissSystemPrompt(onlyWhileItsServiceRuns: true, in: app)"),
            source
        )
        XCTAssertTrue(source.contains("if dismissSystemPrompt(onlyWhileItsServiceRuns: false, in: app) {"), source)
        XCTAssertFalse(source.contains("\n\n\n"), "no run of blank lines")
        try CompileVerification.verifySwiftCompiles(source + Self.harness, swiftVersion: 6)
    }

    func testABoundWaitReceivesWhetherTheFlowAsked() throws {
        let template = "waitFor({{element}}, timeout: {{timeout}}, answeringPrompts: {{answersSystemPrompts}})"
        let context = StudioTestContext(waitBindings: ["waitForHittability": template])
        let asked = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source
        let quiet = try XCUITestEmitter().generate(makeTest(answering: false, context: context)).source

        XCTAssertTrue(asked.contains("answeringPrompts: true)"), asked)
        XCTAssertTrue(quiet.contains("answeringPrompts: false)"), quiet)
    }

    func testAnUnknownBindingKeyIsAnError() {
        let json = #"{"systemDialogBindings": {"answerSystemPrompt": "x()"}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(StudioTestContext.self, from: Data(json.utf8))) { error in
            XCTAssertTrue("\(error)".contains("answerSystemPrompt"), "\(error)")
        }
    }

    func testAWaitBindingThatDropsTheConditionStopsAFlowThatAsked() throws {
        let context = StudioTestContext(systemDialogBindings: .init(waitAnsweringSystemPrompt: "waitAnswering()"))
        let pipeline = StudioTestGenerationPipeline(emitters: StudioCodeEmitters(ios: XCUITestEmitter()))
        let directory = FileManager.default.temporaryDirectory
        XCTAssertThrowsError(try pipeline.prepare(
            makeTest(answering: true, context: context), contextPath: nil, discoveryDirectory: directory, testName: nil
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("{{condition}}"), error.localizedDescription)
        }
        XCTAssertNoThrow(try pipeline.prepare(
            makeTest(answering: false, context: context), contextPath: nil, discoveryDirectory: directory, testName: nil
        ))
    }

    /// With every wait bound to one that answers prompts itself, nothing in the file calls the prompt
    /// helpers, so they are not pasted.
    func testPromptHelpersNothingCallsAreLeftOut() throws {
        let context = StudioTestContext(waitBindings: [
            "waitForExistence": "waitFor({{element}}, timeout: {{timeout}}, asked: {{answersSystemPrompts}})",
            "waitForHittability": "waitForTap({{element}}, timeout: {{timeout}}, asked: {{answersSystemPrompts}})",
            "waitForAbsence": "waitForGone({{element}}, timeout: {{timeout}}, asked: {{answersSystemPrompts}})"
        ])
        let source = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source

        XCTAssertFalse(source.contains("SystemPrompt"), source)
        XCTAssertFalse(source.contains("SystemPasswordPrompt"), source)
        XCTAssertFalse(source.contains("\n\n\n"), "no run of blank lines")
    }

    /// With every wait bound that way, a scroll that names no element still answers a prompt first, so the helper
    /// it calls stays and only the wait helper goes.
    func testABlindScrollKeepsTheAnswerHelperWhenEveryWaitIsBound() throws {
        let context = StudioTestContext(waitBindings: [
            "waitForExistence": "waitFor({{element}}, timeout: {{timeout}}, asked: {{answersSystemPrompts}})",
            "waitForHittability": "waitFor({{element}}, timeout: {{timeout}}, asked: {{answersSystemPrompts}})",
            "waitForAbsence": "waitFor({{element}}, timeout: {{timeout}}, asked: {{answersSystemPrompts}})",
            "waitForVisibility": "waitFor({{element}}, timeout: {{timeout}}, asked: {{answersSystemPrompts}})"
        ])
        let scroll = StudioToolOperation(id: "op-5", tool: "scroll", arguments: ["direction": "down"])
        let source = try XCUITestEmitter()
            .generate(makeTest(answering: true, context: context, extra: [scroll])).source

        XCTAssertTrue(source.contains("_ = answerSystemPasswordPrompt(onlyWhileItsServiceRuns: true)"), source)
        XCTAssertTrue(source.contains("func answerSystemPasswordPrompt("), source)
        XCTAssertFalse(source.contains("waitAnsweringSystemPrompt"), source)
        let stub = "\n@MainActor func waitFor(_ element: XCUIElement, timeout: TimeInterval, asked: Bool) {}\n"
        try CompileVerification.verifySwiftCompiles(source + stub, swiftVersion: 6)
    }

    /// Removing a bound helper keeps the next helper's doc comment and leaves no run of blank lines.
    func testABoundHelperIsRemovedWithoutItsNeighboursDocComment() throws {
        let context =
            StudioTestContext(waitBindings: ["waitForAbsence": "waitForGone({{element}}, timeout: {{timeout}})"])
        let source = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source

        XCTAssertFalse(source.contains("func waitForAbsence("), source)
        XCTAssertTrue(source.contains("""
            /// Whether `condition` holds within `timeout`, answering an Apple password prompt that covers
        """), source)
        XCTAssertFalse(source.contains("\n\n\n"), "no run of blank lines")
    }

    /// A harness that owns `app` usually declares it `XCUIApplication!`. The answer helper's list of
    /// hosts is typed, so that `app` is unwrapped instead of making the list optional.
    func testTheAnswerCompilesAgainstAHarnessThatOwnsAnImplicitlyUnwrappedApp() throws {
        let context = StudioTestContext(
            baseClass: "OwningUITestCase",
            harnessLaunchesApp: true,
            harnessOwnsApp: true
        )
        let source = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source
        XCTAssertTrue(source.contains("var hosts: [XCUIApplication] = [springboard, app, service]"), source)
        let base = """

        @MainActor
        class OwningUITestCase: XCTestCase {
            var app: XCUIApplication!

            override func setUp() async throws {
                try await super.setUp()
                app = XCUIApplication()
                app.launch()
            }
        }
        """
        try CompileVerification.verifySwiftCompiles(source + base, swiftVersion: 6)
    }

    /// A gesture with no element has no wait before it to answer a prompt, so one is answered first,
    /// as amoo does live; a pull to refresh under "Save Password?" would land on the sheet.
    func testAPromptIsAnsweredBeforeAGestureWithNoElement() throws {
        let gestures: [StudioToolOperation] = [
            .init(id: "op-5", tool: "swipe_in_direction", arguments: ["direction": "down"]),
            .init(id: "op-6", tool: "swipe_in_direction", arguments: [
                "direction": "down", "distance": "400", "duration_ms": "800"
            ])
        ]
        let source = try XCUITestEmitter().generate(makeTest(answering: true, extra: gestures)).source

        let answer = "        _ = answerSystemPasswordPrompt(onlyWhileItsServiceRuns: true)\n"
        XCTAssertTrue(source.contains(answer + "        app.swipeDown()"), source)
        XCTAssertEqual(source.components(separatedBy: answer).count - 1, 2, source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6, extraArguments: ["-warnings-as-errors"])

        let unasked = try XCUITestEmitter().generate(makeTest(answering: false, extra: gestures)).source
        XCTAssertFalse(unasked.contains("answerSystemPasswordPrompt"), unasked)
    }

    func testATestWhoseFlowDidNotAskIsUnchanged() throws {
        let plain = try XCUITestEmitter().generate(makeTest(answering: false)).source
        XCTAssertFalse(plain.contains("answerSystemPasswordPrompt"), plain)
        XCTAssertFalse(plain.contains("waitAnsweringSystemPrompt"), plain)
        XCTAssertFalse(plain.contains("com.apple.springboard"), plain)
    }

    func testTestCommonsWaitsArePrecededByOneThatAnswers() throws {
        let context = StudioTestContext(imports: ["SwiftTestCommonsXCUI"])
        let source = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source

        let preWait = "_ = waitAnsweringSystemPrompt(timeout: timeout ?? defaultTimeout) {\n"
            + "            element.waitForExistence(timeout: $0)\n        }"
        XCTAssertTrue(source.contains("        \(preWait)\n        element.waitToExist(\n"), source)
    }

    /// The repository's wait replaces the pasted or library one that answers, so a wait that answers
    /// comes before each bound call.
    func testEveryBoundWaitIsPrecededByOneThatAnswers() throws {
        for context in [
            StudioTestContext(waitBindings: Self.boundWaits),
            StudioTestContext(imports: ["SwiftTestCommonsXCUI"], waitBindings: Self.boundWaits)
        ] {
            let source = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source
            let lines = source.components(separatedBy: "\n")
            let calls = lines.indices.filter {
                lines[$0].hasPrefix("        waitFor") && lines[$0].contains("Bound(")
            }
            XCTAssertFalse(calls.isEmpty, source)
            for index in calls {
                XCTAssertEqual(lines[index - 1], "        }", source)
                XCTAssertTrue(lines[index - 3].hasPrefix("        _ = waitAnsweringSystemPrompt("), source)
                XCTAssertTrue(lines[index - 2].contains("timeout: $0"), source)
            }
            XCTAssertTrue(source.contains("func waitAnsweringSystemPrompt("), source)
        }
        // A visibility wait's condition is a pasted helper, which the bound wait must not take with it.
        var waits = Self.boundWaits
        waits["waitForVisibility"] = "waitForVisibilityBound({{element}}, timeout: {{timeout}})"
        let source = try XCUITestEmitter().generate(makeTest(
            answering: true,
            context: StudioTestContext(waitBindings: waits),
            extra: [.init(id: "op-5", tool: "assert_visible", arguments: ["label": "Signed in"])]
        )).source
        let stubs = waits.keys.sorted().map {
            "\n@MainActor func \($0)Bound(_ element: XCUIElement, timeout: TimeInterval) {}"
        }.joined()
        try CompileVerification.verifySwiftCompiles(
            source + stubs + "\n", swiftVersion: 6, extraArguments: ["-warnings-as-errors"]
        )
    }

    func testABoundWaitAnswersThroughTheBoundPromptWait() throws {
        let context = StudioTestContext(
            imports: ["SwiftTestCommonsXCUI"],
            waitBindings: Self.boundWaits,
            systemDialogBindings: .init(
                waitAnsweringSystemPrompt: "answering({{timeout}}, {{lookFirst}}) {{condition}}"
            )
        )
        let source = try XCUITestEmitter().generate(makeTest(answering: true, context: context)).source

        XCTAssertTrue(source.contains("_ = answering(5.0, false) { "), source)
        XCTAssertTrue(source.contains("_ = answering(5.0, true) { "), source)
        XCTAssertFalse(source.contains("func waitAnsweringSystemPrompt("), source)
    }

    /// A template that takes the flag answers prompts itself, and a flow that did not ask gets nothing.
    func testABoundWaitThatTakesTheFlagOrAnUnaskedFlowIsLeftAlone() throws {
        let flagged = StudioTestContext(waitBindings: Self.boundWaits.mapValues {
            $0.replacingOccurrences(of: ")", with: ", answering: {{answersSystemPrompts}})")
        })
        let own = try XCUITestEmitter().generate(makeTest(answering: true, context: flagged)).source
        XCTAssertTrue(own.contains("answering: true)"), own)
        XCTAssertFalse(own.contains("_ = waitAnsweringSystemPrompt("), own)

        let unasked = try XCUITestEmitter()
            .generate(makeTest(answering: false, context: StudioTestContext(waitBindings: Self.boundWaits))).source
        XCTAssertFalse(unasked.contains("waitAnsweringSystemPrompt"), unasked)
    }
}

private extension SystemPromptCodegenTests {
    static let boundWaits = Dictionary(uniqueKeysWithValues: [
        "waitForExistence", "waitForHittability", "waitForAbsence"
    ].map { ($0, "\($0)Bound({{element}}, timeout: {{timeout}})") })
}
