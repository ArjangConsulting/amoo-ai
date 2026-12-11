import AmooCore
import Foundation

/// How `scroll_to_element` ends when it cannot bring its target into reach, and how it tells a match
/// that is on screen from one the platform calls visible while its frame lies past the screen's edge.
extension DriverToolExecutor {
    /// Whether any of `element`'s frame lies on `screen`. A match wholly past an edge is off screen,
    /// whatever the platform's visible flag says. Without a frame or a screen, the flag stands.
    static func isOnScreen(_ element: ElementInfo, screen: Rect?) -> Bool {
        guard let screen, let frame = element.frame else { return true }
        let overlap = intersection(frame, screen)
        return overlap.width >= 1 && overlap.height >= 1
    }

    /// What `scroll_to_element` saw when it gave up, for a failure that says where things were.
    struct ScrollMiss {
        var reason: String
        var scrolls: Int
        var contentMoved: Double
        var screen: Rect?
        var area: Rect?
        var aboveKeyboard: Bool
        /// The target as last matched, on screen or not.
        var lastMatch: ElementInfo?
        /// The last match that was on screen but covered, with the scroll it was seen after.
        var covered: (element: ElementInfo, scrolls: Int)?
    }

    /// The failure for a target still covered (`target_covered`) or never brought on screen
    /// (`not_reached`), with the frames that show why.
    static func scrollToElementFailure(_ miss: ScrollMiss) -> ToolExecutionError {
        var extra: [String: Value] = [
            "scrolls": .int(miss.scrolls),
            "content_moved": .double(miss.contentMoved.rounded()),
            "above_keyboard": .bool(miss.aboveKeyboard)
        ]
        extra["screen"] = miss.screen.map(rectValue)
        extra["scroll_area"] = miss.area.map(rectValue)
        if let covered = miss.covered {
            extra["element_id"] = .string(covered.element.id)
            extra["frame"] = covered.element.frame.map(rectValue)
            extra["hit_point"] = (covered.element.hitPoint ?? covered.element.frame?.centre).map { pointValue($0) }
            return ToolExecutionError(
                code: "target_covered",
                message: "scroll_to_element failed: [\(covered.element.id)] \(covered.element.label) is on screen"
                    + " after \(covered.scrolls) scroll(s) but covered at its tap point by another element or"
                    + " the keyboard, so a tap would not reach it; \(miss.reason)",
                extra: extra
            )
        }
        if let match = miss.lastMatch {
            extra["element_id"] = .string(match.id)
            extra["frame"] = match.frame.map(rectValue)
        }
        return ToolExecutionError(
            code: "not_reached",
            message: "scroll_to_element failed: \(miss.reason)"
                + (miss.lastMatch == nil ? "" : " The element exists but its frame stayed off screen."),
            extra: extra
        )
    }

    /// Where a scroll stands with its target: reached, on screen but covered, or not yet on screen,
    /// with what to aim the next scroll at (nothing to page).
    enum MatchState {
        case reached(ElementInfo)
        case covered(ElementInfo)
        case elsewhere(aim: ElementInfo?)
    }

    /// `found`'s state against the screen and, with the keyboard up, the area above it.
    func matchState(_ found: ElementInfo?, miss: ScrollMiss, driver: any PlatformDriver, appID: String?) async
        -> MatchState {
        guard let found else { return .elsewhere(aim: nil) }
        // A frame wholly past the screen's edge is off screen, whatever the visible flag says.
        guard found.isVisible, Self.isOnScreen(found, screen: miss.screen) else { return .elsewhere(aim: found) }
        guard found.isEnabled else { return .elsewhere(aim: nil) }
        let keyboardArea = miss.aboveKeyboard ? miss.area : nil
        return await isCovered(found, keyboardArea: keyboardArea, driver: driver, appID: appID)
            ? .covered(found) : .reached(found)
    }

    /// The area above a keyboard that has come up since `miss`'s scroll area was read, or nil.
    func risenKeyboardArea(_ miss: ScrollMiss, driver: any PlatformDriver, appID: String?, targetID: String?) async
        -> Rect? {
        guard !miss.aboveKeyboard else { return nil }
        let (area, aboveKeyboard) = await scrollArea(
            driver: driver,
            appID: appID,
            targetID: targetID,
            screen: miss.screen
        )
        return aboveKeyboard ? area : nil
    }

    static func rectValue(_ rect: Rect) -> Value {
        .object([
            "x": .double(rect.x),
            "y": .double(rect.y),
            "width": .double(rect.width),
            "height": .double(rect.height)
        ])
    }
}

/// How many scrolls `scroll_to_element` may still make. A scroll that brings a target the hierarchy
/// holds closer costs nothing, up to `maximumScrollAttempts` in all; `max_attempts` bounds the rest,
/// so a smaller area above the keyboard, which moves less per drag, still reaches a far target.
struct ScrollBudget {
    let limit: Int
    private var used = 0
    private var lastDistance: Double?

    init(limit: Int) {
        self.limit = limit
    }

    /// Spends one scroll unless the target came closer since the last, and says whether it is allowed.
    mutating func allows(distance: Double?, attempt: Int) -> Bool {
        if let distance, let lastDistance, distance < lastDistance - DriverToolExecutor.minimumGestureDistance {
            used -= 1
        }
        lastDistance = distance
        used += 1
        return used <= limit && attempt < DriverToolExecutor.maximumScrollAttempts
    }
}

extension ScreenLayout {
    /// How far the content travelled since `earlier`: the median shift of the elements that moved
    /// in both reads, in frame units, or 0 when none did. Bars and keys that stay put are left out.
    func shift(since earlier: Self) -> Double {
        let shifts = positions.compactMap { key, point -> Double? in
            guard let previous = earlier.positions[key], point.x >= 0, previous.x >= 0 else { return nil }
            let shift = max(abs(point.x - previous.x), abs(point.y - previous.y))
            return shift > Self.tolerance ? shift : nil
        }.sorted()
        guard !shifts.isEmpty else { return 0 }
        return shifts[shifts.count / 2]
    }
}
