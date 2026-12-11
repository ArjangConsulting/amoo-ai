import AmooCore

/// Selection as a generated Compose test checks it.
///
/// Compose reports `semantics { selected = true }` on an element whose role is not Tab (an icon
/// button, a chip) to accessibility as checkable and checked, with the state description "Selected"
/// ("Not selected" when off), and leaves the node's selected flag false. A generated
/// `assertIsSelected()` reads the semantics, so it passes where the selected flag alone says no, and a
/// generated `isOn()` check fails on such a node, which has no toggleable state, where the checked flag
/// alone says yes. On Android the live assertions read the pair the same way. Only the English state
/// descriptions are recognised; under another locale the flags are read as they are.
extension DriverToolExecutor {
    /// What decided an element's selection, and its value.
    struct ObservedSelection: Equatable {
        var isSelected: Bool
        /// `selected`: the node's selected flag. `checked_with_selection_state`: Compose selection
        /// reported as checked with a "Selected" or "Not selected" state description.
        var decidedBy: String
    }

    /// The state descriptions Compose gives a selectable element that is not a tab, and the
    /// selection each one means.
    static let composeSelectionStates: [String: Bool] = ["selected": true, "not selected": false]

    /// Whether `element` is a Compose selectable reported as checkable: its checked flag is its selection.
    static func checkedReportsSelection(_ element: ElementInfo, platform: Platform?) -> Bool {
        guard platform == .android, element.semantics?.isCheckable == true,
              let state = element.semantics?.stateDescription?.lowercased()
        else { return false }
        return composeSelectionStates[state] != nil
    }

    /// `element`'s selection as a generated test checks it; nil when the device reports none.
    static func observedSelection(of element: ElementInfo, platform: Platform?) -> ObservedSelection? {
        if checkedReportsSelection(element, platform: platform) {
            let state = element.semantics?.stateDescription?.lowercased() ?? ""
            let selected = element.semantics?.isChecked ?? composeSelectionStates[state] ?? false
            return ObservedSelection(isSelected: selected, decidedBy: "checked_with_selection_state")
        }
        return element.isSelected.map { ObservedSelection(isSelected: $0, decidedBy: "selected") }
    }
}
