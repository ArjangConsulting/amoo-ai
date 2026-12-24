#if os(macOS)
import AmooCore
import ApplicationServices
@testable import IOSDriver

/// An accessibility element that keeps its own text, selection and record of what was asked of it.
///
/// Unchecked because each test uses it from one task at a time.
final class FakeMacElement: MacUIElement, @unchecked Sendable {
    let role: String?
    let parent: (any MacUIElement)?
    let actions: [String]
    let isSecure: Bool
    var contents: String
    var pressStatus: AXError = .success
    var focusStatus: AXError = .success
    /// False for an element that exposes neither its character count nor its value.
    var exposesLength = true
    private(set) var pressCount = 0
    private(set) var isFocused = false
    private(set) var caretPoints: [CGPoint] = []
    private(set) var isAllSelected = false

    init(
        _ role: String?,
        in parent: FakeMacElement? = nil,
        actions: [String] = [],
        contents: String = "",
        isSecure: Bool = false
    ) {
        self.role = role
        self.parent = parent
        self.actions = actions
        self.contents = contents
        self.isSecure = isSecure
    }

    static func button(in parent: FakeMacElement? = nil) -> FakeMacElement {
        FakeMacElement(kAXButtonRole, in: parent, actions: [kAXPressAction])
    }

    /// A secure field never shows its contents, only as many bullets.
    var value: String? {
        isSecure ? String(repeating: "•", count: contents.utf16.count) : contents
    }

    var textLength: Int? {
        exposesLength ? contents.utf16.count : nil
    }

    func press() -> AXError {
        pressCount += 1
        return pressStatus
    }

    func focus() -> AXError {
        isFocused = focusStatus == .success
        return focusStatus
    }

    func selectAll() -> Bool {
        isAllSelected = exposesLength
        return exposesLength
    }

    func placeCaret(at point: CGPoint) {
        caretPoints.append(point)
    }

    /// What a text field does with one key: typing or deleting replaces a selection first.
    func receive(_ stroke: MacKeyStroke) {
        let hadSelection = isAllSelected
        if hadSelection {
            contents = ""
            isAllSelected = false
        }
        if let characters = stroke.characters {
            contents += characters
        } else if stroke.code == MacKeyCode.delete, !hadSelection {
            contents = String(contents.dropLast())
        }
    }
}

/// A running app on a display whose top-left corner is not the global origin.
final class FakeMacApp: MacAppTargeting, @unchecked Sendable {
    static let appID = "com.example.notes"
    static let displayOrigin = CGPoint(x: 1000, y: 500)

    let pid: pid_t = 4242
    var hit: FakeMacElement?
    var focused: FakeMacElement?
    var cover: String?
    /// False for an app that drops the keys posted to it.
    var takesKeys = true
    private(set) var hitTests: [CGPoint] = []
    private(set) var strokes: [MacKeyStroke] = []

    init(hit: FakeMacElement? = nil, focused: FakeMacElement? = nil) {
        self.hit = hit
        self.focused = focused
    }

    /// Background input that finds only this app and posts keys only to it, never to a real process.
    var input: SystemMacBackgroundInput {
        SystemMacBackgroundInput(
            findApp: { $0 == Self.appID ? self : nil },
            postStroke: { stroke, pid in self.receive(stroke, pid: pid) }
        )
    }

    func globalPoint(_ point: Point) -> CGPoint {
        CGPoint(x: Self.displayOrigin.x + point.x, y: Self.displayOrigin.y + point.y)
    }

    func element(at point: CGPoint) -> (any MacUIElement)? {
        hitTests.append(point)
        return hit
    }

    func focusedElement() -> (any MacUIElement)? {
        focused
    }

    func coveringProcess(at _: CGPoint) -> String? {
        cover
    }

    private func receive(_ stroke: MacKeyStroke, pid: pid_t) {
        guard pid == self.pid else { return }
        strokes.append(stroke)
        if takesKeys {
            (focused ?? hit)?.receive(stroke)
        }
    }
}
#endif
