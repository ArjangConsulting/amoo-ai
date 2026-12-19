// swiftlint:disable multiline_arguments
import AmooCore
import AuditEngine
import GRPCService
import TestSession

public struct ToolCatalog: Sendable {
    private let profile: ToolProfile
    private let definitions: [ToolDefinition]
    private let deviceService: DeviceService
    private let executor: (any ToolExecutor)?
    public let sessionManager: SessionManager?

    public init(
        deviceService: DeviceService = .init(),
        executor: (any ToolExecutor)? = nil,
        sessionManager: SessionManager? = nil,
        profile: ToolProfile = .all
    ) {
        self.profile = profile
        definitions = Self.makeDefinitions(profile: profile)
        self.deviceService = deviceService
        self.executor = executor
        self.sessionManager = sessionManager
    }

    public func toolNames() -> [String] {
        definitions.map(\.name)
    }

    public func toolDefinitions() -> [ToolDefinition] {
        definitions
    }

    /// The tools one `amoo device` call can use: everything except those that keep state in a
    /// long-lived process (sessions, warm companions), which only `amoo studio serve` provides.
    /// Each definition is the command-line view, without the arguments that name a session.
    public func cliToolDefinitions() -> [ToolDefinition] {
        definitions.filter { !Self.longLivedOnlyTools.contains($0.name) }.map { $0.withoutSessionArguments() }
    }

    /// The definition of one tool as the command line shows and validates it: a long-lived-only tool
    /// as it is (its callers are told it is unavailable), any other without the session arguments.
    public func cliToolDefinition(named name: String) -> ToolDefinition? {
        guard let definition = definitions.first(where: { $0.name == name }) else { return nil }
        return Self.longLivedOnlyTools.contains(name) ? definition : definition.withoutSessionArguments()
    }

    /// Tools whose state outlives one call: a session, its report and checks, a batch that runs inside one,
    /// a warm companion.
    public static let longLivedOnlyTools: Set<String> = [
        "start_session", "end_session", "list_sessions", "get_session_report", "compile_session_to_plan",
        "session_startup_status", "get_verification_report", "companion_warm", "companion_status", "run_steps"
    ]

    /// What a one-call CLI process says instead of running a long-lived-only tool.
    public static let longLivedOnlyMessage = "This tool keeps state across calls, and `amoo device` runs one"
        + " call per process. Lease a device with `amoo env up --json` (it starts and keeps the companion),"
        + " drive it with `amoo device --runtime-id <id> <tool>`, and record a reusable sequence as a flow"
        + " (`amoo flow`, `amoo generate plan --from-flow`)."

    public func execute(toolName: String, arguments: [String: String]) async -> ToolResult {
        guard profile.includes(toolName) else {
            return ToolExecutionError(
                code: "tool_profile_unavailable", message: "Tool is not available in this catalog profile.",
                extra: ["catalog_profile": .string(profile.rawValue)]
            ).result
        }
        guard let executor else {
            return .error("No tool executor configured. Connect a device driver first.")
        }
        var result = await executor.execute(toolName: toolName, arguments: arguments)
        if toolName == "get_capabilities", var fields = result.structuredContent?.objectValue {
            fields["catalog_profile"] = .string(profile.rawValue)
            if let tool = arguments["tool"] {
                fields["available_in_profile"] = .bool(profile.includes(tool))
            }
            result.structuredContent = .object(fields)
        }
        return result
    }

    public func health() -> String {
        deviceService.health()
    }

    private static func makeDefinitions(profile: ToolProfile) -> [ToolDefinition] {
        // All driver-routed tools advertise an optional session_id so the in-process callers that
        // honor the schema (Studio) can route calls to a session created by start_session. The
        // command line hides it: see `withoutSessionArguments`.
        let driverRouted = (
            DeviceTools.definitions.map { $0.categorized(.device) }
                + ActionTools.definitions.map { $0.categorized(.action) }
                + GestureTools.definitions.map { $0.categorized(.action) }
                + QueryTools.definitions.map { $0.categorized(.query) }
                + AuditTools.definitions.map { $0.categorized(.audit) }
                + AssistantTools.definitions.map { $0.categorized(.assistant) }
        ).map { $0.allowingSessionID() }

        return (driverRouted
            + SessionTools.definitions.map { $0.categorized(.session) }
            + CompanionTools.definitions.map { $0.categorized(.companion) }
            + WebViewTools.definitions.map { $0.categorized(.webView).allowingSessionID() }
            + IntentTools.definitions.map { $0.categorized(.intent).allowingSessionID() }
            + BatchTools.definitions.map { $0.categorized(.batch) }
            + CapabilityDiscovery.definitions.map { $0.categorized(.query) }
            + VerificationTools.definitions.map { $0.categorized(.session) })
            .map(ToolContracts.enrich)
            .map(ToolCatalogMetadata.apply)
            .filter { profile.includes($0.name) }
    }
}

