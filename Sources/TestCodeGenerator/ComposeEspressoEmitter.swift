import StudioProtocol

// Emits an instrumented Android test that queries Jetpack Compose's semantics tree.
// swiftlint:disable:next type_body_length
public struct ComposeEspressoEmitter: StudioCodeEmitting {
    /// The context `imports` entry that opts a generated test into the shared Compose helpers.
    static let sharedHelpersImport = "io.github.maniramezan.testcommons.compose.*"

    private let useTestCommons: Bool

    /// Creates an emitter. Shared helpers require the KotlinTestCommons `compose` artifact in the
    /// receiving `androidTest` source set.
    /// - Parameter useTestCommons: Whether to import and delegate to the shared helper library
    ///   instead of pasting the scroll helpers into every generated test.
    public init(useTestCommons: Bool = false) {
        self.useTestCommons = useTestCommons
    }

    public func generate(_ test: StudioAuthoredTest) throws -> StudioTestExportResult {
        try VarExpressions.withScope(of: test) {
            try TestCodeGeneratorRelaunch.withScope(of: test) { try generateInScope(test) }
        }
    }

    // SwiftLint measures the generated Kotlin template as Swift function body lines.
    // swiftlint:disable:next function_body_length
    private func generateInScope(_ authored: StudioAuthoredTest) throws -> StudioTestExportResult {
        let planned = OptionalSteps.wrappingExtensionSteps(authored, language: .kotlin)
        // Steps the flow ran before its first launch go before the launch, after the @Before setup.
        let preLaunch = try PreLaunchSteps.emitterSplit(planned, target: "Compose")
        let test = try SelectorPatterns.resolving(ExpectationMerging.merging(preLaunch.test), literal: Self.literal)
        let operations = test.compiledPlan?.toolOperations ?? []
        let (className, baseName) = TestIdentifierNaming.testClass(test.name)
        let methodName = "test\(baseName)"
        let shared = useTestCommons || test.testContext?.useTestCommons == true
            || TestHelperRendering.imports(for: test.testContext).contains(Self.sharedHelpersImport)
        let needsScrollHelper = !shared && operations.contains {
            Self.isUnscopedScroll($0) || $0.tool == StudioTool.scrollToElement.rawValue
        }
        let answers = test.compiledPlan?.dismissSystemDialogs == true
        let unboundBody = try Self.$answersSystemDialogs.withValue(answers) {
            try Self.$tagExpressions.withValue(test.testContext?.selectorExpressions ?? [:]) {
                let statements = try operations.indices.map { index -> String in
                    let next = index + 1 < operations.count ? operations[index + 1] : nil
                    return try Self.statement(
                        for: operations[index],
                        next: next,
                        context: test.testContext,
                        useTestCommons: shared
                    )
                }
                let failing = UncompiledSteps.inserting(
                    into: KotlinStepFunctions.marking(statements, test),
                    operations: operations,
                    plan: test.compiledPlan
                ) { "        org.junit.Assert.fail(\(Self.literal($0)))" }
                return failing.joined(separator: "\n")
            }
        }
        let dialogs = KotlinSystemDialog.finishing(unboundBody, bindings: test.testContext?.systemDialogBindings)
        let body = dialogs.body
        let systemDialogImports = EspressoEmitter.deviceImports(dialogs)
        // Statements sit inside `ActivityScenario.launch { }`, one level deeper than they are
        // emitted. Mirrors EspressoEmitter's launchedBody.
        let launchedBody = body.isEmpty ? "" : KotlinSourceFinishing.withoutRepeatedWaits(
            body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        )
        .map { "    \($0)" }
        .joined(separator: "\n")
        let context = test.testContext
        let classAnnotations = context?.classAnnotations ?? []
        // JUnit inherits `@RunWith`, so a supplied base class or annotation already names the runner.
        let runner = context?.baseClass != nil || classAnnotations.contains { $0.hasPrefix("@RunWith") }
            ? [] : ["@RunWith(AndroidJUnit4::class)"]
        let annotations = (classAnnotations + runner).map { "\($0)\n" }.joined()
        // A base class that provides the app (`harnessOwnsApp`) declares the compose rule itself.
        let ruleDeclaration = context?.harnessOwnsApp == true ? ""
            : "    @get:Rule\n    val composeTestRule = createEmptyComposeRule()\n"
        let launch = Self.launchBlock(
            body: launchedBody,
            wrapper: context?.launchWrapper,
            environment: LaunchPlacement.environment(for: test)
        )
        let contextImports = TestHelperRendering.imports(for: test.testContext)
            .map { "import \($0)" }
            .joined(separator: "\n")
        let baseClass = test.testContext?.baseClass.map { " : \($0)" } ?? ""
        let nativeStateImports = operations.contains { [
            StudioTool.assertSelected,
            .assertChecked,
            .assertStateDescription
        ]
        .map(\.rawValue).contains($0.tool)
        }
            ? "\nimport androidx.compose.ui.semantics.getOrNull"
            + "\nimport androidx.compose.ui.test.assert"
            + "\nimport androidx.compose.ui.test.isOn"
            + "\nimport androidx.compose.ui.test.isToggleable" : ""
        let ancestorImport = body.contains("hasAnyAncestor(")
            ? "\nimport androidx.compose.ui.test.hasAnyAncestor" : ""
        let gestureImports = Self.gestureImports(operations)
        // In shared mode the scroll helpers (the only users of SemanticsActions, SemanticsNodeInteraction
        // and performSemanticsAction) come from the library; native state assertions still use
        // semantics inline, so their imports stay in both modes.
        let semanticsImports = shared
            ? (nativeStateImports.isEmpty
                ? ""
                : "\nimport androidx.compose.ui.semantics.SemanticsProperties"
                + "\nimport androidx.compose.ui.test.SemanticsMatcher"
                + nativeStateImports
                + "\n")
            : "import androidx.compose.ui.semantics.SemanticsActions"
            + "\nimport androidx.compose.ui.semantics.SemanticsProperties\(nativeStateImports)"
            + "\nimport androidx.compose.ui.test.SemanticsMatcher"
            + "\nimport androidx.compose.ui.test.SemanticsNodeInteraction\n"
        let semanticsActionImport = shared ? "" : "import androidx.compose.ui.test.performSemanticsAction\n"
        let sharedImports = Self.bodyImports(body, shared: shared, existing: semanticsImports)

        let source = """
        import android.app.Activity
        import android.content.Intent\(gestureImports)
        \(semanticsImports)import androidx.compose.ui.test.assertIsDisplayed
        import androidx.compose.ui.test.assertIsEnabled\(EnabledAssertion.composeImport(body: body))
        import androidx.compose.ui.test.assertTextContains
        import androidx.compose.ui.test.ComposeTimeoutException
        import androidx.compose.ui.test.assertTextEquals
        import androidx.compose.ui.test.hasContentDescription\(ancestorImport)
        import androidx.compose.ui.test.hasTestTag
        import androidx.compose.ui.test.hasText
        import androidx.compose.ui.test.isFocused
        import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
        import androidx.compose.ui.test.onRoot
        import androidx.compose.ui.test.performScrollTo
        import androidx.compose.ui.test.performClick
        import androidx.compose.ui.test.performScrollToNode
        \(semanticsActionImport)import androidx.compose.ui.test.performTextInput
        import androidx.compose.ui.test.performTextReplacement
        import androidx.compose.ui.test.performTouchInput
        import androidx.compose.ui.test.swipeDown
        import androidx.compose.ui.test.swipeLeft
        import androidx.compose.ui.test.swipeRight
        import androidx.compose.ui.test.swipeUp
        import androidx.test.core.app.ActivityScenario
        import androidx.test.espresso.Espresso.pressBack
        import androidx.test.ext.junit.runners.AndroidJUnit4
        import androidx.test.platform.app.InstrumentationRegistry
        import org.junit.Rule
        import org.junit.Test
        import org.junit.runner.RunWith\(sharedImports)\(systemDialogImports)\(
            contextImports.isEmpty ? "" : "\n\(contextImports)"
        )

        /**
         * Generated by amoo from the test plan "\(test.name)". Edit freely — this file has no
         * dependency on amoo or the companion apps once generated.
         */
        \(annotations)class \(className)\(baseClass) {
        \(ruleDeclaration)\(needsScrollHelper ? Self.scrollHelper + "\n" : "")\(
            (dialogs.helpers.map { $0 + "\n" } ?? "") + ComposeNodeHelpers.source(body: body)
                + (shared ? "" : Self.selectedCountHelper(body: body)) + AppSwitching.kotlinHelpers(body: body)
                + KotlinOptionalStep.helper(preLaunch.statements + body)
        )
            @Test
            fun \(methodName)() {
        \(preLaunch.statements)\(launch)
            }
        }
        """
        let packageLine = context?.kotlinPackage.map { "package \($0)\n\n" } ?? ""
        let finished = try KotlinSourceFinishing.applyingExtensionCode(test.extensionCode, to: source)
        return try GeneratedFileLength.checked(StudioTestExportResult(
            fileName: "\(className).kt",
            source: KotlinSourceFinishing.styled(packageLine + finished, for: test, preLaunchNames: preLaunch.declared)
        ), for: test)
    }

