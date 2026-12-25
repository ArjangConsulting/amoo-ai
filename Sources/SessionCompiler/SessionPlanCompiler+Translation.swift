import StudioProtocol
import TestSession

/// Per-tool argument remapping for the device tool names that need it. Split out of
/// `SessionPlanCompiler` to keep that type's body reviewable — these are mechanical
/// translations, one function per tool, with no shared state.
extension SessionPlanCompiler {
    /// A flow extension's step (`prefix.step`) is code only its extension can write: it stays in the
    /// plan as written, and `amoo generate test` asks the extension for it. `nil` for any other tool.
    static func extensionStep(index: Int, action: SessionAction) -> ProcessedAction? {
        guard StudioExtensionCode.isExtensionTool(action.toolName) else { return nil }
        let stepID = "step-\(index)"
        let operation = StudioToolOperation(id: stepID, tool: action.toolName, arguments: action.arguments)
        let step = StudioAuthoredTest.Step(
            id: stepID,
            instruction: "Run \(action.toolName)",
            expected: "\(action.toolName) succeeds"
        )
        return ProcessedAction(operation: operation, step: step, warnings: [])
    }

    // One case per device tool that needs remapping; splitting the lookup would only hide the table.
    // swiftlint:disable cyclomatic_complexity

    /// Device tool names that map onto Studio's codegen-facing tool vocabulary, and how their
    /// arguments translate. Anything not listed here has no Studio-tool equivalent and is
    /// excluded from `compiledPlan.toolOperations` (but still included, untranslated, in the
    /// replayable `testFlow`).
    static func translate(toolName: String, arguments: [String: String]) -> TranslatedAction? {
        if let tool = StudioTool(rawValue: toolName), directTranslations.contains(tool) {
            return standingInForCredential(.init(studioTool: tool, studioArguments: arguments, approximate: false))
        }
        switch toolName {
        case "fill_field":
            return standingInForCredential(translateFillField(arguments))
        case "drag":
            return translateDrag(arguments)
        case "pinch":
            return translatePinch(arguments)
        case "assert_visible":
            return translateAssertVisible(arguments)
        case "assert_absent":
            return translateAssertAbsent(arguments)
        case "assert_value":
            return translateAssertValue(arguments)
        case "assert_enabled":
            return translateAssertEnabled(arguments)
        case "assert_checked":
            return translateAssertChecked(arguments)
        case "assert_state_description":
            return translateAssertStateDescription(arguments)
        case "assert_selected":
            return translateAssertSelected(arguments)
        case "assert_selected_count":
            return translateAssertSelectedCount(arguments)
        default:
            return nil
        }
    }

    // swiftlint:enable cyclomatic_complexity

    /// Device tool names that map 1:1 onto a Studio tool with no argument remapping needed.
    ///
    /// `scroll` is listed separately from `swipe_in_direction` on purpose, even though its
    /// `direction`/`distance` arguments look like a subset of the latter's. The two have *inverted*
    /// direction semantics: `scroll` names the direction the content moves (the companions
    /// implement `scroll(.down)` as a swipe-*up* gesture — see `XCUITestBridge.scroll` and
    /// `UIAutomatorBridge.scroll`), while `swipe_in_direction` names the raw finger direction.
    /// Collapsing them into one tool would silently reverse every recorded scroll.
    static let directTranslations: Set<StudioTool> = [
        .tapElement, .setText, .typeText, .swipeInDirection, .scroll, .scrollToElement, .takeScreenshot, .pressBack,
        .relaunchApplication, .terminateApplication, .dismissKeyboard, .pressHome, .activateApplication
    ]

    /// A drag compiles only when both ends were recorded as elements. Coordinates alone cannot be
    /// replayed faithfully on another screen size, so a coordinate drag stays excluded.
    static func translateDrag(_ arguments: [String: String]) -> TranslatedAction? {
        let prefix = StudioToolOperation.dropTargetPrefix
        let probe = StudioToolOperation(id: "drag", tool: StudioTool.drag.rawValue, arguments: arguments)
        guard probe.hasSelector(), probe.hasSelector(prefix: prefix) else { return nil }
        var mapped: [String: String] = [:]
        for key in StudioToolOperation.selectorKeys {
            mapped[key] = arguments[key]
            mapped[prefix + key] = arguments[prefix + key]
        }
        mapped[.holdMilliseconds] = arguments[PlanArgument.holdMilliseconds.rawValue]
        mapped[.durationMilliseconds] = arguments[PlanArgument.durationMilliseconds.rawValue]
        return TranslatedAction(studioTool: .drag, studioArguments: mapped, approximate: false)
    }

