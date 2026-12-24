import StudioProtocol

/// The code for a recorded `relaunch_application`: the repository's `relaunchHelper`, or, in an
/// XCUITest whose class owns and launches `app`, the relaunch itself.
enum TestCodeGeneratorRelaunch {
    /// An instrumentation test runs inside the app's process, so it cannot stop the app itself.
    static let terminateUnsupported = TestCodeGeneratorError.unsupportedOnTarget(
        tool: StudioTool.terminateApplication.rawValue,
        target: "Android instrumentation",
        reason: "the test runs inside the app's process and cannot stop it"
    )

    /// The placeholder in an iOS `relaunchHelper` that receives the launch environment as Swift
    /// dictionary entries.
    static let environmentPlaceholder = "{{environment}}"
    /// The placeholder in an iOS `relaunchHelper` that receives the launch arguments as Swift string
    /// literals.
    static let argumentsPlaceholder = "{{arguments}}"

    /// The language the relaunch is written in.
    enum Language {
        case swift
        case kotlin
    }

    /// A launch's arguments and environment.
    struct Launch: Equatable {
        var arguments: [String] = []
        var environment: [String: String] = [:]
    }

    /// What every relaunch in the test is measured against.
    struct Scope {
        /// The configuration the test launched with: the recorded launch plus the flow extensions'
        /// environment.
        var session = Launch()
        /// The flow extensions' environment, which every launch of the test gets.
        var extensionEnvironment: [String: String] = [:]
        /// Every environment key any launch of the test sets, so a relaunch can clear the ones it
        /// does not.
        var environmentKeys: Set<String> = []
        /// Whether any launch of the test sets launch arguments.
        var setsArguments = false
    }

    @TaskLocal static var scope = Scope()

    /// Runs `body` with `test`'s launches in scope for ``statements(for:context:language:literal:)``.
    static func withScope<T>(of test: StudioAuthoredTest, _ body: () throws -> T) rethrows -> T {
        let recorded = test.requirements?.launchEnvironment ?? [:]
        let environment = LaunchPlacement.environment(for: test)
        let session = Launch(arguments: test.requirements?.launchArguments ?? [], environment: environment)
        let relaunches = (test.compiledPlan?.toolOperations ?? []).compactMap(RelaunchConfiguration.init(of:))
        let scope = Scope(
            session: session,
            extensionEnvironment: environment.filter { recorded[$0.key] == nil },
            environmentKeys: relaunches.reduce(Set(environment.keys)) { $0.union($1.environment.keys) },
            setsArguments: !session.arguments.isEmpty || relaunches.contains { !$0.arguments.isEmpty }
        )
        return try $scope.withValue(scope, operation: body)
    }

