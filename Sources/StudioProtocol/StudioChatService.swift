import AmooCore

// The provider clients and their shared plan-validation boundary intentionally live together.
// swiftlint:disable file_length
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum StudioProviderKind: String, Codable, Sendable {
    case openAI = "OpenAI"
    case anthropic = "Anthropic"
    case ollama = "Ollama"
    case custom = "Custom"
}

public struct StudioProviderProfile: Codable, Sendable, CustomStringConvertible {
    public let id: String
    public let name: String
    public let kind: StudioProviderKind
    public let baseUrl: String
    public let model: String
    public let apiKeyEnvironmentVariable: String
    /// An API key Studio read from the OS keychain. Sent only after the `providers.apiKey` capability
    /// is advertised, preferred over `apiKeyEnvironmentVariable`, and never persisted or logged.
    public let apiKey: String?
    public init(
        id: String,
        name: String,
        kind: StudioProviderKind,
        baseUrl: String,
        model: String,
        apiKeyEnvironmentVariable: String,
        apiKey: String? = nil
    ) {
        self.id = id; self.name = name; self.kind = kind; self.baseUrl = baseUrl; self.model = model; self
            .apiKeyEnvironmentVariable = apiKeyEnvironmentVariable; self.apiKey = apiKey
    }

    /// Redacts `apiKey` so interpolating or printing a profile can never leak it.
    public var description: String {
        "StudioProviderProfile(id: \(id), kind: \(kind.rawValue), model: \(model), apiKey: "
            + "\(apiKey?.isEmpty == false ? "<redacted>" : "nil"))"
    }
}