    /// A pinch on an element, or on the whole app when neither an element nor a point was given.
    /// A pinch at a recorded point has no element to anchor it, so it stays excluded.
    static func translatePinch(_ arguments: [String: String]) -> TranslatedAction? {
        let probe = StudioToolOperation(id: "pinch", tool: StudioTool.pinch.rawValue, arguments: arguments)
        guard probe.hasSelector() || (arguments["x"] == nil && arguments["y"] == nil) else { return nil }
        var mapped: [String: String] = [:]
        for key in StudioToolOperation.selectorKeys {
            mapped[key] = arguments[key]
        }
        mapped[.scale] = arguments[PlanArgument.scale.rawValue]
        mapped[.velocity] = arguments[PlanArgument.velocity.rawValue]
        return TranslatedAction(studioTool: .pinch, studioArguments: mapped, approximate: false)
    }

    /// A step typed from a `credential` reference carries no value: amoo resolved it at run time and
    /// never recorded it. Its value argument becomes the redaction placeholder, so the plan's
    /// `redacted` warning stops generation at this step instead of emitting a call with no input.
    static func standingInForCredential(_ translated: TranslatedAction) -> TranslatedAction {
        guard let reference = translated.studioArguments["credential"] else { return translated }
        let valueKey = translated.studioTool == .typeText ? "text" : "value"
        var arguments = translated.studioArguments
        if arguments[valueKey] == nil || arguments[valueKey]?.isEmpty == true {
            arguments[valueKey] = "<redacted, credential \(reference)>"
        }
        return TranslatedAction(
            studioTool: translated.studioTool,
            studioArguments: arguments,
            approximate: translated.approximate
        )
    }

    static func translateFillField(_ arguments: [String: String]) -> TranslatedAction {
        var mapped = arguments
        let usesDescription = mapped["id"] == nil && mapped["label"] == nil && mapped["contains_text"] == nil
        mapped["contains_text"] = mapped["contains_text"] ?? mapped["field_description"]
        mapped["field_description"] = nil
        return TranslatedAction(studioTool: .setText, studioArguments: mapped, approximate: usesDescription)
    }

    static func translateAssertVisible(_ arguments: [String: String]) -> TranslatedAction {
        var mapped = arguments
        // An id or label maps exactly; only a free-text `description` is a guess.
        let usesDescription = mapped["id"] == nil && mapped["label"] == nil && mapped["contains_text"] == nil
        if usesDescription {
            mapped["contains_text"] = mapped["description"]
        }
        mapped["description"] = nil
        return TranslatedAction(studioTool: .assertVisible, studioArguments: mapped, approximate: usesDescription)
    }

    static func translateAssertAbsent(_ arguments: [String: String]) -> TranslatedAction {
        var mapped = arguments
        let usesDescription = mapped["id"] == nil && mapped["label"] == nil && mapped["contains_text"] == nil
        if usesDescription {
            mapped["contains_text"] = mapped["description"]
        }
        mapped["description"] = nil
        return TranslatedAction(
            studioTool: .assertNotVisible,
            studioArguments: mapped,
            approximate: usesDescription
        )
    }

    /// `expected: false` (a disabled control) is kept as `"false"`; `true` or none is the plain
    /// enabled assertion, so plans that never asked for a disabled control are unchanged. Anything
    /// else returns `nil`, so the compiler reports the assertion instead of guessing the state.
    static func translateAssertEnabled(_ arguments: [String: String]) -> TranslatedAction? {
        var mapped = arguments
        switch arguments["expected"]?.lowercased() {
        case nil, "true":
            mapped["expected"] = nil
        case "false":
            mapped["expected"] = "false"
        default:
            return nil
        }
        let usesDescription = mapped["id"] == nil && mapped["label"] == nil && mapped["contains_text"] == nil
        if usesDescription {
            mapped["contains_text"] = mapped["description"]
        }
        mapped["description"] = nil
        return TranslatedAction(
            studioTool: .assertEnabled,
            studioArguments: mapped,
            approximate: usesDescription
        )
    }

