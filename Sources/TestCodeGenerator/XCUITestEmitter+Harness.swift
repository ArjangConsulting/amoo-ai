import StudioProtocol

extension XCUITestEmitter {
    static func assertionCall(
        _ operation: StudioToolOperation,
        context: StudioTestContext?,
        localNames: inout LocalNameAllocator,
        lookups: inout [String: String]
    ) throws -> String? {
        guard let template = context?.assertionBindings[operation.tool] else { return nil }
        // A binding names one element through `{{element}}`; a count needs the candidates as a query,
        // which no placeholder carries, so binding it would drop the count.
        if operation.tool == StudioTool.assertSelectedCount.rawValue {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool,
                argument: "assertionBindings",
                value: "a binding names one element, so it cannot carry a selected count"
            )
        }
        // `expected` of a selection check is a state, not text; it has its own placeholder below.
        let isSelection = operation.tool == StudioTool.assertSelected.rawValue
        let value = operation.arguments["value"] ?? (isSelection ? nil : operation.arguments["expected"])
        let contains = operation.arguments["contains"]
        // A binding must preserve the recorded expectation, including substring semantics.
        if (value != nil && !template.contains("{{value}}"))
            || (contains != nil && !template.contains("{{contains}}")) {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool, argument: "assertionBindings", value: "template drops the recorded expectation"
            )
        }
        // The selected state has no string form to match on, so it has its own placeholder, and the
        // template must carry it or selected and unselected would render the same call.
        var selected: Bool?
        if operation.tool == StudioTool.assertSelected.rawValue {
            guard template.contains("{{selected}}") else {
                throw TestCodeGeneratorError.invalidArgument(
                    tool: operation.tool,
                    argument: "assertionBindings",
                    value: "template drops the recorded expectation"
                )
            }
            selected = try SelectedAssertion.expectation(operation)
        }
        if template.contains("{{value}}"), value == nil {
            throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "value")
        }
        if template.contains("{{contains}}"), contains == nil {
            throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "contains")
        }
        let (_, variable, declaration) = try lookup(
            operation, context: context, localNames: &localNames, lookups: &lookups
        )
        let call = try fillingPromptFlag(template).replacingOccurrences(of: "{{element}}", with: variable)
            .replacingOccurrences(of: "{{timeout}}", with: timeoutExpression(operation, context: context))
            .replacingOccurrences(of: "{{value}}", with: literal(value ?? ""))
            .replacingOccurrences(of: "{{contains}}", with: literal(contains ?? ""))
            .replacingOccurrences(of: "{{selected}}", with: selected.map(String.init) ?? "")
        return "\(declaration)\n\(indent)\(call)"
    }

    /// One call to a generated wait helper. `named:` carries the local variable's name so a
    /// timeout failure says which element it was waiting on.
    /// The wait of a check that needs its element only to exist, or to be visible when a tap's
    /// expectation was merged into it.
    static func presenceWait(
        _ variable: String,
        _ operation: StudioToolOperation,
        context: StudioTestContext?
    ) throws -> String {
        try ExpectationMerging.needsVisible(operation)
            ? visibilityWait(variable, operation, context: context)
            : waitCall(.existence, variable, operation, context: context)
    }

    static func waitCall(
        _ helper: XCUITestWait,
        _ variable: String,
        _ operation: StudioToolOperation,
        context: StudioTestContext? = nil,
        named name: String? = nil
    ) throws -> String {
        let timeout = try timeoutExpression(operation, context: context)
        // A bound wait fails the test when it times out, as the pasted one does.
        if rendersOptionalStep {
            return optionalWait(helper, variable, timeout: timeout)
        }
        if let template = context?.waitBindings[helper.name] {
            let call = fillingPromptFlag(template).replacingOccurrences(of: "{{element}}", with: variable)
                .replacingOccurrences(of: "{{timeout}}", with: timeout)
            return answeringBeforeBoundWait(call, of: helper, variable, timeout: timeout, context: context)
        }
        return
            "\(helper.name)(\(variable), named: \(literal(name ?? variable)), timeout: \(timeout))"
    }

    /// A call of a helper that waits for a state to equal `expected`. No `waitBindings` entry replaces it.
    static func stateWait(
        _ helper: XCUITestWait,
        _ variable: String,
        expected: String,
        timeout: String
    ) -> String {
        "\(helper.name)(\(variable), expected: \(expected), named: \(literal(variable)), timeout: \(timeout))"
    }

    static func timeoutExpression(_ operation: StudioToolOperation, context: StudioTestContext?) throws -> String {
        // Validate recorded timeouts even when the repository replaces their literal representation.
        if let raw = operation.arguments["timeout_ms"], Int64(raw).map({ $0 > 0 }) != true {
            throw TestCodeGeneratorError.invalidArgument(tool: operation.tool, argument: "timeout_ms", value: raw)
        }
        let key = operation.arguments["timeout_ms"] ?? "default"
        if let expression = context?.timeoutExpressions[key] {
            return expression
        }
        return String(Double(operation.arguments["timeout_ms"].flatMap(Int64.init) ?? 5000) / 1000)
    }

    static func applyingHarness(
        to source: String,
        context: StudioTestContext?,
        requirements: StudioTestRequirements? = nil
    ) -> String {
        guard let context else { return source }
        var source = source
        if let timeout = context.timeoutExpressions["default"] {
            source = source.replacingOccurrences(
                of: "private let defaultTimeout: TimeInterval = 5",
                with: "private let defaultTimeout: TimeInterval = \(timeout)"
            )
        }
        if context.harnessOwnsApp {
            source = source.replacingOccurrences(
                of: "    private lazy var app = \(context.appFactory ?? "XCUIApplication()")\n", with: ""
            )
            if !source.contains("@MainActor\nfinal class") {
                source = source.replacingOccurrences(of: "final class ", with: "@MainActor\nfinal class ")
            }
        }
        let keyed = context.factoryOverrides.keys.sorted()
            .first { requirements?.launchEnvironment[$0] != nil }
        // Before the pre-launch hook's override when there is one: the harness builds, prepares, launches.
        let hook = context.preLaunchHook.flatMap { try? StudioTestContext.PreLaunchHook.parse($0).get() }
        let anchor = hook.flatMap { source.range(of: "    override func \($0.name)()") }
            ?? source.range(of: "    override func setUp")
        if let expression = keyed.flatMap({ context.factoryOverrides[$0] }) ?? context.factoryOverride,
           let insertion = anchor {
            source.insert(
                contentsOf: Self.factoryOverrideSource(
                    expression, context: context, requirements: requirements, ownedKey: keyed
                ),
                at: insertion.lowerBound
            )
        }
        for helper in context.waitBindings.keys.sorted() {
            source = removingMember(named: helper, from: source)
        }
        // A test that answers no prompt, or whose bound waits all take the flag, calls neither.
        if !callsMember(named: "waitAnsweringSystemPrompt", in: source) {
            source = removingMember(named: "waitAnsweringSystemPrompt", from: source)
        }
        if !callsMember(named: "answerSystemPasswordPrompt", in: source) {
            source = promptAnsweringSteps.reduce(source) { removingMember(named: $1, from: $0) }
        }
        return source
    }

    /// `source` without the class-level `private func name(…)`: its doc comment, its body and the
    /// blank line after it, so the next member keeps its own doc comment and no blank lines pile up.
    static func removingMember(named name: String, from source: String) -> String {
        guard let declaration = source.range(of: "\n    private func \(name)("),
              let close = source.range(of: "\n    }\n", range: declaration.upperBound ..< source.endIndex)
        else { return source }
        var start = source.index(after: declaration.lowerBound)
        while let previous = source[..<source.index(before: start)].lastIndex(of: "\n"),
              source[source.index(after: previous) ..< start].hasPrefix("    ///") {
            start = source.index(after: previous)
        }
        var end = close.upperBound
        if source[end...].hasPrefix("\n") {
            end = source.index(after: end)
        }
        var result = source
        result.removeSubrange(start ..< end)
        return result
    }

    /// Whether `source` calls `name` anywhere other than in its own declaration.
    static func callsMember(named name: String, in source: String) -> Bool {
        source.components(separatedBy: "\(name)(").count - 1
            > source.components(separatedBy: "func \(name)(").count - 1
    }

    /// The `makeApplication()` override, configuring the recorded launch when the harness launches.
    ///
    /// When the harness launches the app, the emitter's own launch lines never run, so the flow's
    /// launch environment (a mock-server URL, a UI-test profile) was dropped and the generated test
    /// ran against whatever the harness defaults to. The override is where the harness builds the
    /// app it then launches, so the recorded configuration goes there, added to the harness's own.
    static func factoryOverrideSource(
        _ expression: String,
        context: StudioTestContext,
        requirements: StudioTestRequirements?,
        ownedKey: String? = nil
    ) -> String {
        var configuration: [String] = []
        if context.harnessLaunchesApp, let requirements {
            if !requirements.launchArguments.isEmpty {
                let joined = requirements.launchArguments.map(literal).joined(separator: ", ")
                configuration.append("        app.launchArguments += [\(joined)]")
            }
            for (key, value) in requirements.launchEnvironment.sorted(by: { $0.key < $1.key }) where key != ownedKey {
                configuration.append("        app.launchEnvironment[\(literal(key))] = \(literal(value))")
            }
        }
        guard !configuration.isEmpty else {
            return """
                override func makeApplication() -> XCUIApplication {
                    \(expression)
                }


            """
        }
        // The override is main-actor isolated (see `applyingIsolation`), so it configures the app directly.
        return """
            override func makeApplication() -> XCUIApplication {
                let app = \(expression)
        \(configuration.joined(separator: "\n"))
                return app
            }


        """
    }
}