public extension StudioProviderProfile {
    /// Adds provider credentials, preferring Studio's inline key over the named environment variable.
    func authorize(_ request: inout URLRequest, environment: (String) -> String?) throws {
        guard kind != .ollama else { return }
        let variable = apiKeyEnvironmentVariable
        let inlineKey = apiKey.flatMap { $0.isEmpty ? nil : $0 }
        let environmentKey = variable.isEmpty ? nil : environment(variable).flatMap { $0.isEmpty ? nil : $0 }
        guard let secret = inlineKey ?? environmentKey else {
            throw StudioChatError.missingSecret(variable.isEmpty ? "provider API key" : variable)
        }
        if kind == .anthropic {
            request.setValue(secret, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
    }
}

public struct StudioChatMessage: Codable, Sendable {
    public enum Role: String, Codable, Sendable { case user = "User"; case assistant = "Assistant" }
    public let id: String
    public let role: Role
    public let content: String
    public init(id: String, role: Role, content: String) {
        self.id = id; self.role = role; self.content = content
    }
}

public struct StudioAuthoredTest: Codable, Sendable {
    public struct Step: Codable, Sendable {
        public let id: String; public let instruction: String; public let expected: String
        public init(id: String, instruction: String, expected: String) {
            self.id = id; self.instruction = instruction; self.expected = expected
        }
    }

    public let formatVersion: Int
    public let name: String
    public let description: String
    public let platform: Platform
    public let steps: [Step]
    public let requirements: StudioTestRequirements?
    /// App-owned test harness and helper metadata approved for generated tests to use.
    public let testContext: StudioTestContext?
    public let compiledPlan: StudioCompiledPlan?
    /// Code flow extensions supplied for this test, attached by `amoo generate test` just before
    /// emitting; never part of a plan written to disk.
    public var extensionCode: StudioExtensionCode?
    public init(
        formatVersion: Int,
        name: String,
        description: String,
        platform: Platform,
        steps: [Step],
        requirements: StudioTestRequirements? = nil,
        testContext: StudioTestContext? = nil,
        compiledPlan: StudioCompiledPlan? = nil
    ) {
        self.formatVersion = formatVersion; self.name = name; self.description = description; self
            .platform = platform; self.steps = steps; self.requirements = requirements; self.testContext = testContext
        self.compiledPlan = compiledPlan
    }

    /// Convenience for callers constructing tests from CLI or fixture strings.
    ///
    /// Returns `nil` rather than guessing on an unrecognized platform: defaulting to one platform
    /// would turn a typo into a test generated for the wrong OS, which is the same silent-degradation
    /// failure the decoder deliberately throws on.
    public init?(
        formatVersion: Int,
        name: String,
        description: String,
        platform: String,
        steps: [Step],
        requirements: StudioTestRequirements? = nil,
        testContext: StudioTestContext? = nil,
        compiledPlan: StudioCompiledPlan? = nil
    ) {
        guard let resolved = Platform(lenient: platform) else { return nil }
        self.init(
            formatVersion: formatVersion,
            name: name,
            description: description,
            platform: resolved,
            steps: steps,
            requirements: requirements,
            testContext: testContext,
            compiledPlan: compiledPlan
        )
    }

    /// This test with `code` attached and its compiled plan's operations replaced by `operations`.
    public func attachingExtensionCode(_ code: StudioExtensionCode, operations: [StudioToolOperation]) -> Self {
        var copy = Self(
            formatVersion: formatVersion,
            name: name,
            description: description,
            platform: platform,
            steps: steps,
            requirements: requirements,
            testContext: testContext,
            compiledPlan: compiledPlan?.replacingToolOperations(operations)
        )
        copy.extensionCode = code
        return copy
    }

    /// This test with its compiled plan naming `prefixes` as the flow extensions it needs, even when
    /// no operation uses them, and carrying the flow's `vars` for those extensions. A plan that uses
    /// no extension keeps no variables: nothing would read them.
    public func declaringExtensions(_ prefixes: [String], vars: [String: String] = [:]) -> Self {
        guard var plan = compiledPlan else { return self }
        if !prefixes.isEmpty {
            plan.extensions = prefixes
        }
        if !vars.isEmpty, !plan.extensionPrefixes.isEmpty {
            plan.vars = vars
        }
        guard plan != compiledPlan else { return self }
        return replacingCompiledPlan(plan)
    }

    /// This test with `operations` in place of its plan's tool operations.
    public func replacingToolOperations(_ operations: [StudioToolOperation]) -> Self {
        guard let plan = compiledPlan else { return self }
        return replacingCompiledPlan(plan.replacingToolOperations(operations))
    }

    /// This test with `plan` as its compiled plan.
    public func replacingPlan(_ plan: StudioCompiledPlan) -> Self {
        replacingCompiledPlan(plan)
    }

    /// This test with its plan keeping the flow's `vars`, which `generate test` reads to fill in
    /// `references`. Unchanged when the plan already keeps them or `vars` is empty.
    public func declaringVars(_ vars: [String: String]) -> Self {
        guard !vars.isEmpty, var plan = compiledPlan, plan.vars == nil else { return self }
        plan.vars = vars
        return replacingCompiledPlan(plan)
    }

    /// This test with its plan keeping the flows its flow called. No groups leave the test unchanged.
    public func declaringGroups(_ groups: [StudioPlanGroup]) -> Self {
        guard !groups.isEmpty, var plan = compiledPlan else { return self }
        plan.groups = groups
        return replacingCompiledPlan(plan)
    }

    /// This test with its plan recording that the flow asked for system prompts to be answered.
    public func answeringSystemDialogs(_ answer: Bool) -> Self {
        guard answer, var plan = compiledPlan, plan.dismissSystemDialogs != true else { return self }
        plan.dismissSystemDialogs = true
        return replacingCompiledPlan(plan)
    }

    private func replacingCompiledPlan(_ plan: StudioCompiledPlan) -> Self {
        var copy = Self(
            formatVersion: formatVersion,
            name: name,
            description: description,
            platform: platform,
            steps: steps,
            requirements: requirements,
            testContext: testContext,
            compiledPlan: plan
        )
        copy.extensionCode = extensionCode
        return copy
    }

    public func replacingTestContext(_ testContext: StudioTestContext) -> Self {
        var copy = Self(
            formatVersion: formatVersion,
            name: name,
            description: description,
            platform: platform,
            steps: steps,
            requirements: requirements,
            testContext: testContext,
            compiledPlan: compiledPlan
        )
        copy.extensionCode = extensionCode
        return copy
    }

    public func replacingName(_ name: String) -> Self {
        var copy = Self(
            formatVersion: formatVersion,
            name: name,
            description: description,
            platform: platform,
            steps: steps,
            requirements: requirements,
            testContext: testContext,
            compiledPlan: compiledPlan
        )
        copy.extensionCode = extensionCode
        return copy
    }
}

/// Checked-in, app-owned metadata that makes exported tests fit the host test target.
/// A helper is used only when a compiled operation explicitly names it; generation never guesses.
public struct StudioTestContext: Codable, Equatable, Sendable {
    public struct Helper: Codable, Equatable, Sendable {
        public let name: String
        /// A Swift/Kotlin call expression. `{{argument_name}}` placeholders are string-literal escaped.
        public let callTemplate: String
        public let imports: [String]

        public init(name: String, callTemplate: String, imports: [String] = []) {
            self.name = name; self.callTemplate = callTemplate; self.imports = imports
        }

        // swiftlint:disable:next nesting
        private enum CodingKeys: String, CodingKey { case name, callTemplate, imports }

        /// `imports` is optional in a checked-in context file — a helper that pulls in no module of
        /// its own just omits it. Without this, a hand-written context JSON fails to decode.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            callTemplate = try container.decode(String.self, forKey: .callTemplate)
            imports = try container.decodeIfPresent([String].self, forKey: .imports) ?? []
        }
    }

    /// Platform this repository harness targets; automatic discovery ignores other platforms.
    public let targetPlatform: Platform?
    /// In an orchestrator's `amoo.md`: the repo-relative directory of the repository that owns this
    /// platform (for example `iOS`). Discovery layers that directory's own `amoo.md` over this one, and
    /// the CLI finds its `.amoo.json` there. Absent in a platform repository's own `amoo.md`.
    public let repo: String?
    public let imports: [String]
    public let baseClass: String?
    /// An expression that constructs the app under test, e.g. `makeApp()`. Constructs only — the
    /// emitter adds `app.launch()` itself unless `harnessLaunchesApp` says otherwise.
    public let appFactory: String?
    /// `true` when the base class or app factory already launches the app, so the generated
    /// `setUpWithError` must not launch it a second time.
    ///
    /// This is declared, never inferred. A supplied `baseClass` is not evidence either way: an
    /// app may name `XCTestCase` explicitly and still expect the emitter to launch, and a custom
    /// base class may do nothing but register fixtures. Guessing here either double-launches or
    /// silently runs every generated test against an app that was never launched.
    public let harnessLaunchesApp: Bool
    /// Whether the base class provides `app`; suppresses the generated property.
    public let harnessOwnsApp: Bool
    /// Expression returned by an override of `makeApplication()` before harness setup launches it. The
    /// override is `@MainActor`, so the base class's hook must be main-actor isolated.
    public let factoryOverride: String?
    /// XCUITest: the signature of a base-class method the harness calls right before it launches the
    /// app, `name() throws` or `name() async throws`. With `harnessLaunchesApp`, a flow's steps before
    /// its first launch are generated as a `@MainActor` override of it, so the base class's method must
    /// be main-actor isolated. See ``PreLaunchHook``.
    public let preLaunchHook: String?
    /// Recorded launch-environment key → the `makeApplication()` expression that sets it up, used
    /// instead of `factoryOverride` when the flow launched with that key, e.g.
    /// `{"APP_MOCK_SERVER_URL": "XCUIApplication().withMockServer()"}`. The chosen factory owns that
    /// key, so the generated override does not assign it again.
    public let factoryOverrides: [String: String]
    /// Wait helper name to call template; `{{element}}` and `{{timeout}}` are Swift expressions.
    public let waitBindings: [String: String]
    /// Timeout in milliseconds (or `default`) to repository-owned Swift expressions.
    public let timeoutExpressions: [String: String]
    /// Studio assertion tool to call template (`{{element}}`, `{{value}}`, `{{timeout}}`).
    public let assertionBindings: [String: String]
    /// Repository-owned call that relaunches without resetting stored state. A relaunch with its own
    /// launch configuration fills `{{extras}}` (Kotlin) or `{{environment}}` and `{{arguments}}`
    /// (Swift) with it; see ``RelaunchConfiguration``.
    public let relaunchHelper: String?
    /// Launch-environment keys that reset stored state on launch, such as `APP_UI_TEST_RESET_STATE`.
    /// A recorded later launch whose environment drops only these keys is a relaunch that keeps state,
    /// and becomes a call to `relaunchHelper`; one that drops any other key stays excluded.
    public let relaunchResetEnvironmentKeys: [String]
    public let helpers: [Helper]
    /// Raw recorded accessibility IDs mapped to a repository-owned Swift/Kotlin identifier
    /// expression, e.g. `{"uuid": "AppUIAutomationID.task.chore"}`. A key with `{{name}}`
    /// placeholders is a pattern matched against the whole id, its captures pasted into the
    /// expression as string literals: `{"row.{{key}}": "Ids.row({{key}})"}`. An exact key wins.
    public let selectorExpressions: [String: String]
    /// Exact recorded labels mapped to a repository-owned lookup, e.g. `{"Settings": "app.tabButton(\"Settings\")"}`,
    /// for controls the repository finds by label through its own helper (tab-bar buttons whose
    /// identifiers never reach the button). Used for a selector that is that label alone, unscoped.
    public let labelExpressions: [String: String]
    /// Optional expression template for mapped IDs, e.g. `app.element(id: {{id}})`. The default
    /// keeps the standalone XCUITest lookup shape.
    public let idLookupTemplate: String?
    /// The iOS device class the test was recorded for. When set, the generated test skips itself on
    /// the other class — an iPhone recording on an iPad would tap controls that are not there.
    public let requiredIdiom: Idiom?
    /// Launch arguments `start_session` applies when the caller passes none, so a recording is made
    /// under the language, locale and text size the repository's tests use. Explicit arguments win.
    public let launchArguments: [String]
    /// Launch environment `start_session` applies beneath an explicit `environment`.
    public let launchEnvironment: [String: String]
    /// `true` to override the base class's synchronous `setUpWithError` (and, unless the harness owns
    /// the app, `tearDownWithError`) rather than XCTest's async `setUp()` / `tearDown()`. The async
    /// pair is the default because it is main-actor isolated; a harness whose async UI-test teardown
    /// traps declares this instead. A harness that owns the app attaches its own
    /// failure diagnostics, so no teardown override is emitted and its lifecycle may be nonisolated.
    public let synchronousLifecycle: Bool
    /// Generated tests use the shared helper library: SwiftTestCommonsXCUI on iOS, KotlinTestCommons on Android,
    /// imported by name. Listing the library in `imports` (`SwiftTestCommonsXCUI`, or the Kotlin `.*` import)
    /// turns it on too, and keeps that import line.
    public let useTestCommons: Bool
    /// Android: the `package` a generated Kotlin test declares, e.g. `com.example.app.generated`.
    public let kotlinPackage: String?
    /// Android: annotations placed on the generated test class, e.g. `@MockedUiTest`.
    public let classAnnotations: [String]
    /// Android: a base-class function that launches the app and runs the test body as its trailing
    /// lambda, e.g. `launchApp`. The generated test calls `launchApp { … }` instead of building its own
    /// launch intent, so the harness's launch configuration (mock server, onboarding) applies. A call
    /// template with `{{extras}}`, e.g. `launchApp(extras = mapOf({{extras}}))`, also receives the
    /// flow's launch environment as `"KEY" to "value"` pairs; a plain name cannot, and generation
    /// warns about the keys it leaves out.
    public let launchWrapper: String?
    /// Android: the scope `launchWrapper` gives the test body, meaning the Kotlin type of `this` inside
    /// its trailing block (the lambda's receiver), or `"none"` when the block has no `this` object. It
    /// lets a test longer than `codeStyle.maxBodyLines` be split under the wrapper: each step function
    /// is declared on that type (`private fun LaunchedApp.signIn()`), so the moved lines keep their
    /// `this`, or as a plain member for `"none"`. Without it, such a test stays whole and generation warns.
    public let launchWrapperScope: String?
    /// Flow variable name to a repository-owned expression that yields that value as a `String` in the
    /// generated language, e.g. `{"account_email": "account.email"}`. Where a flow argument holds
    /// `${account_email}`, the generated test uses the expression instead of the plan's literal value.
    public let varExpressions: [String: String]
    /// The harness's own code for answering system prompts and dialogs; see ``SystemDialogBindings``.
    public let systemDialogBindings: SystemDialogBindings?
    /// How generated code is laid out for a strictly linted host target; see ``CodeStyle``.
    public let codeStyle: CodeStyle?
    /// XCUITest element variables' type suffixes; see ``ElementNaming``.
    public let elementNaming: ElementNaming?
    /// The repository's own call that hides the software keyboard, used for `dismiss_keyboard` instead of
    /// the pasted helper, e.g. `dismissKeyboard({{method}})`. `{{method}}` is the string literal `"hide"`
    /// or `"return"`; `{{usingReturnKey}}` is `true` for `method=return`.
    public let dismissKeyboardHelper: String?

    public enum Idiom: String, Codable, Equatable, Sendable {
        case phone
        case pad
    }

    public init(
        imports: [String] = [],
        baseClass: String? = nil,
        appFactory: String? = nil,
        harnessLaunchesApp: Bool = false,
        helpers: [Helper] = [],
        selectorExpressions: [String: String] = [:],
        labelExpressions: [String: String] = [:],
        idLookupTemplate: String? = nil,
        requiredIdiom: Idiom? = nil,
        harnessOwnsApp: Bool = false,
        factoryOverride: String? = nil,
        preLaunchHook: String? = nil,
        waitBindings: [String: String] = [:],
        timeoutExpressions: [String: String] = [:],
        assertionBindings: [String: String] = [:],
        relaunchHelper: String? = nil,
        relaunchResetEnvironmentKeys: [String] = [],
        targetPlatform: Platform? = nil,
        repo: String? = nil,
        launchArguments: [String] = [],
        launchEnvironment: [String: String] = [:],
        synchronousLifecycle: Bool = false,
        useTestCommons: Bool = false,
        factoryOverrides: [String: String] = [:],
        kotlinPackage: String? = nil,
        classAnnotations: [String] = [],
        launchWrapper: String? = nil,
        launchWrapperScope: String? = nil,
        varExpressions: [String: String] = [:],
        systemDialogBindings: SystemDialogBindings? = nil,
        codeStyle: CodeStyle? = nil,
        elementNaming: ElementNaming? = nil,
        dismissKeyboardHelper: String? = nil
    ) {
        self.varExpressions = varExpressions
        self.systemDialogBindings = systemDialogBindings
        self.codeStyle = codeStyle
        self.elementNaming = elementNaming
        self.dismissKeyboardHelper = dismissKeyboardHelper
        self.kotlinPackage = kotlinPackage
        self.classAnnotations = classAnnotations
        self.launchWrapper = launchWrapper
        self.launchWrapperScope = launchWrapperScope
        self.targetPlatform = targetPlatform
        self.repo = repo
        self.launchArguments = launchArguments; self.launchEnvironment = launchEnvironment
        self.synchronousLifecycle = synchronousLifecycle
        self.useTestCommons = useTestCommons
        self.factoryOverrides = factoryOverrides
        self.imports = imports; self.baseClass = baseClass; self.appFactory = appFactory
        self.harnessLaunchesApp = harnessLaunchesApp; self.helpers = helpers
        self.selectorExpressions = selectorExpressions; self.idLookupTemplate = idLookupTemplate
        self.labelExpressions = labelExpressions
        self.requiredIdiom = requiredIdiom
        self.harnessOwnsApp = harnessOwnsApp; self.factoryOverride = factoryOverride
        self.preLaunchHook = preLaunchHook
        self.waitBindings = waitBindings; self.timeoutExpressions = timeoutExpressions
        self.assertionBindings = assertionBindings; self.relaunchHelper = relaunchHelper
        self.relaunchResetEnvironmentKeys = relaunchResetEnvironmentKeys
    }

    /// This context with `kotlinPackage` set to `package`, every other field unchanged.
    public func replacingKotlinPackage(_ package: String) -> Self {
        copy(kotlinPackage: package)
    }

    /// This context with `selectorExpressions` replaced, every other field unchanged.
    public func replacingSelectorExpressions(_ expressions: [String: String]) -> Self {
        copy(selectorExpressions: expressions)
    }

    private func copy(kotlinPackage: String? = nil, selectorExpressions: [String: String]? = nil) -> Self {
        Self(
            imports: imports,
            baseClass: baseClass,
            appFactory: appFactory,
            harnessLaunchesApp: harnessLaunchesApp,
            helpers: helpers,
            selectorExpressions: selectorExpressions ?? self.selectorExpressions,
            labelExpressions: labelExpressions,
            idLookupTemplate: idLookupTemplate,
            requiredIdiom: requiredIdiom,
            harnessOwnsApp: harnessOwnsApp,
            factoryOverride: factoryOverride,
            preLaunchHook: preLaunchHook,
            waitBindings: waitBindings,
            timeoutExpressions: timeoutExpressions,
            assertionBindings: assertionBindings,
            relaunchHelper: relaunchHelper,
            relaunchResetEnvironmentKeys: relaunchResetEnvironmentKeys,
            targetPlatform: targetPlatform,
            repo: repo,
            launchArguments: launchArguments,
            launchEnvironment: launchEnvironment,
            synchronousLifecycle: synchronousLifecycle,
            useTestCommons: useTestCommons,
            factoryOverrides: factoryOverrides,
            kotlinPackage: kotlinPackage ?? self.kotlinPackage,
            classAnnotations: classAnnotations,
            launchWrapper: launchWrapper,
            launchWrapperScope: launchWrapperScope,
            varExpressions: varExpressions,
            systemDialogBindings: systemDialogBindings,
            codeStyle: codeStyle,
            elementNaming: elementNaming,
            dismissKeyboardHelper: dismissKeyboardHelper
        )
    }

    private enum CodingKeys: String, CodingKey {
        case imports, baseClass, appFactory, harnessLaunchesApp, helpers, selectorExpressions, idLookupTemplate
        case requiredIdiom, harnessOwnsApp, factoryOverride, waitBindings, timeoutExpressions
        case assertionBindings, relaunchHelper, targetPlatform, repo, launchArguments, launchEnvironment
        case relaunchResetEnvironmentKeys, labelExpressions, synchronousLifecycle, useTestCommons, factoryOverrides
        case kotlinPackage, classAnnotations, launchWrapper, launchWrapperScope, varExpressions, systemDialogBindings
        case codeStyle, elementNaming, dismissKeyboardHelper, preLaunchHook
    }

    /// `harnessLaunchesApp` was added after context files were already checked in. Absence decodes
    /// as `false` — the emitter keeps launching — so an existing file behaves exactly as before.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        imports = try container.decodeIfPresent([String].self, forKey: .imports) ?? []
        targetPlatform = try container.decodeIfPresent(Platform.self, forKey: .targetPlatform)
        repo = try container.decodeIfPresent(String.self, forKey: .repo)
        baseClass = try container.decodeIfPresent(String.self, forKey: .baseClass)
        appFactory = try container.decodeIfPresent(String.self, forKey: .appFactory)
        harnessLaunchesApp = try container.decodeIfPresent(Bool.self, forKey: .harnessLaunchesApp) ?? false
        helpers = try container.decodeIfPresent([Helper].self, forKey: .helpers) ?? []
        selectorExpressions = try container.decodeIfPresent([String: String].self, forKey: .selectorExpressions) ?? [:]
        idLookupTemplate = try container.decodeIfPresent(String.self, forKey: .idLookupTemplate)
        labelExpressions = try container.decodeIfPresent([String: String].self, forKey: .labelExpressions) ?? [:]
        requiredIdiom = try container.decodeIfPresent(Idiom.self, forKey: .requiredIdiom)
        harnessOwnsApp = try container.decodeIfPresent(Bool.self, forKey: .harnessOwnsApp) ?? false
        factoryOverride = try container.decodeIfPresent(String.self, forKey: .factoryOverride)
        preLaunchHook = try container.decodeIfPresent(String.self, forKey: .preLaunchHook)
        waitBindings = try container.decodeIfPresent([String: String].self, forKey: .waitBindings) ?? [:]
        timeoutExpressions = try container.decodeIfPresent([String: String].self, forKey: .timeoutExpressions) ?? [:]
        assertionBindings = try container.decodeIfPresent([String: String].self, forKey: .assertionBindings) ?? [:]
        relaunchHelper = try container.decodeIfPresent(String.self, forKey: .relaunchHelper)
        relaunchResetEnvironmentKeys = try container.decodeIfPresent(
            [String].self, forKey: .relaunchResetEnvironmentKeys
        ) ?? []
        launchArguments = try container.decodeIfPresent([String].self, forKey: .launchArguments) ?? []
        launchEnvironment = try container.decodeIfPresent([String: String].self, forKey: .launchEnvironment) ?? [:]
        synchronousLifecycle = try container.decodeIfPresent(Bool.self, forKey: .synchronousLifecycle) ?? false
        useTestCommons = try container.decodeIfPresent(Bool.self, forKey: .useTestCommons) ?? false
        factoryOverrides = try container.decodeIfPresent([String: String].self, forKey: .factoryOverrides) ?? [:]
        kotlinPackage = try container.decodeIfPresent(String.self, forKey: .kotlinPackage)
        classAnnotations = try container.decodeIfPresent([String].self, forKey: .classAnnotations) ?? []
        launchWrapper = try container.decodeIfPresent(String.self, forKey: .launchWrapper)
        launchWrapperScope = try container.decodeIfPresent(String.self, forKey: .launchWrapperScope)
        varExpressions = try container.decodeIfPresent([String: String].self, forKey: .varExpressions) ?? [:]
        systemDialogBindings = try container.decodeIfPresent(SystemDialogBindings.self, forKey: .systemDialogBindings)
        codeStyle = try container.decodeIfPresent(CodeStyle.self, forKey: .codeStyle)
        elementNaming = try container.decodeIfPresent(ElementNaming.self, forKey: .elementNaming)
        dismissKeyboardHelper = try container.decodeIfPresent(String.self, forKey: .dismissKeyboardHelper)
    }

