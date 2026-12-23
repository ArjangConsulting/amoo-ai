#if os(macOS)
import AmooCore
import ApplicationServices

/// A running Mac app as background input uses it: where its elements are and what has focus.
///
/// ``MacTargetApp`` answers over the Accessibility API. Keeping it behind a protocol lets the rules
/// for when a step may run in the background be checked without touching a real app.
protocol MacAppTargeting {
    var pid: pid_t { get }

    /// `point`, given against the app's display as every macOS tool gives it, in global points.
    func globalPoint(_ point: Point) -> CGPoint

    /// The app's own topmost element at `point`, in global points, whatever covers it.
    func element(at point: CGPoint) -> (any MacUIElement)?

    func focusedElement() -> (any MacUIElement)?

    /// The process whose window would still be over `point` once this app is in front, or nil.
    func coveringProcess(at point: CGPoint) -> String?
}

/// One accessibility element of a Mac app: the few reads and writes background input makes.
protocol MacUIElement {
    var role: String? { get }
    var parent: (any MacUIElement)? { get }
    var actions: [String] { get }
    var value: String? { get }
    /// The length of the contents in UTF-16 units, or nil when the element exposes none.
    var textLength: Int? { get }
    var isSecure: Bool { get }

    func press() -> AXError
    func focus() -> AXError

    /// Selects all of the contents. False when their length cannot be read or the selection is refused.
    func selectAll() -> Bool

    /// Puts the caret before the character under `point`, in global points, else at the end of the text.
    func placeCaret(at point: CGPoint)
}

/// ``MacUIElement`` over a real accessibility element.
struct MacAXElement: MacUIElement {
    let element: AXUIElement

    var role: String? {
        MacAX.string(element, kAXRoleAttribute)
    }

    var parent: (any MacUIElement)? {
        MacAX.parent(element).map(Self.init)
    }

    var actions: [String] {
        MacAX.actions(element)
    }

    var value: String? {
        MacAX.string(element, kAXValueAttribute)
    }

    var textLength: Int? {
        MacAX.textLength(element)
    }

    var isSecure: Bool {
        MacAX.isSecure(element)
    }

    func press() -> AXError {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    func focus() -> AXError {
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    func selectAll() -> Bool {
        MacAX.selectAll(element)
    }

    func placeCaret(at point: CGPoint) {
        MacAX.placeCaret(in: element, at: point)
    }
}
#endif
