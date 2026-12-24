// swiftlint:disable multiline_arguments
import StudioProtocol

// Emits an XCTestCase driving `XCUIApplication` directly — no amoo companion app involved at run time.
// swiftlint:disable:next type_body_length
public struct XCUITestEmitter: StudioCodeEmitting {
    private let useTestCommons: Bool
    let target: Target

    /// Creates an emitter. Shared helpers require SwiftTestCommonsXCUI in the receiving UI-test target.
    /// - Parameters:
    ///   - useTestCommons: Whether to import and delegate to the shared helper library.
    ///   - target: The OS the test runs on; `.macos` emits pointer and scroll-wheel input.
    public init(useTestCommons: Bool = false, target: Target = .ios) {
        self.useTestCommons = useTestCommons
        self.target = target
    }

    public func generate(_ test: StudioAuthoredTest) throws -> StudioTestExportResult {
        let shared = useTestCommons || test.testContext?.useTestCommons == true
            || TestHelperRendering.imports(for: test.testContext).contains(Self.testCommonsModule)
        return try Self.$usesTestCommons.withValue(shared) {
            try VarExpressions.withScope(of: test) {
                try TestCodeGeneratorRelaunch.withScope(of: test) {
                    try Self.withPromptScope(of: test) { try generateInScope(test) }
                }
            }
        }
    }