    /// Omits the launch fields and the reset keys while they are empty, so contexts written before they existed
    /// (and plans embedding one) keep their exact serialized form.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(imports, forKey: .imports)
        try container.encodeIfPresent(targetPlatform, forKey: .targetPlatform)
        try container.encodeIfPresent(repo, forKey: .repo)
        try container.encodeIfPresent(baseClass, forKey: .baseClass)
        try container.encodeIfPresent(appFactory, forKey: .appFactory)
        try container.encode(harnessLaunchesApp, forKey: .harnessLaunchesApp)
        try container.encode(helpers, forKey: .helpers)
        try container.encode(selectorExpressions, forKey: .selectorExpressions)
        try container.encodeIfPresent(idLookupTemplate, forKey: .idLookupTemplate)
        try container.encodeIfPresent(requiredIdiom, forKey: .requiredIdiom)
        try container.encode(harnessOwnsApp, forKey: .harnessOwnsApp)
        try container.encodeIfPresent(factoryOverride, forKey: .factoryOverride)
        try container.encodeIfPresent(preLaunchHook, forKey: .preLaunchHook)
        try container.encode(waitBindings, forKey: .waitBindings)
        try container.encode(timeoutExpressions, forKey: .timeoutExpressions)
        try container.encode(assertionBindings, forKey: .assertionBindings)
        try container.encodeIfPresent(relaunchHelper, forKey: .relaunchHelper)
        if !launchArguments.isEmpty {
            try container.encode(launchArguments, forKey: .launchArguments)
        }
        if !launchEnvironment.isEmpty {
            try container.encode(launchEnvironment, forKey: .launchEnvironment)
        }
        if !labelExpressions.isEmpty {
            try container.encode(labelExpressions, forKey: .labelExpressions)
        }
        if !relaunchResetEnvironmentKeys.isEmpty {
            try container.encode(relaunchResetEnvironmentKeys, forKey: .relaunchResetEnvironmentKeys)
        }
        if synchronousLifecycle {
            try container.encode(synchronousLifecycle, forKey: .synchronousLifecycle)
        }
        if useTestCommons {
            try container.encode(useTestCommons, forKey: .useTestCommons)
        }
        if !factoryOverrides.isEmpty {
            try container.encode(factoryOverrides, forKey: .factoryOverrides)
        }
        try container.encodeIfPresent(kotlinPackage, forKey: .kotlinPackage)
        if !classAnnotations.isEmpty {
            try container.encode(classAnnotations, forKey: .classAnnotations)
        }
        try container.encodeIfPresent(launchWrapper, forKey: .launchWrapper)
        try container.encodeIfPresent(launchWrapperScope, forKey: .launchWrapperScope)
        if !varExpressions.isEmpty {
            try container.encode(varExpressions, forKey: .varExpressions)
        }
        try container.encodeIfPresent(systemDialogBindings, forKey: .systemDialogBindings)
        try container.encodeIfPresent(codeStyle, forKey: .codeStyle)
        try container.encodeIfPresent(elementNaming, forKey: .elementNaming)
        try container.encodeIfPresent(dismissKeyboardHelper, forKey: .dismissKeyboardHelper)
    }

    public func helper(named name: String) -> Helper? {
        helpers.first { $0.name == name }
    }
}