    /// `expected` is normalised to an explicit `"true"` / `"false"`, so the plan always states the
    /// expectation. Anything else cannot be preserved, and returning `nil` makes the compiler report
    /// the assertion as unsupported rather than guess which state was meant.
    static func translateAssertSelected(_ arguments: [String: String]) -> TranslatedAction? {
        var mapped = arguments
        let expected = (arguments["expected"] ?? "true").lowercased()
        guard expected == "true" || expected == "false" else { return nil }
        mapped["expected"] = expected
        let usesDescription = mapped["id"] == nil && mapped["label"] == nil && mapped["contains_text"] == nil
        if usesDescription {
            mapped["contains_text"] = mapped["description"]
        }
        mapped["description"] = nil
        return TranslatedAction(
            studioTool: .assertSelected,
            studioArguments: mapped,
            approximate: usesDescription
        )
    }

    /// A count keeps every scope and constraint field and its wait, and states `expected` in canonical
    /// decimal. An `expected` that is not a non-negative integer, a pick (`index` / `first`) or a
    /// free-text `description` has no meaning for a count, so the assertion is reported as unsupported
    /// rather than guessed.
    static func translateAssertSelectedCount(_ arguments: [String: String]) -> TranslatedAction? {
        guard let raw = arguments["expected"], let expected = Int(raw.trimmingCharacters(in: .whitespaces)),
              expected >= 0 else { return nil }
        let guessing = ["description", "field_description", "index", "first"]
        guard !guessing.contains(where: { arguments[$0] != nil }) else { return nil }
        let scoped = ["id", "label", "contains_text", "parent_id"].contains { arguments[$0]?.isEmpty == false }
        guard scoped else { return nil }
        var mapped: [String: String] = [:]
        for key in ["id", "label", "contains_text", "parent_id", "timeout_ms"] {
            mapped[key] = arguments[key]
        }
        mapped["expected"] = String(expected)
        return TranslatedAction(studioTool: .assertSelectedCount, studioArguments: mapped, approximate: false)
    }

    static func translateAssertChecked(_ arguments: [String: String]) -> TranslatedAction? {
        guard let selected = translateAssertSelected(arguments) else { return nil }
        return TranslatedAction(
            studioTool: .assertChecked, studioArguments: selected.studioArguments, approximate: selected.approximate
        )
    }

    static func translateAssertStateDescription(_ arguments: [String: String]) -> TranslatedAction? {
        guard (arguments["expected"] != nil) != (arguments["contains"] != nil),
              let value = translateAssertValue(arguments) else { return nil }
        return TranslatedAction(
            studioTool: .assertStateDescription, studioArguments: value.studioArguments, approximate: value.approximate
        )
    }

    static func translateAssertValue(_ arguments: [String: String]) -> TranslatedAction? {
        // `expected` is exact equality; `contains` is a substring check. Studio carries both, so
        // neither is left out of the plan.
        guard arguments["expected"] != nil || arguments["contains"] != nil else { return nil }
        var mapped = arguments
        let usesDescription = mapped["id"] == nil && mapped["label"] == nil && mapped["contains_text"] == nil
        if usesDescription {
            mapped["contains_text"] = mapped["description"]
        }
        if let expected = mapped["expected"] {
            mapped["value"] = expected
        }
        mapped["expected"] = nil
        mapped["description"] = nil
        return TranslatedAction(
            studioTool: .assertValue,
            studioArguments: mapped,
            approximate: usesDescription
        )
    }

    // One case per tool, by design: see the doc comment below.
    // swiftlint:disable cyclomatic_complexity function_body_length

