import TestSession

/// What a recording has proved was on screen so far, for a tap that expects an element to go.
///
/// Each entry holds what one step said of one element. A step names an element by id, label or a part of
/// its label, and a later one can name the same element another way, so entries are compared field by
/// field: a field that both state must agree, and one that only one of them states does not.
struct ShownElements {
    private struct Element: Hashable {
        var id: String?
        var label: String?
        /// A part of the label, when the step gave no more.
        var labelPart: String?

        var isEmpty: Bool {
            id == nil && label == nil && labelPart == nil
        }

        /// Whether this is an element `selector` asks for, as far as the recording can tell: at least one
        /// of the selector's fields is proved, and none is contradicted.
        func satisfies(_ selector: Self) -> Bool {
            let answers = [
                selector.id.flatMap { wanted in id.map { $0 == wanted } },
                selector.label.flatMap(isLabelled),
                selector.labelPart.flatMap(hasLabel(containing:))
            ].compactMap(\.self)
            return answers.contains(true) && !answers.contains(false)
        }

        /// Whether the label is `wanted`, or nil when the recording does not say.
        private func isLabelled(_ wanted: String) -> Bool? {
            if let label {
                return label == wanted
            }
            guard let labelPart, !wanted.contains(labelPart) else { return nil }
            return false
        }

        private func hasLabel(containing part: String) -> Bool? {
            if let label {
                return label.contains(part)
            }
            return labelPart?.contains(part) == true ? true : nil
        }
    }

    /// Tools that find their element on screen, or fail.
    private static let actingTools: Set<String> = [
        "tap_element", "set_text", "fill_field", "scroll_to_element", "swipe_in_direction", "drag", "pinch"
    ]

    /// Tools after which nothing shown before is known to be on screen.
    private static let restartingTools: Set<String> = ["device_launch_app", "device_terminate_app"]

    private var elements = Set<Element>()

    /// Whether the review reads `action`: a failed or an `optional` one proves nothing. An optional restart
    /// of the app still makes this forget what was shown before it.
    mutating func isReviewed(_ action: SessionAction, optional: Bool) -> Bool {
        guard !action.isError else { return false }
        if optional, Self.restartingTools.contains(action.toolName) {
            elements.removeAll()
        }
        return !optional
    }

    /// Adds what a successful `action` proved was on screen, and removes what it proved was gone.
    mutating func record(_ action: SessionAction) {
        if Self.restartingTools.contains(action.toolName) {
            elements.removeAll()
        }
        for observed in action.observedElements {
            insert(Element(id: Self.stated(observed.id), label: Self.stated(observed.label)))
        }
        if action.toolName == "assert_absent" {
            // Gone from one parent is not gone from the screen.
            if (action.arguments["parent_id"] ?? "").isEmpty {
                remove(action.arguments)
            }
        } else if action.toolName.hasPrefix("assert_") || Self.actingTools.contains(action.toolName) {
            insert(action.arguments)
        }
    }

    /// Adds the element `arguments` select, the parent it was found in and, for a drag, the drop target.
    mutating func insert(_ arguments: [String: String]) {
        for prefix in ["", "to_"] {
            insert(Self.element(arguments, prefix: prefix))
            insert(Element(id: Self.value(arguments, ["\(prefix)parent_id"])))
        }
    }

    /// Removes every element `arguments` select and returns whether there was one.
    @discardableResult
    mutating func remove(_ arguments: [String: String]) -> Bool {
        let selector = Self.element(arguments)
        let gone = elements.filter { $0.satisfies(selector) }
        elements.subtract(gone)
        return !gone.isEmpty
    }

    private mutating func insert(_ element: Element) {
        if !element.isEmpty {
            elements.insert(element)
        }
    }

    private static func element(_ arguments: [String: String], prefix: String = "") -> Element {
        Element(
            id: value(arguments, ["\(prefix)id", "\(prefix)element_id"]),
            label: value(arguments, ["\(prefix)label", "\(prefix)element_label"]),
            labelPart: value(arguments, ["\(prefix)contains_text"])
        )
    }

    private static func value(_ arguments: [String: String], _ keys: [String]) -> String? {
        keys.lazy.compactMap { stated(arguments[$0]) }.first
    }

    private static func stated(_ value: String?) -> String? {
        value.flatMap { $0.isEmpty ? nil : $0 }
    }
}
