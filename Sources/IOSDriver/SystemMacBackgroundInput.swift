import AmooCore
import AmooLogging
import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
#endif

/// ``MacBackgroundInputting`` over the Accessibility API, `CGEvent.postToPid` and ScreenCaptureKit.
///
/// Needs Accessibility and Screen Recording for the app amoo runs in (the terminal, or the agent's
/// host app); ``missingPermissions()`` names what is missing.
public struct SystemMacBackgroundInput: MacBackgroundInputting {
    static let logger = AmooLogger.forType(Self.self)

    public init() {}

    #if os(macOS)
    /// Bounds every Accessibility call, so an app that stops answering cannot hang a step.
    static let messagingTimeout: Float = 3
    /// How far up from the hit element a press looks for a control: a click on a button's label
    /// or icon presses the button.
    static let maxAncestorsWalked = 6
    /// Pause after each posted key event, so the app sees keys in order and at a typing pace.
    static let keyEventInterval: Swift.Duration = .milliseconds(8)
    /// How long `set_text` waits for the field to show what was typed: posted keys reach the app
    /// in its own time.
    static let readBackTimeout: Swift.Duration = .seconds(1)
    /// Roles whose press opens a menu. Menus track modally until they close, so the press would
    /// block, and a menu of an app that is not in front does not take input.
    static let menuRoles: Set<String> = [
        kAXPopUpButtonRole as String, kAXMenuButtonRole as String, kAXMenuBarItemRole as String
    ]
    /// Roles a click focuses for typing instead of pressing.
    static let textInputRoles: Set<String> = [
        kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String
    ]

    public func missingPermissions() -> [String] {
        var missing: [String] = []
        if !AXIsProcessTrusted() {
            missing.append("Accessibility")
        }
        if !CGPreflightScreenCaptureAccess() {
            missing.append("Screen Recording")
        }
        return missing
    }

    public func press(at point: Point, appID: String) async throws -> MacBackgroundResult {
        guard let app = MacTargetApp(appID: appID) else {
            return .needsForeground(reason: "\(appID) is not running")
        }
        let global = app.globalPoint(point)
        guard let hit = app.element(at: global) else {
            return .needsForeground(reason: "\(appID) has no element at \(Self.describe(point))")
        }
        if let cover = app.coveringProcess(at: global) {
            return .needsForeground(
                reason: "\(cover) has a window over \(Self.describe(point)), so a click lands there"
            )
        }
        var candidate: AXUIElement? = hit
        var walked = 0
        while let element = candidate, walked <= Self.maxAncestorsWalked {
            let role = MacAX.string(element, kAXRoleAttribute) ?? ""
            if role == kAXWindowRole as String || role == kAXApplicationRole as String {
                break
            }
            if Self.menuRoles.contains(role) {
                return .needsForeground(reason: "\(role) opens a menu, which needs \(appID) in front")
            }
            if Self.textInputRoles.contains(role) {
                return focus(element, role: role, caretAt: global, appID: appID)
            }
            if MacAX.actions(element).contains(kAXPressAction as String) {
                let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
                guard status == .success else {
                    return try Self.pressFailed(status, role: role, appID: appID)
                }
                Self.logger.debug(
                    "Pressed in the background",
                    context: "feature=macos-background action=press app=\(appID) role=\(role) walked=\(walked)"
                )
                return .done
            }
            candidate = MacAX.parent(element)
            walked += 1
        }
        let role = MacAX.string(hit, kAXRoleAttribute) ?? "element"
        return .needsForeground(reason: "the \(role) at \(Self.describe(point)) has no accessibility press action")
    }

    public func typeText(_ text: String, appID: String) async throws -> MacBackgroundResult {
        guard let app = MacTargetApp(appID: appID) else {
            return .needsForeground(reason: "\(appID) is not running")
        }
        guard app.focusedElement() != nil else {
            return .needsForeground(reason: "nothing in \(appID) has keyboard focus")
        }
        await postText(text, to: app.pid)
        Self.logger.debug(
            "Typed in the background",
            context: "feature=macos-background action=type app=\(appID) characters=\(text.count)"
        )
        return .done
    }

    public func replaceText(at point: Point, with text: String, appID: String) async throws -> MacBackgroundResult {
        guard let app = MacTargetApp(appID: appID) else {
            return .needsForeground(reason: "\(appID) is not running")
        }
        guard let field = app.element(at: app.globalPoint(point)).flatMap(Self.textInput(containing:)) else {
            return .needsForeground(reason: "no text field of \(appID) at \(Self.describe(point))")
        }
        let focused = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard focused == .success else {
            return .needsForeground(reason: "the text field would not take focus (AXError \(focused.rawValue))")
        }
        guard MacAX.selectAll(field) else {
            return .needsForeground(reason: "the text field's contents could not be selected")
        }
        if text.isEmpty {
            await postKey(MacKeyCode.delete, to: app.pid)
        } else {
            await postText(text, to: app.pid)
        }
        let readBack = MacAX.isSecure(field) ? true : await Self.reads(field, text)
        guard readBack else {
            return .needsForeground(reason: "the text field did not read back what was typed")
        }
        Self.logger.debug(
            "Replaced text in the background",
            context: "feature=macos-background action=set_text app=\(appID) characters=\(text.count)"
        )
        return .done
    }