public struct StudioTestRequirements: Codable, Sendable {
    public let appId: String?
    public let projectPath: String?
    public let deviceName: String?
    public let uiToolkit: UIToolkit?
    public let launchArguments: [String]
    public let launchEnvironment: [String: String]
    public init(
        appId: String? = nil,
        projectPath: String? = nil,
        deviceName: String? = nil,
        uiToolkit: UIToolkit? = nil,
        launchArguments: [String] = [],
        launchEnvironment: [String: String] = [:]
    ) {
        self.appId = appId; self.projectPath = projectPath; self.deviceName = deviceName; self.uiToolkit = uiToolkit
        self.launchArguments = launchArguments; self.launchEnvironment = launchEnvironment
    }

    private enum CodingKeys: String, CodingKey {
        case appId, projectPath, deviceName, uiToolkit, launchArguments, launchEnvironment
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            appId: container.decodeIfPresent(String.self, forKey: .appId),
            projectPath: container.decodeIfPresent(String.self, forKey: .projectPath),
            deviceName: container.decodeIfPresent(String.self, forKey: .deviceName),
            uiToolkit: container.decodeIfPresent(UIToolkit.self, forKey: .uiToolkit),
            launchArguments: container.decodeIfPresent([String].self, forKey: .launchArguments) ?? [],
            launchEnvironment: container.decodeIfPresent([String: String].self, forKey: .launchEnvironment) ?? [:]
        )
    }
}

