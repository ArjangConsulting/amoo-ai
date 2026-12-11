import AmooCore

/// Selection as a generated Compose test checks it.
///
/// Compose reports `semantics { selected = true }` on an element whose role is not Tab (an icon
/// button, a chip) to accessibility as checkable and checked, with the state description "Selected"
/// ("Not selected" when off), and leaves the node's selected flag false. A generated
/// `assertIsSelected()` reads the semantics, so it passes where the selected flag alone says no, and a
/// generated `isOn()` check fails on such a node, which has no toggleable state, where the checked flag
/// alone says yes. On Android the live assertions read the pair the same way.
///
/// The description is in the device's language, or the app's own. The Android companion reads
/// Compose's `selected` and `not_selected` strings from the app in every locale it ships and marks a
/// node whose description is one of them with `composeSelection` (`selected` / `not_selected`). The
/// English pair is recognised as well, for a companion that does not send the mark yet.
extension DriverToolExecutor {
    /// What decided an element's selection, and its value.
    struct ObservedSelection: Equatable {
        var isSelected: Bool
        /// `selected`: the node's selected flag. `checked_with_selection_state`: Compose selection
        /// reported as checked with a "Selected" or "Not selected" state description.
        var decidedBy: String
    }

    /// Compose's English state descriptions for a selectable that is not a tab, and the selection each
    /// one means: the fallback when the companion sends no `composeSelection` mark.
    static let englishComposeSelectionStates: [String: Bool] = ["selected": true, "not selected": false]

    /// The companion's `composeSelection` mark and the selection it means.
    static let composeSelectionMarks: [String: Bool] = ["selected": true, "not_selected": false]

    /// The selection `element`'s state description stands for, when it is Compose's selection state
    /// in any language; nil otherwise.
    static func composeSelection(of element: ElementInfo) -> Bool? {
        if let mark = element.semantics?.attributes["composeSelection"] {
            return composeSelectionMarks[mark]
        }
        guard let state = element.semantics?.stateDescription else { return nil }
        return englishComposeSelectionStates[state.trimmingCharacters(in: .whitespaces).lowercased()]
    }

    /// Whether `element` is a Compose selectable reported as checkable: its checked flag is its selection.
    static func checkedReportsSelection(_ element: ElementInfo, platform: Platform?) -> Bool {
        guard platform == .android, element.semantics?.isCheckable == true else { return false }
        return composeSelection(of: element) != nil
    }

    /// `element`'s selection as a generated test checks it; nil when the device reports none.
    static func observedSelection(of element: ElementInfo, platform: Platform?) -> ObservedSelection? {
        if checkedReportsSelection(element, platform: platform) {
            let selected = element.semantics?.isChecked ?? composeSelection(of: element) ?? false
            return ObservedSelection(isSelected: selected, decidedBy: "checked_with_selection_state")
        }
        return element.isSelected.map { ObservedSelection(isSelected: $0, decidedBy: "selected") }
    }
}
