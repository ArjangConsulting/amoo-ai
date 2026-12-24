public extension StudioToolOperation {
    /// Tools that act on an element they find by selector. Both the plan's visible-copy warnings and
    /// `generate test`'s count of steps found by text read this one list, so the two never disagree.
    static let elementActionTools: Set<String> = [
        "tap_element", "set_text", "fill_field", "scroll_to_element", "swipe_in_direction", "drag", "pinch"
    ]

    /// `label "…"` or `contains_text "…"` when the operation acts on an element it finds by text with
    /// no id, or `nil`. A label `labelExpressions` maps is the project's own localized lookup, so it
    /// does not count. A drag counts when either its element or its drop target is found by text.
    func textSelector(labelExpressions: [String: String] = [:]) -> String? {
        guard Self.elementActionTools.contains(tool) else { return nil }
        let prefixes = tool == StudioTool.drag.rawValue ? ["", Self.dropTargetPrefix] : [""]
        return prefixes.lazy.compactMap { textSelector(prefix: $0, labelExpressions: labelExpressions) }.first
    }

    private func textSelector(prefix: String, labelExpressions: [String: String]) -> String? {
        func value(_ keys: String...) -> String? {
            keys.lazy.compactMap { arguments[prefix + $0] }.first { !$0.isEmpty }
        }
        guard value("id", "element_id") == nil else { return nil }
        if let label = value("label", "element_label") {
            return labelExpressions[label] == nil ? "label \"\(label)\"" : nil
        }
        return value("contains_text").map { "contains_text \"\($0)\"" }
    }
}