public struct StudioToolOperation: Codable, Equatable, Sendable {
    public let id: String
    public let tool: String
    public let arguments: [String: String]
    /// The context helper deliberately selected by the planner for this operation.
    public let helper: String?
    /// The arguments whose flow text held a `${name}` reference, as written, keyed as `arguments` is.
    /// `arguments` holds the same values with the flow's `vars` filled in. `generate test` renders an
    /// argument from its written form when a name in it maps to an expression. `nil` when none.
    public let references: [String: String]?
    /// `true` for a step the flow marked `"optional": true`: it is tried, and when it fails or its element
    /// is not there in time the test goes on. `nil` for a required step.
    public let optional: Bool?

    /// Whether the flow marked the step optional.
    public var isOptional: Bool {
        optional == true
    }

    public init(
        id: String,
        tool: String,
        arguments: [String: String] = [:],
        helper: String? = nil,
        references: [String: String]? = nil,
        optional: Bool? = nil
    ) {
        self.id = id; self.tool = tool; self.arguments = arguments; self.helper = helper
        self.references = references?.isEmpty == true ? nil : references
        self.optional = optional == true ? true : nil
    }

    /// A copy that routes through `helper` instead of the tool's default emission. Used by the
    /// `generate test` context pass to bind an operation to a declared helper whose call template
    /// matches its selector shape — never overrides a helper the planner already chose.
    public func bindingHelper(_ helper: String) -> Self {
        Self(
            id: id,
            tool: tool,
            arguments: arguments,
            helper: self.helper ?? helper,
            references: references,
            optional: optional
        )
    }