    // SwiftLint measures the generated XCTest helper template as Swift function body lines.
    // swiftlint:disable:next function_body_length
    private func generateInScope(_ authored: StudioAuthoredTest) throws -> StudioTestExportResult {
        let planned = OptionalSteps.wrappingExtensionSteps(authored, language: .swift)
        let placement = try Self.preLaunchPlacement(planned)
        let preLaunch = placement.split
        let test = try SelectorPatterns.resolving(ExpectationMerging.merging(preLaunch.test), literal: Self.literal)
        let operations = test.compiledPlan?.toolOperations ?? []
        try Self.checkTarget(target, supports: test)
        let (className, baseName) = TestIdentifierNaming.testClass(test.name)
        let methodName = "test\(baseName)"
        var localNames = try LocalNameAllocator(for: test.testContext)
        var lookups = [String: String]()
        let statements = try UncompiledSteps.inserting(
            into: operations.map {
                try Self.statement(
                    for: $0, context: test.testContext, localNames: &localNames, lookups: &lookups, target: target
                )
            },
            operations: operations,
            plan: test.compiledPlan
        ) { "        XCTFail(\(Self.literal($0)))" }
        var body = Self.inliningWaitOnlyLookups(
            Self.collapsingRepeatedWaits(statements.joined(separator: "\n")), numbered: localNames.numbered
        )
        let extensionCode = test.extensionCode ?? StudioExtensionCode()
        let imports = TestHelperRendering.imports(for: test.testContext)
        let contextImports = (imports + extensionCode.imports.filter { !imports.contains($0) })
            .map { "import \($0)" }
            .joined(separator: "\n")
        // The emitter launches unless the context declares that the harness already does. Naming a
        // base class is not that declaration — see `StudioTestContext.harnessLaunchesApp`. The
        // overrides chain to super either way, or a supplied base class's own setUp never runs.
        let baseClass = test.testContext?.baseClass ?? "XCTestCase"
        let appFactory = test.testContext?.appFactory ?? "XCUIApplication()"
        let launchConfiguration = Self.launchConfiguration(for: test)
        // Steps the flow ran before its first launch go right before it, after the extensions' setup.
        let launch =
            test.testContext?.harnessLaunchesApp == true
                ? "" : "\n\(launchConfiguration)\(preLaunch.statements)        app.launch()"

        let (idiomImport, idiomGuard) = Self.idiomGuard(for: test.testContext)
        // XCTest's synchronous `setUpWithError` / `tearDownWithError` are nonisolated, and an override
        // inherits the isolation of the method it overrides, not of the main-actor members: it would
        // touch `app` from a nonisolated context (a warning in Swift 6 mode), and wrapping the body
        // in `MainActor.assumeIsolated` is rejected as "sending 'self'". XCTest's async `setUp()` /
        // `tearDown()` are main-actor isolated, so the setup and teardown work lives there, and a
        // custom base class's own synchronous pair keeps running untouched. A context that declares
        // `synchronousLifecycle` (a harness whose async teardown traps) gets the synchronous pair.
        let asyncLifecycle = test.testContext?.synchronousLifecycle != true
        let lifecycleCode = try placement.lifecycleCode(extensionCode, test: planned, asyncLifecycle: asyncLifecycle)
        try Self.checkExtensionLifecycle(lifecycleCode, asyncLifecycle: asyncLifecycle, context: test.testContext)
        // Extension setup runs before the launch, so the app starts against what it set up.
        let extensionSetUp = lifecycleCode.setUp.map { "\n        \($0)" }.joined()
        let setUpBody = "        continueAfterFailure = false\(idiomGuard)\(extensionSetUp)\(launch)"
        let lifecycle = placement.hookOverride(setUpLines: extensionCode.setUp) + Self.lifecycleSource(
            asyncLifecycle: asyncLifecycle,
            context: test.testContext,
            setUpBody: setUpBody,
            tearDownLines: extensionCode.tearDown
        )
        let members = extensionCode.members
            .map { member in member.split(separator: "\n", omittingEmptySubsequences: false).map { "    \($0)" } }
            .map { $0.joined(separator: "\n") + "\n" }
            .joined()
        let testEffects = extensionCode.requiresAsync ? "async throws" : "throws"
        // A body over the context's limit calls step functions; what they hold still decides the helpers.
        var steps: StepFunctions?
        // Measured as the file will hold it, wrapped to `maxLineLength`.
        if let limit = test.testContext?.codeStyle?.maxBodyLines, Self.lineCount(body, wrappedAt: test) > limit {
            steps = try Self.stepFunctions(operations, test: test, limit: limit, effects: testEffects, target: target)
        }
        let statementsText = steps.map { "\($0.calls)\n\($0.statements)" } ?? body
        body = steps?.calls ?? body
        let stepDeclarations = steps.map { "\n\n\($0.declarations)" } ?? ""
        let selectionHelper = Self.pasted(
            Self.bodyDrivenHelpers(statementsText, context: test.testContext, target: target)
                + Self.optionalStepHelpers(statementsText + preLaunch.statements),
            context: test.testContext
        )

        var source = """
        import XCTest\(idiomImport)\(contextImports.isEmpty ? "" : "\n\(contextImports)")

        /// Generated by amoo from the test plan "\(test.name)". Edit freely — this file has no
        /// dependency on amoo or the companion apps once generated.
        @MainActor
        final class \(className): \(baseClass) {
            private let defaultTimeout: TimeInterval = 5
        \(members)    private lazy var app = \(appFactory)

            \(lifecycle)

            private func waitForExistence(
                _ element: XCUIElement,
                named name: String = "Element",
                timeout: TimeInterval? = nil,
                file: StaticString = #filePath,
                line: UInt = #line
            ) {
                XCTAssertTrue(
                    element.waitForExistence(timeout: timeout ?? defaultTimeout),
                    "\\(name) did not exist before the timeout.\\n\\(element.debugDescription)",
                    file: file,
                    line: line
                )
            }

            private func waitForHittability(
                _ element: XCUIElement,
                named name: String = "Element",
                timeout: TimeInterval? = nil,
                file: StaticString = #filePath,
                line: UInt = #line
            ) {
                XCTAssertTrue(
                    element.wait(for: \\.isHittable, toEqual: true, timeout: timeout ?? defaultTimeout),
                    "\\(name) was not visible and hittable before the timeout.\\n\\(element.debugDescription)",
                    file: file,
                    line: line
                )
            }

            private func waitForAbsence(
                _ element: XCUIElement,
                named name: String = "Element",
                timeout: TimeInterval? = nil,
                file: StaticString = #filePath,
                line: UInt = #line
            ) {
                XCTAssertTrue(
                    element.wait(for: \\.exists, toEqual: false, timeout: timeout ?? defaultTimeout),
                    "\\(name) still existed after the timeout.\\n\\(element.debugDescription)",
                    file: file,
                    line: line
                )
            }

        \(Self.inputHelpers(for: target))

        \(selectionHelper)    func \(methodName)() \(testEffects) {
        \(body)
            }\(stepDeclarations)
        }
        """
        if useTestCommons || test.testContext?.useTestCommons == true
            || TestHelperRendering.imports(for: test.testContext).contains(Self.testCommonsModule) {
            if !source.contains("import \(Self.testCommonsModule)") {
                source = "import \(Self.testCommonsModule)\n" + source
            }
            let start = source.range(of: "    private func waitForExistence(")!
            let end = source.range(of: "    private func replaceText(")!
            source.replaceSubrange(start.lowerBound ..< end.lowerBound, with: Self.testCommonsWaits)
            // No teardown override (a harness that owns the app attaches its own) means no block to replace.
            if let attachmentStart = source.range(of: "            let screenshot = XCTAttachment"),
               let attachmentEnd = source.range(of: "            add(hierarchy)") {
                source.replaceSubrange(
                    attachmentStart.lowerBound ..< attachmentEnd.upperBound,
                    with: "            app.attachDiagnostics(named: \"Failure\")"
                )
            }
        }
        if statementsText.contains("scrollToElement("), test.testContext?.waitBindings["scrollToElement"] == nil,
           let helpers = source.range(of: "    private func replaceText(") {
            source.insert(
                contentsOf: Self.pasted(Self.scrollToElementHelper, context: test.testContext), at: helpers.lowerBound
            )
        }
        source = Self.answeringSystemPrompts(source, test: test)
        source = Self.applyingHarness(to: source, context: test.testContext, requirements: test.requirements)
        source = Self.applyingIsolation(
            to: source, context: test.testContext, members: members, preLaunchHook: placement.hook
        )
        source = Self.movingHelpersToExtension(
            source, className: className, members: members, stepFunctions: steps?.names ?? []
        )
        source = UnusedHelpers.removingSwift(from: source)
        source = Self.wrapped(source, for: test)
        return try GeneratedFileLength.checked(
            StudioTestExportResult(fileName: "\(className).swift", source: source + "\n"), for: test
        )
    }

