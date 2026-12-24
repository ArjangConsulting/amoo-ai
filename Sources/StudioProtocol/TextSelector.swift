public extension StudioToolOperation {
    /// Tools that find an element by selector to act on it or to read its selection. Both the plan's
    /// visible-copy warnings and `generate test`'s count of steps found by text read this one list, so
    /// the two never disagree.
    static let elementActionTools: Set<String> = [
        "tap_element", "set_text", "fill_field", "scroll_to_element", "swipe_in_direction", "drag", "pinch",
        "assert_selected"
    ]

    /// Checks that warn about text only beside an id: by label alone, the text is what they check.
    static let elementCheckTools: Set<String> = [
        "assert_visible", "assert_not_visible", "assert_selected", "assert_enabled", "assert_checked",
        "assert_value"
    ]

    /// `label "…"` or `contains_text "…"` when the operation finds its element by text with no id, or
    /// checks one that has an id by text too, since all of a selector's fields must match. `nil`
    /// otherwise. A label `labelExpressions` maps is the project's own localized lookup, so it does not
    /// count. A drag counts when either its element or its drop target is found by text.
    func textSelector(labelExpressions: [String: String] = [:]) -> String? {
        let actsOnElement = Self.elementActionTools.contains(tool)
        let isCheck = Self.elementCheckTools.contains(tool)
        guard actsOnElement || isCheck else { return nil }
        let prefixes = tool == StudioTool.drag.rawValue ? ["", Self.dropTargetPrefix] : [""]
        return prefixes.lazy.compactMap { prefix in
            let hasID = ["id", "element_id"].contains { !(arguments[prefix + $0] ?? "").isEmpty }
            guard hasID ? isCheck : actsOnElement else { return nil }
            return textSelector(prefix: prefix, labelExpressions: labelExpressions)
        }.first
    }

    private func textSelector(prefix: String, labelExpressions: [String: String]) -> String? {
        func value(_ keys: String...) -> String? {
            keys.lazy.compactMap { arguments[prefix + $0] }.first { !$0.isEmpty }
        }
        if let label = value("label", "element_label") {
            return labelExpressions[label] == nil ? "label \"\(label)\"" : nil
        }
        return value("contains_text").map { "contains_text \"\($0)\"" }
    }
}