    /// A copy carrying `references`, the written form of the arguments that held a `${name}`.
    public func referencing(_ references: [String: String]) -> Self {
        Self(
            id: id,
            tool: tool,
            arguments: arguments,
            helper: helper,
            references: references,
            optional: optional
        )
    }

    /// A copy with `arguments` in place of its arguments.
    public func replacingArguments(_ arguments: [String: String]) -> Self {
        Self(
            id: id,
            tool: tool,
            arguments: arguments,
            helper: helper,
            references: references,
            optional: optional
        )
    }

    /// A copy marked optional, or required.
    public func markingOptional(_ optional: Bool) -> Self {
        Self(
            id: id,
            tool: tool,
            arguments: arguments,
            helper: helper,
            references: references,
            optional: optional
        )
    }
}

/// One recorded action that did not survive compilation into `StudioCompiledPlan.toolOperations`
/// unchanged — either dropped entirely, or included with a loosened meaning.
///
/// These are stored *inside* the compiled plan rather than only returned alongside it, so a plan
/// written to disk stays self-describing: `amoo generate test` reading a `.amootest` file hours
/// later can still tell that steps went missing, instead of silently emitting a shorter test.
public struct StudioPlanWarning: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Dropped from `toolOperations`: the recorded tool has no Studio equivalent yet. This is a
        /// gap in the vocabulary, and generating from such a plan produces an incomplete test.
        case excluded
        /// Deliberately omitted: a query/inspection tool with no effect on the app, which has no
        /// place in generated test code, or host-side device state a generated test cannot set or read
        /// (category `device_state_untranslatable`, which `generate test` reports), or a flow's pause
        /// before an absence or exact-count check (`wait_before_absence_dropped` and
        /// `exact_count_wait_dropped`, reported too). Never blocks generation.
        case notApplicable
        /// Included, but a selector or assertion was mapped loosely and should be reviewed.
        case approximate
        /// Included, but carries a redacted value that must be hand-filled before the test runs.
        case redacted
        /// Informational: an authored assertion was carried into the plan with its full meaning.
        /// Listed only for assertions a reviewer checks coverage against (selected state, combined
        /// selector constraints), so a missing entry reads as a gap rather than as silence.
        case preserved
    }

    /// What a warning says about behavioral coverage, finer than `kind`. Review cares about these
    /// distinctions: an omitted inspection is expected, an observation approximated as a
    /// visibility check is a guess, and an explicit assertion that was weakened or dropped makes
    /// the generated test pass for the wrong reason.
    public enum Category: String, Codable, Sendable {
        /// An inspection was left out of the test on purpose; nothing was authored.
        case inspectionOmitted = "inspection_omitted"
        /// An observation was compiled into a visibility assertion nobody authored.
        case observationApproximated = "observation_approximated"
        /// An observation read a selected state, but only an explicit `assert_selected` asserts one.
        case selectedStateNotAsserted = "selected_state_not_asserted"
        /// An authored assertion was carried into the plan with the same meaning.
        case assertionPreserved = "assertion_preserved"
        /// An authored assertion was translated loosely and checks less than was recorded.
        case assertionWeakened = "assertion_weakened"
        /// An authored assertion has no equivalent, so nothing in the plan checks it.
        case assertionUnsupported = "assertion_unsupported"
        /// A recorded action the test needs has no plan equivalent and was left out.
        case actionExcluded = "action_excluded"
        /// A recorded selector field is not part of the compiled selector.
        case selectorConstraintDiscarded = "selector_constraint_discarded"
        /// A step sets or checks host-side device state (a foldable's posture) that a generated test
        /// cannot reproduce, so it was left out and the test cannot be accurately translated to code.
        /// It does not block generation.
        case deviceStateUntranslatable = "device_state_untranslatable"
        /// A flow paused with `wait` before an `assert_absent`. The plan has no waits, so the generated
        /// check looks at once and proves less than the flow's. `generate test` repeats the warning. The
        /// same before an extension's step that declares an `absence` check, or that is given an argument
        /// its `needs_settle_when` lists.
        case waitBeforeAbsenceDropped = "wait_before_absence_dropped"
        /// A flow paused with `wait` before an extension's step that declares an `exact_count` check and is
        /// given a whole number, `0` included, so that one more had time to come. The generated check looks
        /// at once. `generate test` repeats the warning.
        case exactCountWaitDropped = "exact_count_wait_dropped"
        /// A tap's `expect_absent` names an element no earlier step showed. The flow passes without
        /// looking after the tap when the element was never there; the generated test looks, and fails
        /// if the tap brings it up.
        case expectAbsentNeverShown = "expect_absent_never_shown"
    }

    public let kind: Kind
    public let actionIndex: Int
    public let toolName: String
    public let reason: String
    /// True when the action targeted system UI (a permission alert, the "Sign in with Apple" sheet)
    /// or a known dismissable overlay (paywall, coach-mark, tooltip). Test-mode / mock builds usually
    /// suppress these, so a finalize pass can drop the step once it knows the build does — but only
    /// if the compiler tells it which steps qualify.
    public let transient: Bool
    /// `nil` on warnings written before categories existed, or for a kind that needs none.
    public let category: Category?
    /// The recorded selector fields, as `id=…, contains_text=…`, when the warning is about one.
    public let selector: String?
    /// The state the warning concerns, such as `selected=true` observed or `expected=false` asserted.
    public let state: String?

    public init(
        kind: Kind,
        actionIndex: Int,
        toolName: String,
        reason: String,
        transient: Bool = false,
        category: Category? = nil,
        selector: String? = nil,
        state: String? = nil
    ) {
        self.kind = kind
        self.actionIndex = actionIndex
        self.toolName = toolName
        self.reason = reason
        self.transient = transient
        self.category = category
        self.selector = selector
        self.state = state
    }

    private enum CodingKeys: String, CodingKey {
        case kind, actionIndex, toolName, reason, transient, category, selector, state
    }

    /// `transient` and the coverage fields were added after plans were already being written to
    /// disk. Absence decodes as `false` / `nil` so an older plan still round-trips.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        actionIndex = try container.decode(Int.self, forKey: .actionIndex)
        toolName = try container.decode(String.self, forKey: .toolName)
        reason = try container.decode(String.self, forKey: .reason)
        transient = try container.decodeIfPresent(Bool.self, forKey: .transient) ?? false
        category = try container.decodeIfPresent(Category.self, forKey: .category)
        selector = try container.decodeIfPresent(String.self, forKey: .selector)
        state = try container.decodeIfPresent(String.self, forKey: .state)
    }
}