    public func clearText(characterCount: Int?, appID: String) async throws -> MacBackgroundResult {
        guard let app = MacTargetApp(appID: appID) else {
            return .needsForeground(reason: "\(appID) is not running")
        }
        guard let focused = app.focusedElement() else {
            return .needsForeground(reason: "nothing in \(appID) has keyboard focus")
        }
        if let characterCount {
            for _ in 0 ..< max(characterCount, 0) {
                await postKey(MacKeyCode.delete, to: app.pid)
            }
            return .done
        }
        guard MacAX.selectAll(focused) else {
            return .needsForeground(reason: "the focused element's contents could not be selected")
        }
        await postKey(MacKeyCode.delete, to: app.pid)
        return .done
    }

    public func pressKey(
        _ key: KeyboardKey,
        modifiers: Set<KeyModifier>,
        appID: String
    ) async throws -> MacBackgroundResult {
        guard modifiers.isEmpty else {
            return .needsForeground(reason: "keyboard shortcuts go through the menu bar, which needs \(appID) in front")
        }
        guard let app = MacTargetApp(appID: appID) else {
            return .needsForeground(reason: "\(appID) is not running")
        }
        if let code = MacKeyCode.code(for: key) {
            await postKey(code, to: app.pid)
        } else if case let .character(character) = key {
            await postText(String(character), to: app.pid)
        }
        return .done
    }

    public func cursorLocation() -> Point? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        return Point(x: location.x, y: location.y)
    }

    public func moveCursor(to point: Point) {
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: point.y))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: Helpers

    /// Focuses `element` and puts the caret at the character under `point`, where a click would.
    private func focus(
        _ element: AXUIElement,
        role: String,
        caretAt point: CGPoint,
        appID: String
    ) -> MacBackgroundResult {
        let status = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard status == .success else {
            return .needsForeground(reason: "the \(role) would not take focus (AXError \(status.rawValue))")
        }
        MacAX.placeCaret(in: element, at: point)
        Self.logger.debug(
            "Focused in the background",
            context: "feature=macos-background action=focus app=\(appID) role=\(role)"
        )
        return .done
    }

    /// Whether `field` shows `text` within ``readBackTimeout``.
    private static func reads(_ field: AXUIElement, _ text: String) async -> Bool {
        let deadline = ContinuousClock.now + readBackTimeout
        while MacAX.string(field, kAXValueAttribute) != text {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private static func textInput(containing element: AXUIElement) -> AXUIElement? {
        var candidate: AXUIElement? = element
        var walked = 0
        while let current = candidate, walked <= maxAncestorsWalked {
            if textInputRoles.contains(MacAX.string(current, kAXRoleAttribute) ?? "") {
                return current
            }
            candidate = MacAX.parent(current)
            walked += 1
        }
        return nil
    }

    private func postText(_ text: String, to pid: pid_t) async {
        for character in text {
            switch character {
            case "\n", "\r", "\r\n":
                await postKey(MacKeyCode.returnKey, to: pid)
            case "\t":
                await postKey(MacKeyCode.tab, to: pid)
            default:
                await postKey(MacKeyCode.unicodeCarrier, characters: String(character), to: pid)
            }
        }
    }

    /// Posts a key down and up straight to `pid`, from a private event source so keys the user is
    /// holding down are not mixed in.
    private func postKey(_ code: CGKeyCode, characters: String? = nil, to pid: pid_t) async {
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown) else { continue }
            event.flags = []
            if let characters {
                let units = Array(characters.utf16)
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            event.postToPid(pid)
            try? await Task.sleep(for: Self.keyEventInterval)
        }
    }

    static func describe(_ point: Point) -> String {
        "(\(Int(point.x.rounded())), \(Int(point.y.rounded())))"
    }

    #else
    public func missingPermissions() -> [String] {
        ["a Mac"]
    }

    public func press(at _: Point, appID _: String) async -> MacBackgroundResult {
        Self.unavailable
    }

    public func typeText(_: String, appID _: String) async -> MacBackgroundResult {
        Self.unavailable
    }

    public func replaceText(at _: Point, with _: String, appID _: String) async -> MacBackgroundResult {
        Self.unavailable
    }

    public func clearText(characterCount _: Int?, appID _: String) async -> MacBackgroundResult {
        Self.unavailable
    }

    public func pressKey(_: KeyboardKey, modifiers _: Set<KeyModifier>, appID _: String) async -> MacBackgroundResult {
        Self.unavailable
    }

    public func screenshot(appID _: String, options _: ScreenshotRequestOptions) async throws -> ScreenshotData {
        throw AmooError.unsupportedCapability(
            key: "platform.macos",
            reason: "driving a Mac needs amoo running on that Mac"
        )
    }

    public func cursorLocation() -> Point? {
        nil
    }

    public func moveCursor(to _: Point) {}

    private static let unavailable = MacBackgroundResult
        .needsForeground(reason: "driving a Mac needs amoo running on that Mac")
    #endif
}
