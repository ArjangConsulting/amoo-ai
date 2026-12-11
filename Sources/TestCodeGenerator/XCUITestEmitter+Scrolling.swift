import StudioProtocol

extension XCUITestEmitter {
    /// Scrolls with the generated `scrollToElement` helper (up to `max_attempts`, default 8), then
    /// waits on the element so a target that never appears fails the test where it was expected.
    ///
    /// The helper is the live tool's algorithm, so a replayed test reaches rows the recording did:
    /// it scrolls straight at an element the hierarchy already holds, else pages in `direction`, and
    /// reverses once at the end of the content. A context can bind `scrollToElement` to the project's
    /// own helper with `{{element}}`, `{{direction}}`, `{{attempts}}` and `{{distance}}`.
    static func scrollToElementStatement(
        for operation: StudioToolOperation,
        context: StudioTestContext?,
        localNames: inout LocalNameAllocator,
        lookups: inout [String: String]
    ) throws -> String {
        // The target may be off screen until the scroll, so its single match is checked after it.
        let (_, variable, declaration) = try lookup(
            operation, context: context, localNames: &localNames, lookups: &lookups, checksSingleMatch: false
        )
        let check = try singleMatchCheck(operation, variable: variable, context: context)
        let direction = operation.arguments["direction"]?.lowercased() ?? "down"
        // Validates the direction the same way every other scroll is validated.
        _ = try GestureDirection.gestureDirection(for: "scroll", rawDirection: direction)
        let attempts = operation.arguments["max_attempts"].flatMap(Int.init) ?? 8
        let distance = operation.arguments["distance"].flatMap(Double.init)
        let scroll: String
        if let template = context?.waitBindings["scrollToElement"] {
            scroll = fillingPromptFlag(template).replacingOccurrences(of: "{{element}}", with: variable)
                .replacingOccurrences(of: "{{direction}}", with: literal(direction))
                .replacingOccurrences(of: "{{attempts}}", with: String(attempts))
                .replacingOccurrences(of: "{{distance}}", with: distance.map { String($0) } ?? "nil")
        } else if let shared = testCommonsScroll(
            operation, variable: variable, direction: direction, attempts: attempts
        ) {
            scroll = shared
        } else {
            let cap = distance.map { ", maximumDistance: \($0)" } ?? ""
            scroll = "scrollToElement(\(variable), direction: \(literal(direction)), maxAttempts: \(attempts)\(cap))"
        }
        return try """
        \(declaration)
        \(indent)\(scroll)
        \(check)
        \(indent)\(waitCall("waitForHittability", variable, operation, context: context))
        """
    }

    /// The generated `scrollToElement`, emitted only into a test that scrolls to an element.
    ///
    /// It mirrors amoo's `scroll_to_element`: a page is 60% of the screen, capped by the recorded
    /// `distance`; an element the hierarchy already holds is dragged toward directly; a drag that
    /// moves fewer than three elements by more than two points means the content ended, and the
    /// direction reverses once. The drag is slow and holds before lifting, so the list stops where
    /// the finger does instead of flinging past rows.
    ///
    /// With the keyboard on screen (its frame inside the app's, since a dismissed keyboard lingers in
    /// the tree), the page and the drag are measured in the area above it, so every drag starts and ends
    /// there (it travels at most 60% of the area about its centre), and an element under the keyboard is
    /// not yet reached, as the live tool's `scrollArea` and `isCovered` do. A drag through the screen's
    /// centre would land on keys and move nothing.
    ///
    /// The steps are separate small functions, with typed locals and lines under 100 characters, so a
    /// strict SwiftLint configuration (`function_body_length`, `explicit_type_interface`) accepts them.
    static let scrollToElementHelper = #"""
        private func scrollToElement(
            _ element: XCUIElement,
            direction: String = "down",
            maxAttempts: Int = 8,
            maximumDistance: CGFloat? = nil
        ) {
            let opposite: [String: String] = [
                "down": "up", "up": "down", "left": "right", "right": "left"
            ]
            var paging: String = direction
            var reversed: Bool = false
            for _ in 0 ..< maxAttempts {
                let area: CGRect = scrollArea()
                if scrollReached(element, in: area) {
                    return
                }
                let before: [String: CGPoint] = scrollLayout()
                scrollDrag(toward: element, paging: paging, in: area, maximumDistance: maximumDistance)
                if !scrollContentMoved(from: before, to: scrollLayout()) {
                    if reversed {
                        return
                    }
                    reversed = true
                    paging = opposite[paging] ?? paging
                }
            }
        }

