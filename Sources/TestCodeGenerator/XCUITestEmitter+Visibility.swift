import StudioProtocol

/// `assert_visible` as XCUITest, with the meaning it has live.
///
/// Live, the iOS companion reads visibility from geometry: a part of the element's frame lies inside the
/// app's frame and inside every container's, up to its window. What covers the element, or whether a tap
/// would reach it, does not matter, so a plain container (SwiftUI's `.accessibilityElement(children:
/// .contain)`), which XCUITest never reports as hittable, is visible. A missing, zero-sized, off-screen or
/// scrolled-out element is not. Steps that send a gesture still wait with `waitForHittability`.
extension XCUITestEmitter {
    /// The wait of `assert_visible`. A context that binds `waitForHittability` and no `waitForVisibility`
    /// owns this wait too, as it did before the two were told apart.
    static func visibilityWait(
        _ variable: String,
        _ operation: StudioToolOperation,
        context: StudioTestContext?
    ) throws -> String {
        if rendersOptionalStep {
            return try waitCall(.visibility, variable, operation, context: context)
        }
        let usesHittability = context?.waitBindings[XCUITestWait.hittability.name] != nil
            && context?.waitBindings[XCUITestWait.visibility.name] == nil
        return try waitCall(usesHittability ? .hittability : .visibility, variable, operation, context: context)
    }

    /// Emitted only into a test that calls `waitForVisibility`.
    static func visibilityHelper(for target: Target) -> String {
        visibilityWaitHelper + (target == .macos ? macOnScreenHelper : onScreenHelper)
    }

    /// `isOnScreen` takes a failed query as "not yet", since a screen that is still changing can fail one, so
    /// the failure message asks again and says what XCTest answers.
    private static let visibilityWaitHelper = """
        private func waitForVisibility(
            _ element: XCUIElement,
            named name: String = "Element",
            timeout: TimeInterval? = nil,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            XCTAssertTrue(
                isOnScreen(element, timeout: timeout ?? defaultTimeout),
                "\\(name) was not visible before the timeout.\\(snapshotError(for: element))"
                    + "\\n\\(element.debugDescription)",
                file: file,
                line: line
            )
        }

        private func isOnScreen(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
            let deadline: Date = .now.addingTimeInterval(timeout)
            // Until the element exists there is no frame to read, so nothing is snapshotted.
            guard element.wait(for: \\.exists, toEqual: true, timeout: timeout) else {
                return false
            }
            while !isOnScreen(element) {
                guard Date.now < deadline else {
                    return false
                }
                RunLoop.current.run(until: .now.addingTimeInterval(0.1))
            }
            return true
        }

        /// Why XCTest could not read `element` or the app, such as a query that matches several
        /// elements, on a line of its own; empty when it could.
        private func snapshotError(for element: XCUIElement) -> String {
            for queried: XCUIElement in [element, app] {
                do {
                    _ = try queried.snapshot()
                } catch {
                    return "\\n\\(error.localizedDescription)"
                }
            }
            return ""
        }


    """

    /// The companion reads XCTest's `visibleFrame`, which the public snapshot lacks: the element's frame
    /// cut to each container's, starting over at a window. This walks the app's snapshot to the same
    /// result. An element the app's snapshot leaves out (some picker wheels, another app's element behind
    /// a context's own lookup) has no containers to read, so it has to be hittable.
    private static let onScreenHelper = """
        /// Whether a part of `element` lies inside the app and every container it is in. An element
        /// that something covers, or that takes no taps, still counts.
        private func isOnScreen(_ element: XCUIElement) -> Bool {
            guard let target: any XCUIElementSnapshot = try? element.snapshot(),
                  !target.frame.isEmpty,
                  let root: any XCUIElementSnapshot = try? app.snapshot() else {
                return false
            }
            var matches: [(frame: CGRect, visible: CGRect)] = []
            var pending: [(node: any XCUIElementSnapshot, area: CGRect)] = [(root, root.frame)]
            while let (node, area): (any XCUIElementSnapshot, CGRect) = pending.popLast() {
                let isWindow: Bool = node.elementType == .window
                let visible: CGRect = isWindow ? node.frame : node.frame.intersection(area)
                if node.elementType == target.elementType,
                   node.identifier == target.identifier,
                   node.label == target.label {
                    matches.append((node.frame, visible))
                }
                pending += node.children.map { ($0, visible) }
            }
            guard !matches.isEmpty else {
                return element.exists && element.isHittable
            }
            // One that moved between the two snapshots is still the element when nothing else matches.
            let same: [(frame: CGRect, visible: CGRect)] = matches.count == 1
                ? matches
                : matches.filter { $0.frame == target.frame }
            return same.contains { !$0.visible.isEmpty && $0.visible.intersects(root.frame) }
        }


    """

    /// On a Mac, XCTest's `visibleFrame` falls back to the element's own frame when a container leaves
    /// nothing of it, and the companion compares that with the display that shows the app's window: the
    /// largest, since `firstMatch` can be a strip such as the app's menu-bar extra on another display. The
    /// bounds are the companion's too (`XCUITestBridge.macFrontWindow`).
    private static let macOnScreenHelper = """
        /// Whether a part of `element` lies on the display that shows the app's window. An element
        /// that something covers, or that takes no clicks, still counts.
        private func isOnScreen(_ element: XCUIElement) -> Bool {
            guard let frame: CGRect = try? element.snapshot().frame, !frame.isEmpty else {
                return false
            }
            var display: CGDirectDisplayID = CGMainDisplayID()
            // Each frame is a query of its own, so only the first few windows are read. One this
            // short is a strip, such as a menu-bar extra, not the window the app is shown in.
            let windows: [CGRect] = app.windows.allElementsBoundByIndex.prefix(8)
                .compactMap { try? $0.snapshot().frame.standardized }
                .filter { !$0.isEmpty && $0.height > 60 }
            if let window: CGRect = windows
                .max(by: { $0.width * $0.height < $1.width * $1.height }) {
                var found: CGDirectDisplayID = 0
                var count: UInt32 = 0
                let centre = CGPoint(x: window.midX, y: window.midY)
                if CGGetDisplaysWithPoint(centre, 1, &found, &count) == .success, count > 0 {
                    display = found
                }
            }
            return frame.intersects(CGDisplayBounds(display))
        }


    """
}