    static let indent = "        "

    /// The statements `operation` becomes: an optional one's in a block that fails nothing.
    static func statement(
        for operation: StudioToolOperation,
        context: StudioTestContext?,
        localNames: inout LocalNameAllocator,
        lookups: inout [String: String],
        target: Target = .ios
    ) throws -> String {
        operation.isOptional
            ? try optionalStatement(
                for: operation, context: context, localNames: localNames, lookups: &lookups, target: target
            )
            : try requiredStatement(
                for: operation, context: context, localNames: &localNames, lookups: &lookups, target: target
            )
    }

    // A direct switch keeps the supported Studio-tool-to-XCUITest mapping auditable in one place.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func requiredStatement(
        for operation: StudioToolOperation,
        context: StudioTestContext?,
        localNames: inout LocalNameAllocator,
        lookups: inout [String: String],
        target: Target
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
        if let call = try assertionCall(
            operation, context: context, localNames: &localNames, lookups: &lookups
        ) {
            return call
        }
        if target == .macos,
           let call = try macStatement(
               for: operation, tool: tool, context: context, localNames: &localNames, lookups: &lookups
           ) {
            return call
        }
        // No `default`: adding a StudioTool case must fail to compile here until it is handled.
        switch tool {
        case .tapElement:
            let (_, variable, declaration) = try lookup(
                operation, context: context, localNames: &localNames, lookups: &lookups
            )
            return try """
            \(declaration)
            \(indent)\(waitCall(.hittability, variable, operation, context: context))
            \(indent)\(variable).tap()
            """

        case .setText:
            guard let value = operation.arguments["value"] else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "value")
            }
            let field = try optionalFieldGuard(operation, context: context, lookups: lookups)
            let (_, variable, declared) = try lookup(
                operation, context: context, localNames: &localNames, lookups: &lookups,
                element: textInputElement(operation, context: context, lookups: lookups)
            )
            let declaration = field + declared
            if target == .ios, let call = try testCommonsReplaceText(operation, variable: variable, context: context) {
                // The library's wait fails the test, so an optional step looks for the field first.
                let wait = try rendersOptionalStep
                    ? "\n\(indent)\(waitCall(.hittability, variable, operation, context: context))" : ""
                return "\(declaration)\(wait)\n\(indent)\(call)"
            }
            return try """
            \(declaration)
            \(indent)\(waitCall(.hittability, variable, operation, context: context))
            \(indent)replaceText(in: \(variable), with: \(literal(value)))
            """

        case .typeText:
            guard let text = operation.arguments["text"] else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "text")
            }
            return "\(indent)app.typeText(\(literal(text)))"

        case .swipeInDirection:
            let geometry = try SwipeGeometry(operation)
            let gesture = try gesture(for: operation)
            guard operation.arguments["element_id"] != nil || operation.arguments["element_label"] != nil else {
                return "\(indent)" + (geometry?.xcuiTestCall(on: nil) ?? "app.\(gesture)()")
            }
            // Same lookup as every other element step, so a swipe on an element a previous step
            // already bound reuses that variable and honours the context's selector expressions.
            let (_, variable, declaration) = try lookup(
                operation,
                context: context,
                localNames: &localNames,
                lookups: &lookups,
                idKey: "element_id",
                labelKey: "element_label"
            )
            return try """
            \(declaration)
            \(indent)\(waitCall(.hittability, variable, operation, context: context))
            \(indent)\(geometry?.xcuiTestCall(on: variable) ?? "\(variable).\(gesture)()")
            """

        case .scrollToElement:
            return try scrollToElementStatement(
                for: operation, context: context, localNames: &localNames, lookups: &lookups
            )

        case .scroll:
            // GestureDirection inverts scroll for us — see its documentation for why.
            return try "\(indent)app.\(gesture(for: operation))()"

        case .drag, .pinch:
            return try gestureStatement(for: operation, context: context, localNames: &localNames, lookups: &lookups)

        case .waitForElement, .assertVisible:
            return try waitStatement(
                for: operation,
                exists: true,
                context: context,
                localNames: &localNames,
                lookups: &lookups
            )

        case .assertNotVisible:
            return try waitStatement(
                for: operation,
                exists: false,
                context: context,
                localNames: &localNames,
                lookups: &lookups
            )

        case .assertEnabled:
            let expected = try EnabledAssertion.expectation(operation)
            let (_, variable, declaration) = try lookup(
                operation, context: context, localNames: &localNames, lookups: &lookups
            )
            let timeout = try timeoutExpression(operation, context: context)
            let enabledWait = try stateWait(
                .enabled, variable, expected: "\(expected)", timeout: timeout, context: context
            )
            return try """
            \(declaration)
            \(indent)\(presenceWait(variable, operation, context: context))
            \(indent)\(enabledWait)
            """

        case .assertChecked, .assertStateDescription:
            throw TestCodeGeneratorError.unsupportedAssertion(
                tool: operation.tool, emitter: "XCUITest",
                reason: "XCTest does not expose this Android native property; value/selection are not substitutes."
            )

        case .assertSelected:
            let expected = try SelectedAssertion.expectation(operation)
            let (_, variable, declaration) = try lookup(
                operation, context: context, localNames: &localNames, lookups: &lookups
            )
            let timeout = try timeoutExpression(operation, context: context)
            let selectionWait = try stateWait(
                .selection, variable, expected: "\(expected)", timeout: timeout, context: context
            )
            return try """
            \(declaration)
            \(indent)\(presenceWait(variable, operation, context: context))
            \(indent)\(selectionWait)
            """

        case .assertSelectedCount:
            return try selectedCountStatement(for: operation, context: context, localNames: &localNames)

        case .assertText:
            guard let expected = operation.arguments["value"] ?? operation.arguments["expected"] else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "value")
            }
            let (_, variable, declaration) = try lookup(
                operation, context: context, localNames: &localNames, lookups: &lookups
            )
            return try """
            \(declaration)
            \(indent)\(presenceWait(variable, operation, context: context))
            \(indent)XCTAssertEqual(\(variable).label, \(literal(expected)))
            """

        case .assertValue:
            let exact = operation.arguments["value"] ?? operation.arguments["expected"]
            let substring = operation.arguments["contains"]
            guard exact != nil || substring != nil else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "value")
            }
            let (_, variable, declaration) = try lookup(
                operation, context: context, localNames: &localNames, lookups: &lookups
            )
            let assertion = if let exact {
                "XCTAssertEqual(\(variable).value as? String, \(literal(exact)))"
            } else {
                "XCTAssertTrue(((\(variable).value as? String) ?? \"\").contains(\(literal(substring ?? ""))))"
            }
            return try """
            \(declaration)
            \(indent)\(presenceWait(variable, operation, context: context))
            \(indent)\(assertion)
            """

        case .takeScreenshot:
            let variable = localNames.next("screenshot")
            return """
            \(indent)let \(variable) = XCTAttachment(screenshot: app.screenshot())
            \(indent)\(variable).lifetime = .keepAlways
            \(indent)add(\(variable))
            """

        case .pressBack:
            return "\(indent)pressBack()"

        case .dismissKeyboard:
            return try KeyboardDismissal.xcuiTestStatement(operation, indent: indent, context: context)

        case .relaunchApplication:
            let lines = try TestCodeGeneratorRelaunch.statements(
                for: operation, context: context, language: .swift, literal: literal
            )
            lookups.removeAll()
            return lines.map { "\(indent)\($0)" }.joined(separator: "\n")

        case .terminateApplication:
            lookups.removeAll()
            return "\(indent)app.terminate()"

        case .pressHome:
            return "\(indent)XCUIDevice.shared.press(.home)"

        case .activateApplication:
            // The process kept running, so the elements looked up before are still good.
            return "\(indent)app.activate()"
        }
    }

    private static func waitStatement(
        for operation: StudioToolOperation,
        exists: Bool,
        context: StudioTestContext?,
        localNames: inout LocalNameAllocator,
        lookups: inout [String: String]
    ) throws -> String {
        // Neither an absence check nor a wait requires one match live; the other checks here do.
        let (_, variable, declaration) = try lookup(
            operation,
            context: context,
            localNames: &localNames,
            lookups: &lookups,
            checksSingleMatch: exists && operation.tool != StudioTool.waitForElement.rawValue
        )
        let wait = operation.tool == StudioTool.assertVisible.rawValue
            ? try visibilityWait(variable, operation, context: context)
            : try waitCall(exists ? .existence : .absence, variable, operation, context: context)
        // The wait already asserts, and `continueAfterFailure = false` stops the test there, so a
        // trailing XCTAssert would be unreachable. Name the element in the wait instead — that is
        // what makes the failure readable.
        return """
        \(declaration)
        \(indent)\(wait)
        """
    }

    /// XCUITest's gesture method name for this operation's direction.
    private static func gesture(for operation: StudioToolOperation) throws -> String {
        guard let raw = operation.arguments["direction"] else {
            throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "direction")
        }
        return try gestureMethod(GestureDirection.gestureDirection(for: operation.tool, rawDirection: raw))
    }
}

// swiftlint:enable multiline_arguments