public struct StudioCompiledPlan: Codable, Equatable, Sendable {
    public let compiler: String
    public let compilerVersion: String
    public let operations: [String]?
    public let toolOperations: [StudioToolOperation]?
    /// Actions that did not compile cleanly. `nil` on plans written before this field existed —
    /// absence means "unknown", not "none".
    public let warnings: [StudioPlanWarning]?
    /// Flow extensions the test needs (`amoo-ext-<prefix>`), including ones a flow declared without
    /// using a step of theirs. `nil` on plans without any.
    public var extensions: [String]?
    /// The flow's `vars` as the flow file writes them (a `${name}` reference stays one), which flow
    /// extensions get at `emit` as they did at `flow_start`, and which `generate test` reads to fill
    /// in `references`. `nil` on plans that use no extension and keep no reference.
    public var vars: [String: String]?
    /// The flow asked amoo to answer a system prompt over the app (`dismiss_system_dialogs`), so the
    /// generated test answers one too. `nil` when it did not.
    public var dismissSystemDialogs: Bool?
    /// The flows the test's flow called, each over the range of actions it produced. `nil` when the
    /// flow called none.
    public var groups: [StudioPlanGroup]?
    /// How many leading `toolOperations` the flow ran before the app's first launch, such as a flow
    /// extension preparing a fixture the app reads at startup. A generated test runs them before it
    /// launches the app. `nil` or `0` when the flow launched first, as every plan written before this
    /// field did.
    public var preLaunchOperations: Int?

    /// Every extension the test needs: declared ones, then the prefixes its operations use.
    public var extensionPrefixes: [String] {
        var prefixes = extensions ?? []
        for operation in toolOperations ?? [] where StudioExtensionCode.isExtensionTool(operation.tool) {
            let prefix = String(operation.tool.prefix { $0 != "." })
            if !prefixes.contains(prefix) {
                prefixes.append(prefix)
            }
        }
        return prefixes
    }

    /// The same plan with `warnings` in place of its warnings.
    public func replacingWarnings(_ warnings: [StudioPlanWarning]) -> Self {
        replacingToolOperations(toolOperations ?? [], warnings: warnings)
    }

    /// The same plan with `operations` in place of its tool operations.
    public func replacingToolOperations(_ operations: [StudioToolOperation]) -> Self {
        replacingToolOperations(operations, warnings: warnings)
    }

    private func replacingToolOperations(_ operations: [StudioToolOperation], warnings: [StudioPlanWarning]?) -> Self {
        var plan = Self(
            compiler: compiler,
            compilerVersion: compilerVersion,
            operations: self.operations ?? [],
            toolOperations: operations,
            warnings: warnings
        )
        plan.extensions = extensions
        plan.vars = vars
        plan.dismissSystemDialogs = dismissSystemDialogs
        plan.groups = groups
        plan.preLaunchOperations = preLaunchOperations
        return plan
    }

    /// Actions dropped because the vocabulary has no equivalent — the subset of `warnings` that
    /// makes generated code incomplete rather than merely imprecise.
    public var excludedWarnings: [StudioPlanWarning] {
        (warnings ?? []).filter { $0.kind == .excluded }
    }

    public init(
        compiler: String,
        compilerVersion: String,
        operations: [String] = [],
        toolOperations: [StudioToolOperation]? = nil,
        warnings: [StudioPlanWarning]? = nil
    ) {
        self.compiler = compiler; self.compilerVersion = compilerVersion; self.operations = operations; self
            .toolOperations = toolOperations; self.warnings = warnings
    }
}

public struct StudioChatRequest: Codable, Sendable {
    public let provider: StudioProviderProfile
    public let messages: [StudioChatMessage]
    public let activeTest: StudioAuthoredTest
    public init(provider: StudioProviderProfile, messages: [StudioChatMessage], activeTest: StudioAuthoredTest) {
        self.provider = provider; self.messages = messages; self.activeTest = activeTest
    }
}

public struct StudioChatResult: Codable, Equatable, Sendable {
    public let message: String
    public let proposedPlan: StudioCompiledPlan?
    public init(message: String, proposedPlan: StudioCompiledPlan? = nil) {
        self.message = message; self.proposedPlan = proposedPlan
    }
}

public protocol StudioChatServing: Sendable {
    func send(_ request: StudioChatRequest) async throws -> StudioChatResult
    func check(_ provider: StudioProviderProfile) async throws -> StudioProviderCheckResult
}

public struct StudioProviderCheckResult: Codable, Equatable, Sendable {
    public let message: String
    public init(message: String) {
        self.message = message
    }
}

public protocol StudioHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
    /// The response body as lines while it arrives, for streamed model output.
    func lines(for request: URLRequest) async throws -> (URLResponse, AsyncThrowingStream<String, Error>)
}

public extension StudioHTTPTransport {
    /// Buffers the whole body and then yields its lines; transports that can stream override this.
    func lines(for request: URLRequest) async throws -> (URLResponse, AsyncThrowingStream<String, Error>) {
        let (data, response) = try await data(for: request)
        let text = String(bytes: data, encoding: .utf8) ?? ""
        let stream = AsyncThrowingStream<String, Error> { continuation in
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                continuation.yield(String(line))
            }
            continuation.finish()
        }
        return (response, stream)
    }
}

/// The production HTTP transport, shared by chat, provider checks, and agent runs.
public enum StudioHTTP {
    public static func live() -> any StudioHTTPTransport {
        URLSessionTransport(session: URLSession(configuration: .default))
    }
}

