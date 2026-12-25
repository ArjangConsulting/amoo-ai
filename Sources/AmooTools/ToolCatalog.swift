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
    public func cliToolDefinitions() -> [ToolDefinition] {
        definitions.filter { !Self.longLivedOnlyTools.contains($0.name) }
    }

    /// Tools whose state outlives one call: a session and its report, a warm companion.
    public static let longLivedOnlyTools: Set<String> = [
        "start_session", "end_session", "list_sessions", "get_session_report", "compile_session_to_plan",
        "session_startup_status", "companion_warm", "companion_status"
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
        // A process that holds sessions routes a call to one with `session_id`, which is not a tool
        // argument: see `DriverToolExecutor.schemaArguments(tool:_:)`.
        let driverRouted = (
            DeviceTools.definitions.map { $0.categorized(.device) }
                + ActionTools.definitions.map { $0.categorized(.action) }
                + GestureTools.definitions.map { $0.categorized(.action) }
                + QueryTools.definitions.map { $0.categorized(.query) }
                + AuditTools.definitions.map { $0.categorized(.audit) }
                + AssistantTools.definitions.map { $0.categorized(.assistant) }
        ).map { $0.withDriverArguments() }

        return (driverRouted
            + SessionTools.definitions.map { $0.categorized(.session) }
            + CompanionTools.definitions.map { $0.categorized(.companion) }
            + WebViewTools.definitions.map { $0.categorized(.webView).withDriverArguments() }
            + IntentTools.definitions.map { $0.categorized(.intent).withDriverArguments() }
            + CapabilityDiscovery.definitions.map { $0.categorized(.query) }
            + RunTelemetryTools.definitions.map { $0.categorized(.session) })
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

    /// Returns a copy of a tool that acts on a device with `response_mode` and, where the tool takes
    /// them, system-dialog dismissal, selector scoping and picking, value recording and credential
    /// references.
    func withDriverArguments() -> ToolDefinition {
        var copy = ToolContracts.addingResponseMode(self)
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
        if name == "tap_element" {
            for axis in ["x", "y"] {
                copy.properties["position_\(axis)"] = .init(
                    type: "number",
                    description: "Where to tap across the element's frame on \(axis), 0 to 1. Give both"
                        + " position_x and position_y; default is the element's hit point."
                )
            }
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
