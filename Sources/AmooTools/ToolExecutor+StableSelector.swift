import AmooCore

/// A step that finds its element by text, or taps a screen point, works today and breaks when the
/// copy, the language, the layout or the screen size changes, and so does the test generated from
/// it. Such a step's result says so: it names the matched element's id when it has one, so the
/// flow can use it, and otherwise asks for one to be added to the app.
extension DriverToolExecutor {
    /// The result of `tool` with the type of the element it acted on, and advice when it did not find
    /// that element by id.
    func notingTarget(_ result: ToolResult, tool: String, arguments: [String: String]) -> ToolResult {
        var noted = result
        noted.targetElementType = result.isError ? nil : recordedTargetType(toolName: tool)
        noted.targetToolkitType = result.isError ? nil : recordedTargetToolkitType(toolName: tool)
        return Self.advisingStableSelector(
            noted, tool: tool, arguments: arguments, matchedID: ResolvedTargetType.current?.elementID
        )
    }

    /// The result of `tool`, with a `selector_advice` field and a warning when it did not find its
    /// element by id. `matchedID` is the identifier of the element the call resolved, if any.
    static func advisingStableSelector(
        _ result: ToolResult,
        tool: String,
        arguments: [String: String],
        matchedID: String?
    ) -> ToolResult {
        guard !result.isError, let advice = stableSelectorAdvice(tool: tool, arguments: arguments, matchedID: matchedID)
        else { return result }
        var advised = result
        var fields = advised.structuredContent?.objectValue ?? [:]
        var summary = ["kind": Value.string(advice.kind)]
        summary["element_id"] = advice.elementID.map(Value.string)
        fields["selector_advice"] = .object(summary)
        let warnings = fields["warnings"]?.arrayValue ?? []
        fields["warnings"] = .array(warnings + [.string(advice.message)])
        advised.structuredContent = .object(fields)
        advised.content += "\n⚠️ \(advice.message)"
        return advised
    }

    /// Tools that act on one element. An assertion or wait that finds text checks that text, so its
    /// label is the point, not a fragile selector.
    static let elementActionTools: Set<String> = ["tap_element", "set_text", "fill_field", "scroll_to_element"]

    struct StableSelectorAdvice: Equatable {
        /// `use_id` when the element has an id the step did not use, `add_id` when it has none,
        /// `screen_point` for a coordinate gesture.
        let kind: String
        let elementID: String?
        let message: String
    }

    static func stableSelectorAdvice(
        tool: String,
        arguments: [String: String],
        matchedID: String?
    ) -> StableSelectorAdvice? {
        if tool == "tap" {
            return StableSelectorAdvice(
                kind: "screen_point",
                elementID: nil,
                message: "Tapped a screen point, which moves with the layout and screen size. Use tap_element"
                    + " with the element's id, from find_elements."
            )
        }
        guard elementActionTools.contains(tool), (arguments["id"] ?? "").isEmpty,
              ["label", "contains_text", "description"].contains(where: { !(arguments[$0] ?? "").isEmpty })
        else { return nil }
        if let matchedID {
            return StableSelectorAdvice(
                kind: "use_id",
                elementID: matchedID,
                message: "Found by its text, which changes with copy and language. The element has id"
                    + " \"\(matchedID)\": use id=\(matchedID) so this step and its generated test stay stable."
            )
        }
        return StableSelectorAdvice(
            kind: "add_id",
            elementID: nil,
            message: "Found by its text: the element has no accessibility identifier (iOS) or test tag"
                + " (Android), so this step and its generated test break when the copy or language changes."
                + " Add one to the app."
        )
    }
}