/// swift-corelibs-foundation's `URLSession.data(for:)` takes an extra `delegate` parameter on
/// Linux, so it can't satisfy `StudioHTTPTransport` via a direct `extension URLSession` the way
/// it can on Darwin. Route through a thin wrapper instead so both platforms compile identically.
struct URLSessionTransport: StudioHTTPTransport {
    let session: URLSession

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    #if canImport(Darwin)
    /// Streams lines as they arrive, so model text reaches Studio token by token.
    func lines(for request: URLRequest) async throws -> (URLResponse, AsyncThrowingStream<String, Error>) {
        let (bytes, response) = try await session.bytes(for: request)
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let reader = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
        return (response, stream)
    }
    #endif
}

public enum StudioChatError: Error, CustomStringConvertible {
    case invalidEndpoint, missingSecret(String), invalidResponse, requestFailed(Int, String)

    public var description: String {
        switch self {
        case .invalidEndpoint: "The provider endpoint is invalid."
        case let .missingSecret(name): "The environment variable \(name) is not set."
        case .invalidResponse: "The provider returned an invalid chat response."
        case let .requestFailed(code, message): "Provider request failed (HTTP \(code)): \(message)"
        }
    }
}

public struct LiveStudioChatService: StudioChatServing {
    private let transport: any StudioHTTPTransport
    private let environment: @Sendable (String) -> String?

    public init() {
        transport = StudioHTTP.live()
        environment = { ProcessInfo.processInfo.environment[$0] }
    }

    public init(transport: any StudioHTTPTransport, environment: @escaping @Sendable (String) -> String?) {
        self.transport = transport
        self.environment = environment
    }

    public func send(_ input: StudioChatRequest) async throws -> StudioChatResult {
        let provider = input.provider
        guard var endpoint = URL(string: provider.baseUrl) else { throw StudioChatError.invalidEndpoint }
        endpoint
            .append(
                path: provider.kind == .ollama ? "api/chat" : provider
                    .kind == .anthropic ? "v1/messages" : "chat/completions"
            )
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        try authorize(&request, for: provider)

        let messages = input.messages.map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.content] }
        let testContext = Self.testContext(input.activeTest)
        var body: [String: Any] = ["model": provider.model, "stream": false]
        if provider.kind == .anthropic {
            body["messages"] = messages
            body["system"] = testContext
            // Thinking counts toward max_tokens on current Claude models, so leave room beyond the reply.
            body["max_tokens"] = 16000
        } else {
            body["messages"] = [["role": "system", "content": testContext]] + messages
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StudioChatError.invalidResponse }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw StudioChatError.requestFailed(
                http.statusCode,
                String(bytes: data.prefix(1024), encoding: .utf8) ?? "<non-UTF8 response>"
            )
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let content: String? = if provider.kind == .ollama {
            (object?["message"] as? [String: Any])?["content"] as? String
        } else if provider.kind == .anthropic {
            // Current Claude models can open the reply with a `thinking` block, so read only `text` blocks.
            (object?["content"] as? [[String: Any]])?
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
        } else {
            ((object?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
        }
        guard let content, content.isEmpty == false else { throw StudioChatError.invalidResponse }
        let proposal = Self.extractPlan(from: content)
        return StudioChatResult(message: proposal?.message ?? content, proposedPlan: proposal?.plan)
    }

    private func authorize(_ request: inout URLRequest, for provider: StudioProviderProfile) throws {
        try provider.authorize(&request, environment: environment)
    }

    public func check(_ provider: StudioProviderProfile) async throws -> StudioProviderCheckResult {
        guard var endpoint = URL(string: provider.baseUrl) else { throw StudioChatError.invalidEndpoint }
        endpoint.append(path: provider.kind == .ollama ? "api/tags" : "v1/models")
        var request = URLRequest(url: endpoint)
        try authorize(&request, for: provider)
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StudioChatError.invalidResponse }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw StudioChatError.requestFailed(
                http.statusCode,
                String(bytes: data.prefix(1024), encoding: .utf8) ?? "<non-UTF8 response>"
            )
        }
        return .init(message: "Connected to \(provider.name) at \(endpoint.host ?? provider.baseUrl).")
    }

    /// The `<amoo-plan>` tag the model is told to copy. Assembled from parts so no source line runs
    /// long — the emitted string is still a single line, which is what `extractPlan` looks for.
    private static let planTagExample: String = {
        let operation = #"{"id":"operation-1","tool":"tap_element","arguments":{"id":"sign-in"}}"#
        let plan = #"{"compiler":"ai","compilerVersion":"1","toolOperations":["# + operation + "]}"
        return "<amoo-plan>" + plan + "</amoo-plan>"
    }()

    private static func testContext(_ test: StudioAuthoredTest) -> String {
        let steps = test.steps.enumerated().map { index, step in
            "\(index + 1). \(step.instruction)\(step.expected.isEmpty ? "" : " Expected: \(step.expected)")"
        }.joined(separator: "\n")
        return """
        You are assisting with the active Amoo test '\(test.name)' on \(test.platform).
        Description: \(test.description)
        Steps:
        \(steps)

        When the user asks to create or revise an executable test, include one machine-readable plan
        after your explanation using exactly these tags:
        \(planTagExample)
        Allowed tools: \(StudioTool.allNames.joined(separator: ", ")).
        Note scroll takes the direction the content moves (scroll down reveals content below),
        which is the opposite of swipe_in_direction's raw finger direction.
        Prefer a stable accessibility identifier over a raw label or visible text for every selector
        and every assertion — text changes with copy and locale, identifiers do not.
        When a step inspects the screen right before a state change, encode it as an assertion
        (assert_visible / assert_text) rather than leaving it implicit.
        Never propose a coordinate tap for a checked-in test. If an element cannot be reached by
        identifier, say "this element needs an accessibility identifier" instead of tapping a point.
        Never invent secrets, and keep credentials as ${ENVIRONMENT_VARIABLE} values.
        """
    }

    private static let allowedPlanTools = Set(StudioTool.allNames)

    private static func extractPlan(from content: String) -> (message: String, plan: StudioCompiledPlan)? {
        guard let start = content.range(of: "<amoo-plan>"),
              let end = content.range(of: "</amoo-plan>", range: start.upperBound ..< content.endIndex)
        else { return nil }
        let data = Data(content[start.upperBound ..< end.lowerBound].utf8)
        guard let plan = try? JSONDecoder().decode(StudioCompiledPlan.self, from: data),
              let operations = plan.toolOperations,
              !operations.isEmpty,
              operations.allSatisfy({ allowedPlanTools.contains($0.tool) })
        else { return nil }
        var message = content
        message.removeSubrange(start.lowerBound ..< end.upperBound)
        return (message.trimmingCharacters(in: .whitespacesAndNewlines), plan)
    }
}