    /// Human-readable step text for the Studio test, one case per tool.
    ///
    /// Exhaustive over `StudioTool` on purpose: this used to fall through to a generic
    /// "Run <tool>." for anything it had not been taught, so a newly added tool produced a plan
    /// whose steps read as placeholders without failing anywhere a person would notice. One case
    /// per tool is the point here, so the complexity count is expected rather than a smell.
    static func describe(
        tool: StudioTool,
        arguments: [String: String]
    ) -> (instruction: String, expected: String) {
        // Written as a loop rather than a chain of `??`: six optional-coalesces over a custom
        // subscript pushes the type-checker into "unable to type-check in reasonable time".
        let selectorKeys: [PlanArgument] = [.id, .label, .containsText, .description, .elementID, .elementLabel]
        let selector = selectorKeys.lazy.compactMap { arguments[$0] }.first
        switch tool {
        case .tapElement:
            return ("Tap element\(selector.map { " '\($0)'" } ?? "").", "Element is tapped.")
        case .setText:
            return ("Set text on element\(selector.map { " '\($0)'" } ?? "").", "Text field contains the given value.")
        case .typeText:
            return ("Type text.", "Text is entered.")
        case .swipeInDirection:
            let direction = arguments["direction"] ?? "unknown"
            return ("Swipe \(direction).", "View scrolls \(direction).")
        case .scroll:
            let direction = arguments["direction"] ?? "unknown"
            return ("Scroll \(direction).", "Content scrolls \(direction).")
        case .drag:
            let target = [PlanArgument.id, .label, .containsText].lazy
                .compactMap { arguments[StudioToolOperation.dropTargetPrefix + $0.rawValue] }.first
            return (
                "Drag element\(selector.map { " '\($0)'" } ?? "") onto\(target.map { " '\($0)'" } ?? " the target").",
                "Element is dropped on the target."
            )
        case .pinch:
            let zoom = Double(arguments[.scale] ?? "").map { $0 > 1 ? "in" : "out" } ?? "in or out"
            return (
                "Pinch to zoom \(zoom) on \(selector.map { "element '\($0)'" } ?? "the app").",
                "Content zooms \(zoom)."
            )
        case .assertVisible:
            return ("Assert element\(selector.map { " '\($0)'" } ?? "") is visible.", "Element is visible.")
        case .assertNotVisible:
            return ("Assert element\(selector.map { " '\($0)'" } ?? "") is not visible.", "Element is not visible.")
        case .assertEnabled:
            let state = arguments[.expected]?.lowercased() == "false" ? "disabled" : "enabled"
            return ("Assert element\(selector.map { " '\($0)'" } ?? "") is \(state).", "Element is \(state).")
        case .assertChecked:
            return ("Assert native checked state.", "Checked state matches the explicit expectation.")
        case .assertStateDescription:
            return ("Assert native state description.", "State description matches the explicit expectation.")
        case .assertSelected:
            let state = arguments[.expected]?.lowercased() == "false" ? "not selected" : "selected"
            return ("Assert element\(selector.map { " '\($0)'" } ?? "") is \(state).", "Element is \(state).")
        case .assertSelectedCount:
            let count = arguments[.expected] ?? "?"
            let scope = arguments["parent_id"].map { " inside '\($0)'" } ?? ""
            let candidates = selector.map { " matching '\($0)'" } ?? ""
            return (
                "Assert \(count) element(s)\(candidates)\(scope) are selected.",
                "\(count) element(s) are selected."
            )
        case .assertText:
            return ("Assert element\(selector.map { " '\($0)'" } ?? "") has expected text.", "Text matches.")
        case .assertValue:
            return ("Assert element\(selector.map { " '\($0)'" } ?? "") has expected value.", "Value matches.")
        case .takeScreenshot:
            return ("Take a screenshot.", "Screenshot is captured.")
        case .relaunchApplication:
            return arguments[RelaunchConfiguration.environmentKey] == nil
                ? ("Relaunch the application preserving stored state.", "Stored state survives relaunch.")
                : ("Relaunch the application with a new launch configuration.", "The application runs again.")
        case .terminateApplication:
            return ("Terminate the application.", "The application is not running.")
        case .pressHome:
            return ("Press Home.", "The home screen is shown.")
        case .activateApplication:
            return ("Bring the application back to the foreground.", "The application is in the foreground.")
        case .pressBack:
            return ("Press back.", "Previous screen is shown.")
        case .dismissKeyboard:
            return arguments["method"] == "return"
                ? ("Press the keyboard's return key.", "The keyboard is hidden.")
                : ("Dismiss the keyboard.", "The keyboard is hidden.")
        case .scrollToElement:
            return ("Scroll to element\(selector.map { " '\($0)'" } ?? "").", "Element is on screen.")
        case .waitForElement:
            return ("Wait for element\(selector.map { " '\($0)'" } ?? "").", "Element appears.")
        }
    }

    // swiftlint:enable cyclomatic_complexity function_body_length
}