    static let indent = "        "

    private static func isUnscopedScroll(_ operation: StudioToolOperation) -> Bool {
        operation.tool == StudioTool.scroll.rawValue
            && operation.arguments["element_id"] == nil
            && operation.arguments["element_label"] == nil
    }

    /// Emitted once when an unscoped `scroll` is present.
    ///
    /// `performScrollToNode` (the value path — when the recorded step after the scroll targets an
    /// element) and `ScrollBy` (the fallback) are both semantics-driven, so neither depends on the
    /// scroll node's bounds — a LazyColumn's scroll node can report a zero-size rect, which makes a
    /// `performTouchInput` swipe a silent no-op. The container is chosen by scroll axis, largest by
    /// area, so a nested horizontal carousel never absorbs a vertical scroll.
    private static let scrollHelper: String = {
        let raw = """
        private fun scrollContainer(vertical: Boolean): SemanticsNodeInteraction {
            composeTestRule.waitForIdle()
            val axisKey = if (vertical) {
                SemanticsProperties.VerticalScrollAxisRange
            } else {
                SemanticsProperties.HorizontalScrollAxisRange
            }
            val targetId = composeTestRule
                .onAllNodes(SemanticsMatcher.keyIsDefined(axisKey), useUnmergedTree = true)
                .fetchSemanticsNodes()
                .filter { it.config.contains(SemanticsActions.ScrollBy) }
                .maxByOrNull { it.boundsInRoot.width * it.boundsInRoot.height }
                ?.id
                ?: error("No scrollable node on the current screen for the requested axis")
            return composeTestRule.onNode(
                SemanticsMatcher("scroll container id=" + targetId) { it.id == targetId },
                useUnmergedTree = true
            )
        }

        private fun scrollByViewport(vertical: Boolean, forward: Boolean) {
            val viewport = composeTestRule.onRoot().fetchSemanticsNode().boundsInRoot
            val extent = (if (vertical) viewport.height else viewport.width).takeIf { it > 0f } ?: 2000f
            val delta = if (forward) extent * 0.8f else -extent * 0.8f
            scrollContainer(vertical).performSemanticsAction(SemanticsActions.ScrollBy) {
                if (vertical) it(0f, delta) else it(delta, 0f)
            }
            composeTestRule.waitForIdle()
        }
        """
        return raw.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : "    \($0)" }
            .joined(separator: "\n")
    }()

    // A direct switch keeps the supported Studio-tool-to-Compose mapping auditable in one place.
    // Exhaustive tool rendering is clearer as one switch than as disconnected partial mappings.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func requiredStatement(
        for operation: StudioToolOperation,
        next: StudioToolOperation?,
        context: StudioTestContext?,
        useTestCommons: Bool
    ) throws -> String {
        if let lines = StudioExtensionCode.lines(of: operation) {
            return lines.map { "\(indent)\($0)" }.joined(separator: "\n")
        }
        if let helper = try TestHelperRendering.call(for: operation, context: context, literal: literal) {
            return "\(indent)\(helper)"
        }
        guard let tool = StudioTool(rawValue: operation.tool) else {
            throw TestCodeGeneratorError.unsupportedTool(operation.tool)
        }
        // No `default`: adding a StudioTool case must fail to compile here until it is handled.
        switch tool {
        case .tapElement:
            try AndroidTapPosition.refuse(operation)
            let target = try guardedNode(operation, shared: useTestCommons)
            return "\(target.wait)\n\(indent)\(target.node).assertIsDisplayed().performClick()"
        case .setText:
            guard let value = operation.arguments["value"] else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "value")
            }
            let target = try ComposeNodeHelpers.textInput(
                guardedNode(operation, shared: useTestCommons), operation, shared: useTestCommons
            )
            return "\(target.wait)\n\(indent)\(target.node)"
                + ".assertIsDisplayed().performTextReplacement(\(literal(value)))"
        case .typeText:
            guard let text = operation.arguments["text"] else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "text")
            }
            let wait = try waitForNodePresent("isFocused()", timeout: timeoutMilliseconds(for: operation))
            return "\(wait)\n\(indent)composeTestRule.onNode(isFocused()).performTextInput(\(literal(text)))"
        case .swipeInDirection, .scroll:
            // GestureDirection inverts scroll for us — see its documentation for why.
            let geometry = try SwipeGeometry.onAndroid(operation, target: "Compose")
            let gesture = try gesture(for: operation)
            let touch = geometry?.composeTouchInput ?? "\(gesture)()"
            if operation.arguments["element_id"] != nil || operation.arguments["element_label"] != nil {
                let target = try guardedNode(
                    operation,
                    idKey: "element_id",
                    labelKey: "element_label",
                    shared: useTestCommons
                )
                return "\(target.wait)\n\(indent)\(target.node)"
                    + ".assertIsDisplayed().performTouchInput { \(touch) }"
            }
            if tool == .scroll {
                let receiver = useTestCommons ? "composeTestRule." : ""
                // A coordinate swipe (on the root or on the scroll node) is unreliable in Compose:
                // it is not routed into the nested-scroll system from the root, and a LazyColumn's
                // scroll node can report zero bounds, making the gesture a no-op. Scroll via
                // semantics instead. `gesture` is the inverted swipe direction, so swipeUp/swipeLeft
                // mean "scroll forward".
                let vertical = gesture == "swipeUp" || gesture == "swipeDown"
                let forward = gesture == "swipeUp" || gesture == "swipeLeft"
                if let next, let target = try? Self.lookAheadMatcher(for: next) {
                    // A recorded scroll almost always exists to bring the next step's target on
                    // screen — scroll exactly until it is, which needs no distance guess. The wait is
                    // for the next step's target, so its budget applies unless the scroll has its own.
                    let budget = operation.arguments["timeout_ms"] == nil ? next : operation
                    return try retriedScrollToNode(target, receiver: receiver, vertical: vertical, budget: budget)
                }
                return "\(indent)\(receiver)scrollByViewport(vertical = \(vertical), forward = \(forward))"
            }
            return "\(indent)composeTestRule.onRoot().performTouchInput { \(touch) }"
        case .drag:
            return try dragStatement(for: operation)
        case .pinch:
            return try pinchStatement(for: operation)
        case .waitForElement:
            return try waitForNodePresent(
                semanticsMatcher(operation),
                timeout: timeoutMilliseconds(for: operation),
                tagged: isTagged(operation)
            )
        case .assertVisible:
            let target = try guardedNode(operation, shared: useTestCommons)
            return "\(target.wait)\n\(indent)\(target.node).assertIsDisplayed()"
        case .assertNotVisible:
            // Poll until no node matches, so a control that is still animating out at the moment the
            // step runs does not fail the assertion. In a Compose tree an off-screen node in a lazy
            // container is already absent from the semantics tree, so this also covers "scrolled away".
            return try waitForNodeAbsent(
                semanticsMatcher(operation),
                timeout: timeoutMilliseconds(for: operation),
                shared: useTestCommons,
                tagged: isTagged(operation)
            )
        case .assertText:
            guard let expected = operation.arguments["value"] ?? operation.arguments["expected"] else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "value")
            }
            let target = try guardedNode(operation)
            return "\(target.wait)\n\(indent)\(target.node).assertTextEquals(\(literal(expected)))"
        case .assertValue:
            let exact = operation.arguments["value"] ?? operation.arguments["expected"]
            guard let expected = exact ?? operation.arguments["contains"] else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "value")
            }
            let target = try guardedNode(operation)
            let assertion = exact == nil ? "assertTextContains" : "assertTextEquals"
            return "\(target.wait)\n\(indent)\(target.node).\(assertion)(\(literal(expected)))"
        case .scrollToElement:
            // A lazy list never composes an item that is off screen, so waiting for the node first
            // times out before any scroll, and `performScrollTo()` only reaches composed nodes. Scroll
            // the container until the node exists, as amoo pages the list, then wait for it.
            let direction = operation.arguments["direction"]?.lowercased()
            let vertical = direction != "left" && direction != "right"
            let receiver = useTestCommons ? "composeTestRule." : ""
            let target = try guardedNode(operation, shared: useTestCommons)
            let matcher = try semanticsMatcher(operation)
            let scroll = try retriedScrollToNode(matcher, receiver: receiver, vertical: vertical, budget: operation)
            return "\(scroll)\n\(target.wait)\n\(indent)\(target.node).assertIsDisplayed()"
        case .assertSelected, .assertChecked, .assertStateDescription:
            let target = try guardedNode(operation)
            let state: String
            if tool == .assertStateDescription {
                let exact = operation.arguments["value"] ?? operation.arguments["expected"]
                guard let expected = exact ?? operation.arguments["contains"] else {
                    throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "expected")
                }
                if exact != nil {
                    state = "SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, \(literal(expected)))"
                } else {
                    state = "SemanticsMatcher(\(literal("stateDescription contains " + expected))) { "
                        + "it.config.getOrNull(SemanticsProperties.StateDescription)"
                        + "?.contains(\(literal(expected))) == true }"
                }
            } else {
                let expected = try SelectedAssertion.expectation(operation)
                if tool == .assertSelected {
                    state = "SemanticsMatcher.expectValue(SemanticsProperties.Selected, \(expected))"
                } else {
                    // Checked is a toggle state of On; unchecked is any other toggle state, so a node
                    // without one matches neither.
                    state = expected ? "isOn()" : "isToggleable() and !isOn()"
                }
            }
            return try stateCheck("\(target.node).assert(\(state))", after: target.wait, for: operation)
        case .assertSelectedCount:
            return try selectedCountStatement(for: operation, shared: useTestCommons)
        case .assertEnabled:
            let target = try guardedNode(operation)
            let assertion = try EnabledAssertion.composeAssertion(operation)
            return try stateCheck("\(target.node).\(assertion)", after: target.wait, for: operation)
        case .takeScreenshot:
            return "\(indent)// take_screenshot: capture through the Android test runner when needed"
        case .relaunchApplication:
            let lines = try TestCodeGeneratorRelaunch.statements(
                for: operation, context: context, language: .kotlin, literal: literal
            )
            return lines.map { "        \($0)" }.joined(separator: "\n")
        case .terminateApplication:
            throw TestCodeGeneratorRelaunch.terminateUnsupported
        case .pressBack:
            // The one Espresso call here, and the only one another app's "isn't responding" dialog stops.
            return answersSystemDialogs ? "\(indent)answeringSystemDialog { pressBack() }" : "\(indent)pressBack()"
        case .dismissKeyboard:
            return try KeyboardDismissal
                .composeStatement(operation, indent: indent, context: context, dialogs: answersSystemDialogs)
        case .pressHome: return "\(indent)\(AppSwitching.kotlinPressHome)"
        case .activateApplication: return "\(indent)\(AppSwitching.kotlinActivate)"
        }
    }

    /// The semantics matcher for the element `next` acts on, when `next` is a step that targets one
    /// by id / label / text — used to turn a preceding `scroll` into a `performScrollToNode`. Steps
    /// with no positive target (a bare gesture, `press_back`, `assert_not_visible`, …) return nil so
    /// the scroll falls back to a distance-based `ScrollBy`.
    private static func lookAheadMatcher(for next: StudioToolOperation) throws -> String {
        let scrollToTargets = Set(
            [
                StudioTool.tapElement,
                .setText,
                .assertVisible,
                .assertText,
                .assertValue,
                .assertEnabled,
                .waitForElement
            ]
            .map(\.rawValue)
        )
        guard scrollToTargets.contains(next.tool) else {
            throw TestCodeGeneratorError.unsupportedTool(next.tool)
        }
        return try semanticsMatcher(next)
    }

    /// The context's `selectorExpressions` for the test being emitted: recorded test tag to the
    /// repository's own constant (`"home.title"` to `TestTags.Home.title`). Task-local because every
    /// statement builder is static and reaches the matcher several calls down.
    @TaskLocal static var tagExpressions: [String: String] = [:]

    /// Whether the flow asked amoo to answer system dialogs (`dismiss_system_dialogs`), so `pressBack()`
    /// answers another app's "isn't responding" dialog (see `KotlinSystemDialog`). Task-local for the
    /// same reason as `tagExpressions`.
    @TaskLocal static var answersSystemDialogs = false

    /// A mapped tag is emitted as the repository's expression, so a renamed tag breaks the build
    /// instead of the test run. An unmapped one stays the recorded string literal.
    static func testTag(_ id: String) -> String {
        tagExpressions[id] ?? literal(id)
    }

    /// Every selector field is a constraint, so the node must satisfy all of them, and sit below the
    /// `parent_id` node when one is given.
    static func semanticsMatcher(
        _ operation: StudioToolOperation,
        idKey: String = "id",
        labelKey: String = "label",
        containsTextKey: String = "contains_text"
    ) throws -> String {
        var constraints: [String] = []
        if let id = operation.arguments[idKey] {
            constraints.append("hasTestTag(\(testTag(id)))")
        }
        if let label = operation.arguments[labelKey] {
            // amoo's Android label is a node's text or its content description, whichever it carries:
            // a Compose Text has no content description, an Icon no text.
            constraints.append("(hasText(\(literal(label))) or hasContentDescription(\(literal(label))))")
        }
        if let text = operation.arguments[containsTextKey] {
            constraints.append("hasText(\(literal(text)), substring = true)")
        }
        guard constraints.isEmpty == false else {
            throw TestCodeGeneratorError.missingArgument(
                tool: operation.tool, argument: "id, label, or contains_text"
            )
        }
        if let parent = operation.arguments["parent_id"], !parent.isEmpty {
            constraints.append("hasAnyAncestor(hasTestTag(\(testTag(parent))))")
        }
        return constraints.joined(separator: " and ")
    }

    static func timeoutMilliseconds(for operation: StudioToolOperation) throws -> Int64 {
        guard let raw = operation.arguments["timeout_ms"] else { return 5000 }
        guard let value = Int64(raw), value > 0 else {
            throw TestCodeGeneratorError.invalidArgument(tool: operation.tool, argument: "timeout_ms", value: raw)
        }
        return value
    }

    static func literal(_ value: String) -> String {
        EspressoEmitter.literal(value)
    }

    /// Compose's touch-injection gesture name for this operation's direction.
    private static func gesture(for operation: StudioToolOperation) throws -> String {
        guard let raw = operation.arguments["direction"] else {
            throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "direction")
        }
        let direction = try GestureDirection.gestureDirection(for: operation.tool, rawDirection: raw)
        switch direction {
        case .up: return "swipeUp"
        case .down: return "swipeDown"
        case .left: return "swipeLeft"
        case .right: return "swipeRight"
        }
    }
}