extension ToolDefinition {
    /// The tools that take `index` and `first` to pick one of several matches.
    private static let pickingTools: Set<String> = [
        "find_elements", "set_text", "fill_field", "tap_element", "swipe_in_direction", "scroll_to_element",
        "assert_visible", "assert_enabled", "assert_absent", "assert_value", "assert_selected", "assert_checked",
        "assert_state_description"
    ]

    /// The arguments that only mean something inside a process that holds a session.
    private static let sessionArguments: Set<String> = ["session_id", "check_id"]

    /// A copy without the arguments that name a session or a check declared in one. `amoo device`
    /// and `amoo flow` run without a session, so these can never be satisfied there. A tool that
    /// requires one of them is returned unchanged: dropping a required argument would misdescribe it.
    func withoutSessionArguments() -> ToolDefinition {
        var copy = self
        for key in Self.sessionArguments where !required.contains(key) {
            copy.properties[key] = nil
        }
        return copy
    }

    /// Returns a copy of the definition with `session_id` added as an optional
    /// property. Driver-routed tools opt in to this so in-process callers can scope
    /// calls to a session created by `start_session`.
    func allowingSessionID() -> ToolDefinition {
        var copy = self
        copy.properties["session_id"] = ToolInputProperty(
            type: "string",
            description: "Session id from start_session; routes and records this call"
        )
        copy = copy.allowingSystemDialogDismissal()
        if [
            "find_elements",
            "tap_element",
            "set_text",
            "fill_field",
            "assert_visible",
            "assert_enabled",
            "assert_absent",
            "assert_value",
            "assert_selected", "assert_selected_count", "assert_checked", "assert_state_description"
        ].contains(name) {
            copy.properties["parent_id"] = .init(
                type: "string",
                description: "Restrict to descendants of this identifier"
            )
        }
        if Self.pickingTools.contains(name) {
            copy.properties["index"] = .init(
                type: "string",
                description: "0-based index among elements matching the selector, in the order the device"
                    + " reports them. For duplicates the selector cannot tell apart (an iPadOS tab bar that"
                    + " exposes each tab twice). Generated XCUITest uses .element(boundBy:). Not combinable"
                    + " with first."
            )
            copy.properties["first"] = .init(
                type: "string",
                description: "true picks the first match when several elements match. Generated XCUITest"
                    + " uses .firstMatch. Not combinable with index."
            )
        }
        if ["type_text", "set_text", "fill_field", "assert_value", "assert_state_description", "assert_talkback_speech"]
            .contains(name) {
            copy.properties["record_value"] = .init(
                type: "string", description: "fixture records non-sensitive test data; default secret redacts it"
            )
        }
        if DriverToolExecutor.credentialValueKey(name) != nil {
            copy.properties["credential"] = .init(
                type: "string",
                description: "Sign-in value by reference, '<profile>#<field>' from amoo.config.json. amoo resolves"
                    + " it, never returns it, and refuses a secret outside a secure field. Replaces text/value."
            )
        }
        return copy
    }
}

// swiftlint:enable multiline_arguments

extension ToolDefinition {
    /// Adds `dismiss_system_dialogs` to the steps a system dialog in front can make fail.
    func allowingSystemDialogDismissal() -> ToolDefinition {
        let tools = DriverToolExecutor.dialogSensitiveTools.union(DriverToolExecutor.blindGestureTools)
        guard tools.union(["device_launch_app"]).contains(name) else { return self }
        var copy = self
        copy.properties["dismiss_system_dialogs"] = .init(
            type: "boolean",
            description: "If the step fails behind a system dialog (another app's \"isn't responding\", iOS"
                + " \"Save Password?\"), press its harmless button (Wait, Not Now, Cancel) and retry once. A tap that"
                + " already landed is not repeated: its unmet expect_* is checked again instead, and tap_element"
                + " answers a system dialog it finds in front before tapping, as a gesture with no element"
                + " (tap, swipe, swipe_in_direction, scroll, drag, pinch) does before it is sent."
                + " Never answers the target app's own ANR or alerts; on iOS only known Apple prompts."
                + " Default false; a flow can set it for every step"
        )
        return copy
    }
}
