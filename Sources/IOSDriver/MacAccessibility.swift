#if os(macOS)
import AmooCore
import AppKit
import ApplicationServices

/// A running app on this Mac, addressed through the Accessibility API.
struct MacTargetApp: MacAppTargeting {
    let pid: pid_t
    let element: AXUIElement

    init?(appID: String) {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first else {
            return nil
        }
        pid = running.processIdentifier
        element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, SystemMacBackgroundInput.messagingTimeout)
    }

    /// `point`, given against the app's display as every macOS tool gives it, in global points.
    func globalPoint(_ point: Point) -> CGPoint {
        let origin = MacDisplays.hostDisplay(pid: pid).bounds.origin
        return CGPoint(x: origin.x + point.x, y: origin.y + point.y)
    }

    /// The app's own topmost element at `point`, whatever other app's window covers it: the element
    /// a click there reaches once the app is in front.
    func element(at point: CGPoint) -> (any MacUIElement)? {
        var hit: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(element, Float(point.x), Float(point.y), &hit)
        return status == .success ? hit.map(MacAXElement.init) : nil
    }

    func focusedElement() -> (any MacUIElement)? {
        MacAX.element(element, kAXFocusedUIElementAttribute).map(MacAXElement.init)
    }

    /// The process whose window would still be over `point` once this app is in front, or nil.
    ///
    /// Bringing the app forward puts its windows above every other app's ordinary windows, so those
    /// do not count. What stays above it does: the Dock, the menu bar, a notification, a system
    /// prompt, or another app's floating panel. A click lands on that, so a press must not reach past it.
    func coveringProcess(at point: CGPoint) -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, SystemMacBackgroundInput.messagingTimeout)
        var hit: AXUIElement?
        var owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success, owner != pid
        else { return nil }
        let running = NSRunningApplication(processIdentifier: owner)
        let layer = MacDisplays.windows(pid: owner).first { $0.frame.contains(point) }?.layer ?? 0
        if running?.activationPolicy == .regular, layer == 0 {
            return nil
        }
        return running?.localizedName ?? "process \(owner)"
    }
}

/// One on-screen window, in global points.
struct MacWindow {
    let number: CGWindowID
    let frame: CGRect
    /// The window's level: 0 for an ordinary window, higher for panels, the Dock, the menu bar.
    let layer: Int
}

/// The display a Mac app's main window is on, chosen as the companion chooses it, so geometry
/// from either side means the same thing.
enum MacDisplays {
    /// Shorter than this is a strip (menu bar, status item), not a window an app is shown in.
    static let minWindowHeight: CGFloat = 60

    /// The display under the centre of `pid`'s largest window, else the main display.
    static func hostDisplay(pid: pid_t) -> (id: CGDirectDisplayID, bounds: CGRect) {
        var id = CGMainDisplayID()
        if let window = mainWindowFrame(pid: pid) {
            var found: CGDirectDisplayID = 0
            var count: UInt32 = 0
            let centre = CGPoint(x: window.midX, y: window.midY)
            if CGGetDisplaysWithPoint(centre, 1, &found, &count) == .success, count > 0 {
                id = found
            }
        }
        return (id, CGDisplayBounds(id))
    }

    /// Pixels per point on `display`.
    static func scale(of display: CGDirectDisplayID) -> Double {
        guard let mode = CGDisplayCopyDisplayMode(display), mode.width > 0 else { return 1 }
        return Double(mode.pixelWidth) / Double(mode.width)
    }

    /// On-screen windows of `pid`, frontmost first.
    static func windows(pid: pid_t) -> [MacWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return MacWindow(number: number, frame: frame, layer: info[kCGWindowLayer as String] as? Int ?? 0)
        }
    }

    private static func mainWindowFrame(pid: pid_t) -> CGRect? {
        windows(pid: pid)
            .filter { $0.layer == 0 && $0.frame.height > minWindowHeight }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }?
            .frame
    }
}

/// Small typed reads and writes over the Accessibility API.
enum MacAX {
    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        copy(element, attribute) as? String
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func parent(_ element: AXUIElement) -> AXUIElement? {
        self.element(element, kAXParentAttribute)
    }

    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    static func isSecure(_ element: AXUIElement) -> Bool {
        string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String
    }

    /// Selects all of a text element's contents, so what is typed next replaces them. False when
    /// the length of the contents cannot be read: a guessed range could leave old text in place.
    static func selectAll(_ element: AXUIElement) -> Bool {
        guard let length = textLength(element) else { return false }
        return setSelectedRange(element, CFRange(location: 0, length: length))
    }

    /// The length of a text element's contents in UTF-16 units, as text ranges count them, or nil
    /// when the element exposes neither its character count nor its value.
    static func textLength(_ element: AXUIElement) -> Int? {
        contentLength(
            numberOfCharacters: copy(element, kAXNumberOfCharactersAttribute) as? Int,
            value: string(element, kAXValueAttribute)
        )
    }

    static func contentLength(numberOfCharacters: Int?, value: String?) -> Int? {
        numberOfCharacters ?? value?.utf16.count
    }

    /// Puts the caret before the character under `point`, else at the end of the text.
    static func placeCaret(in element: AXUIElement, at point: CGPoint) {
        var location = point
        var range = CFRange(location: 0, length: 0)
        if let position = AXValueCreate(.cgPoint, &location),
           let value = parameterized(element, kAXRangeForPositionParameterizedAttribute, position),
           CFGetTypeID(value) == AXValueGetTypeID(),
           AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) {
            _ = setSelectedRange(element, CFRange(location: range.location, length: 0))
            return
        }
        let length = (copy(element, kAXNumberOfCharactersAttribute) as? Int) ?? 0
        _ = setSelectedRange(element, CFRange(location: length, length: 0))
    }

    private static func setSelectedRange(_ element: AXUIElement, _ range: CFRange) -> Bool {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func parameterized(
        _ element: AXUIElement,
        _ attribute: String,
        _ parameter: CFTypeRef
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &value)
        return status == .success ? value : nil
    }
}

/// Virtual key codes (`kVK_*` from Carbon's Events.h) for the keys amoo presses.
enum MacKeyCode {
    static let returnKey: CGKeyCode = 36
    static let tab: CGKeyCode = 48
    static let space: CGKeyCode = 49
    static let delete: CGKeyCode = 51
    static let escape: CGKeyCode = 53
    static let home: CGKeyCode = 115
    static let pageUp: CGKeyCode = 116
    static let end: CGKeyCode = 119
    static let pageDown: CGKeyCode = 121
    static let leftArrow: CGKeyCode = 123
    static let rightArrow: CGKeyCode = 124
    static let downArrow: CGKeyCode = 125
    static let upArrow: CGKeyCode = 126
    /// Carries a typed character set as the event's Unicode string. Text views read the string;
    /// the code itself is the `A` key's.
    static let unicodeCarrier: CGKeyCode = 0

    // The code for a named key, nil for a character, which is typed as text. A flat table, one case
    // per key, with no logic to extract.
    // swiftlint:disable:next cyclomatic_complexity
    static func code(for key: KeyboardKey) -> CGKeyCode? {
        switch key {
        case .leftArrow: leftArrow
        case .rightArrow: rightArrow
        case .upArrow: upArrow
        case .downArrow: downArrow
        case .returnKey: returnKey
        case .escape: escape
        case .tab: tab
        case .space: space
        case .delete: delete
        case .home: home
        case .end: end
        case .pageUp: pageUp
        case .pageDown: pageDown
        case .character: nil
        }
    }
}
#endif