    /// The statements, without indentation, for a recorded relaunch.
    ///
    /// With a `relaunchHelper`, its call. A relaunch with the session's configuration may leave out
    /// only the environment keys the context declares state resets: a helper that preserves state
    /// would not reproduce any other change. A relaunch with its own configuration needs the helper
    /// to take it: `{{extras}}` in Kotlin, `{{environment}}` and `{{arguments}}` in Swift, for
    /// whichever differs from the session's. Each placeholder present receives the relaunch's whole
    /// configuration.
    ///
    /// Without one, an XCUITest whose class owns and launches `app` terminates it, sets the
    /// relaunch's configuration on it, clearing what an earlier launch set and this one does not,
    /// and launches it again.
    static func statements(
        for operation: StudioToolOperation,
        context: StudioTestContext?,
        language: Language,
        literal: (String) -> String
    ) throws -> [String] {
        let launch = launch(for: operation)
        guard let helper = context?.relaunchHelper else {
            guard language == .swift, context?.harnessOwnsApp != true, context?.harnessLaunchesApp != true else {
                throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "relaunchHelper")
            }
            return relaunchingApp(launch, literal: literal)
        }
        if RelaunchConfiguration(of: operation) == nil {
            try checkDroppedKeys(of: operation, context: context)
        } else {
            try checkPlaceholders(of: helper, for: launch, tool: operation.tool, language: language)
        }
        return [rendering(helper, with: launch, language: language, literal: literal)]
    }

    /// The configuration `operation` launches the app with.
    static func launch(for operation: StudioToolOperation) -> Launch {
        if let configuration = RelaunchConfiguration(of: operation) {
            return Launch(
                arguments: configuration.arguments,
                environment: scope.extensionEnvironment.merging(configuration.environment) { $1 }
            )
        }
        let dropped = Set(droppedKeys(of: operation))
        return Launch(
            arguments: scope.session.arguments,
            environment: scope.session.environment.filter { !dropped.contains($0.key) }
        )
    }

    private static func droppedKeys(of operation: StudioToolOperation) -> [String] {
        (operation.arguments["without_environment"] ?? "").split(separator: ",").map(String.init)
    }

    private static func checkDroppedKeys(of operation: StudioToolOperation, context: StudioTestContext?) throws {
        let resets = Set(context?.relaunchResetEnvironmentKeys ?? [])
        if let unexplained = droppedKeys(of: operation).first(where: { !resets.contains($0) }) {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool,
                argument: "without_environment",
                value: "\(unexplained) (list it in the context's relaunchResetEnvironmentKeys if it only resets state)"
            )
        }
    }

    private static func checkPlaceholders(
        of helper: String,
        for launch: Launch,
        tool: String,
        language: Language
    ) throws {
        let session = scope.session
        func require(_ placeholder: String, _ what: String) throws {
            guard !helper.contains(placeholder) else { return }
            throw TestCodeGeneratorError.invalidArgument(
                tool: tool,
                argument: "relaunchHelper",
                value: "\(helper) (this relaunch changes the launch \(what); add \(placeholder) to the"
                    + " context's relaunchHelper to pass it)"
            )
        }
        switch language {
        case .kotlin:
            guard launch.arguments == session.arguments else {
                throw TestCodeGeneratorError.unsupportedOnTarget(
                    tool: tool,
                    target: "Android instrumentation",
                    reason: "a relaunch with different launch arguments has no Android equivalent"
                )
            }
            if launch.environment != session.environment {
                try require(LaunchPlacement.extrasPlaceholder, "environment")
            }
        case .swift:
            if launch.environment != session.environment {
                try require(environmentPlaceholder, "environment")
            }
            if launch.arguments != session.arguments {
                try require(argumentsPlaceholder, "arguments")
            }
        }
    }

    /// `helper` with each placeholder filled in from `launch`. An empty environment fills
    /// `{{environment}}` with `:`, so `[{{environment}}]` is the empty dictionary `[:]`. In Swift, a
    /// flow extension's setup key is read back from `app`, where `setUp` put it: its code may name a
    /// `setUp` local, out of scope here. Kotlin's names only members, so it is repeated, as in the
    /// launch wrapper.
    private static func rendering(
        _ helper: String,
        with launch: Launch,
        language: Language,
        literal: (String) -> String
    ) -> String {
        let sorted = launch.environment.sorted { $0.key < $1.key }
        switch language {
        case .kotlin:
            return helper.replacingOccurrences(
                of: LaunchPlacement.extrasPlaceholder,
                with: LaunchPlacement.kotlinPairs(launch.environment, literal: literal)
            )
        case .swift:
            let entries = sorted.isEmpty ? ":" : sorted.map { key, value in
                let code = isFromExtension(key, in: launch)
                    ? "app.launchEnvironment[\(literal(key))] ?? \"\"" : literal(value)
                return "\(literal(key)): \(code)"
            }.joined(separator: ", ")
            return helper
                .replacingOccurrences(of: environmentPlaceholder, with: entries)
                .replacingOccurrences(
                    of: argumentsPlaceholder,
                    with: launch.arguments.map(literal).joined(separator: ", ")
                )
        }
    }

    /// Whether `launch` takes `key` from a flow extension's setup, not from a flow launch.
    private static func isFromExtension(_ key: String, in launch: Launch) -> Bool {
        scope.extensionEnvironment[key].map { $0 == launch.environment[key] } ?? false
    }

    /// `app` terminated, configured for `launch` and launched again. The environment is set key by
    /// key, so what the app factory set stays, and a key an earlier launch set that this one does not
    /// is cleared. A flow extension's setup key is left as `setUp` set it.
    private static func relaunchingApp(_ launch: Launch, literal: (String) -> String) -> [String] {
        var lines = ["app.terminate()"]
        if scope.setsArguments {
            lines.append("app.launchArguments = [\(launch.arguments.map(literal).joined(separator: ", "))]")
        }
        for (key, value) in launch.environment.sorted(by: { $0.key < $1.key }) where !isFromExtension(key, in: launch) {
            lines.append("app.launchEnvironment[\(literal(key))] = \(literal(value))")
        }
        for key in scope.environmentKeys.subtracting(launch.environment.keys).sorted() {
            lines.append("app.launchEnvironment[\(literal(key))] = nil")
        }
        return lines + ["app.launch()"]
    }
}