        /// The app's frame, or with the keyboard on screen the part of it above the keyboard.
        private func scrollArea() -> CGRect {
            let screen: CGRect = app.frame
            let keyboard: XCUIElement = app.keyboards.firstMatch
            guard keyboard.exists else {
                return screen
            }
            let keys: CGRect = keyboard.frame.intersection(screen)
            guard !keys.isNull, keys.width > 1, keys.height > 1 else {
                return screen
            }
            let height: CGFloat = max(0, keys.minY - screen.minY)
            return CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: height)
        }

        /// Whether `element` is hittable with its centre in `area`; one under the keyboard is not.
        private func scrollReached(_ element: XCUIElement, in area: CGRect) -> Bool {
            guard element.exists, element.isHittable else {
                return false
            }
            let frame: CGRect = element.frame
            return area == app.frame || area.contains(CGPoint(x: frame.midX, y: frame.midY))
        }

        /// One slow drag about `area`'s centre: toward an element the hierarchy holds, else a page.
        private func scrollDrag(
            toward element: XCUIElement,
            paging: String,
            in area: CGRect,
            maximumDistance: CGFloat?
        ) {
            let vertical: Bool = paging == "up" || paging == "down"
            var travel: CGFloat = (vertical ? area.height : area.width) * 0.6
            if let maximumDistance {
                travel = min(travel, maximumDistance)
            }
            var toward: String = paging
            let frame: CGRect = element.exists ? element.frame : .zero
            let offset: CGFloat = vertical ? frame.midY - area.midY : frame.midX - area.midX
            if !frame.isEmpty, abs(offset) >= 10 {
                travel = min(abs(offset), travel)
                let forward: Bool = offset > 0
                toward = vertical ? (forward ? "down" : "up") : (forward ? "right" : "left")
            }
            let finger: CGVector = switch toward {
            case "down": CGVector(dx: 0, dy: -travel)
            case "up": CGVector(dx: 0, dy: travel)
            case "right": CGVector(dx: -travel, dy: 0)
            default: CGVector(dx: travel, dy: 0)
            }
            let origin: CGPoint = app.frame.origin
            let start: XCUICoordinate = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: area.midX - origin.x - finger.dx / 2,
                dy: area.midY - origin.y - finger.dy / 2
            ))
            start.press(
                forDuration: 0.05,
                thenDragTo: start.withOffset(finger),
                withVelocity: .slow,
                thenHoldForDuration: 0.2
            )
        }

        /// The centre of each element with an id or label, keyed by both and their occurrence.
        private func scrollLayout() -> [String: CGPoint] {
            guard let root = try? app.snapshot() else {
                return [:]
            }
            var positions: [String: CGPoint] = [:]
            var occurrences: [String: Int] = [:]
            var pending: [any XCUIElementSnapshot] = [root]
            while let node = pending.popLast(), positions.count < 300 {
                pending.append(contentsOf: node.children.reversed())
                guard !node.identifier.isEmpty || !node.label.isEmpty else {
                    continue
                }
                let base: String = "\(node.identifier)|\(node.label)"
                let occurrence: Int = occurrences[base, default: 0]
                occurrences[base] = occurrence + 1
                positions["\(base)|\(occurrence)"] = CGPoint(x: node.frame.midX, y: node.frame.midY)
            }
            return positions
        }

        /// Whether a drag moved the content: three elements (or all, if fewer) moved over two points.
        private func scrollContentMoved(
            from before: [String: CGPoint],
            to after: [String: CGPoint]
        ) -> Bool {
            let shifted: Int = after.filter { key, point in
                guard let old = before[key] else {
                    return true
                }
                return abs(old.x - point.x) > 2 || abs(old.y - point.y) > 2
            }.count
            let vanished: Int = before.keys.filter { after[$0] == nil }.count
            return shifted + vanished >= min(3, max(1, max(before.count, after.count)))
        }


    """#

    static func gestureMethod(_ direction: GestureDirection) -> String {
        switch direction {
        case .up: "swipeUp"
        case .down: "swipeDown"
        case .left: "swipeLeft"
        case .right: "swipeRight"
        }
    }
}
