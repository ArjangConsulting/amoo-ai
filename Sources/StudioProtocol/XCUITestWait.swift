/// The wait helpers a generated XCUITest calls, one entry per helper: its name, and what the passes that
/// read generated source line by line need to know of it.
package enum XCUITestWait: String, CaseIterable, Sendable {
    case existence = "waitForExistence"
    case hittability = "waitForHittability"
    case visibility = "waitForVisibility"
    case absence = "waitForAbsence"
    case selection = "waitForSelection"
    case enabled = "waitForEnabled"
    case selectedCount = "waitForSelectedCount"

    /// The helper's name, also its key in a context's `waitBindings`.
    package var name: String {
        rawValue
    }

    /// How a call of the helper starts.
    package var callPrefix: String {
        "\(name)("
    }

    /// Whether it waits for an element to be there, so that right after the same wait it proves nothing.
    package var provesPresence: Bool {
        switch self {
        case .existence, .hittability, .visibility: true
        case .absence, .selection, .enabled, .selectedCount: false
        }
    }

    /// The SwiftTestCommonsXCUI element wait the pasted helper forwards to when a test uses the library,
    /// or `nil` when the helper keeps its own body.
    package var testCommonsMethod: String? {
        switch self {
        case .existence: "waitToExist"
        case .hittability: "waitToBeHittable"
        case .absence: "waitToDisappear"
        case .visibility, .selection, .enabled, .selectedCount: nil
        }
    }
}
