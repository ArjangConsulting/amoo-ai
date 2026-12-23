import Foundation

/// The vocabulary a compiled Studio plan may use.
///
/// This exists because the same tool names used to be spelled out as string literals in eight
/// places — the session compiler's translation table and its step-description switch, the AI plan
/// allow-list, the prompt text, and a switch in each of the three emitters. Adding a tool meant
/// remembering all eight, and twice it did not happen: `assert_enabled` and `scroll` each shipped
/// missing from one site, which silently dropped recorded steps out of generated tests rather than
/// failing anywhere a person would notice.
///
/// Switching over this enum without a `default` makes that class of omission a compile error: add
/// a case, and every emitter that cannot yet handle it stops building.
///
/// `StudioToolOperation.tool` stays a `String` on the wire, because AI-authored plans can contain
/// anything. Parsing happens at the boundary — same shape as `Platform`, where leniency lives in
/// one place and everything downstream is typed.
public enum StudioTool: String, CaseIterable, Codable, Sendable, Hashable {
    case tapElement = "tap_element"
    case setText = "set_text"
    case typeText = "type_text"
    case swipeInDirection = "swipe_in_direction"
    case scroll
    /// Presses and holds the source element (`id` / `label` / `contains_text` / `parent_id`), drags it
    /// onto the target element (the same keys prefixed `to_`), and releases it there.
    case drag
    /// Two-finger pinch on an element, or on the whole app when no selector is given. `scale` above 1
    /// zooms in, below 1 zooms out.
    case pinch
    case waitForElement = "wait_for_element"
    /// Scrolls until the target element is on screen and tappable.
    case scrollToElement = "scroll_to_element"
    case assertVisible = "assert_visible"
    case assertNotVisible = "assert_not_visible"
    case assertText = "assert_text"
    /// Compares an element's editable/accessibility value, not its visible label/text.
    case assertValue = "assert_value"
    case assertEnabled = "assert_enabled"
    /// Compares an element's selected state (`isSelected` / the selected trait) with `expected`
    /// (`"true"` or `"false"`). Not interchangeable with visibility or `assert_value`: an unselected
    /// element is present and visible, so neither of those can observe the state at all.
    case assertSelected = "assert_selected"
    /// Waits for the candidates (`id` / `label` / `contains_text`, all must match, inside `parent_id`
    /// when given; `parent_id` may stand alone) to appear, then for exactly `expected` of them
    /// (a non-negative integer) to be selected. No candidates never passes, even for `expected` 0.
    case assertSelectedCount = "assert_selected_count"
    /// Checks the native checked property of a checkable control.
    case assertChecked = "assert_checked"
    /// Checks native stateDescription independently of editable text/value.
    case assertStateDescription = "assert_state_description"
    case takeScreenshot = "take_screenshot"
    case pressBack = "press_back"
    /// Hides the software keyboard. `method=return` presses the keyboard's return key instead, where
    /// the flow accepted submitting (a search field); the default never submits anything.
    case dismissKeyboard = "dismiss_keyboard"
    /// Relaunches through a repository harness without resetting persisted state.
    case relaunchApplication = "relaunch_application"
    /// Stops the app where a flow stopped it, before steps that must run while it is down (a
    /// mock-server mark, say), ahead of the `relaunch_application` that starts it again. XCUITest
    /// only: an instrumentation test runs inside the app's process and cannot stop it.
    case terminateApplication = "terminate_application"
    /// Goes to the home screen, leaving the app in the background.
    case pressHome = "press_home"
    /// Brings the app back to the foreground without relaunching it. A plan step only, with no live
    /// tool behind it: `device_launch_app` always starts the app afresh, so it never compiles to this.
    case activateApplication = "activate_application"

    /// Every tool name a plan may contain, for validating AI-proposed plans and for the prompt that
    /// tells the model what it may emit. Derived from the cases so the two cannot drift.
    public static let allNames: [String] = allCases.map(\.rawValue)
}

/// Argument keys a `StudioToolOperation` may carry.
///
/// Same motivation as `StudioTool`, minus the exhaustiveness: these are dictionary lookups, so the
/// win here is that a typo is a compile error rather than a silently-nil argument that turns into a
/// missing selector at run time.
public enum PlanArgument: String, Sendable {
    case id
    case label
    case containsText = "contains_text"
    case elementID = "element_id"
    case elementLabel = "element_label"
    case description
    case value
    case expected
    case text
    case direction
    case distance
    case timeoutMilliseconds = "timeout_ms"
    case fieldDescription = "field_description"
    case contains
    case scale
    case velocity
    case holdMilliseconds = "hold_ms"
    case durationMilliseconds = "duration_ms"
}

public extension [String: String] {
    /// Reads an operation argument by its typed key.
    subscript(argument: PlanArgument) -> String? {
        get { self[argument.rawValue] }
        set { self[argument.rawValue] = newValue }
    }
}

public extension StudioToolOperation {
    /// Selector keys that name an element, shared by every element-taking tool.
    static let selectorKeys = ["id", "label", "contains_text", "parent_id", "index", "first"]

    /// Prefix that marks a `drag` operation's drop-target selector (`to_id`, `to_label`, …).
    static let dropTargetPrefix = "to_"

    /// The `drag` drop target as an operation of its own, its `to_*` keys renamed to the plain
    /// selector keys, so emitters resolve it with the same element lookup as the source.
    var dropTarget: StudioToolOperation {
        var mapped: [String: String] = [:]
        var written: [String: String] = [:]
        for key in Self.selectorKeys {
            mapped[key] = arguments[Self.dropTargetPrefix + key]
            written[key] = references?[Self.dropTargetPrefix + key]
        }
        return StudioToolOperation(id: "\(id).target", tool: tool, arguments: mapped, references: written)
    }

    /// Whether the operation names an element with `id`, `label` or `contains_text`, after an
    /// optional key prefix.
    func hasSelector(prefix: String = "") -> Bool {
        ["id", "label", "contains_text"].contains { arguments[prefix + $0]?.isEmpty == false }
    }
}
