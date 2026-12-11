import AmooCore
import AmooLogging
import Foundation

private let logger = AmooLogger.forType(PickedSwipe.self)

/// The direction, travel and duration of a swipe aimed at a picked element.
struct PickedSwipe {
    var direction: Direction
    var distance: Double
    var durationMilliseconds: Int
    /// Until when to keep looking for the element to swipe on.
    var lookUntil: ContinuousClock.Instant = .now
}

/// The travel a `swipe_in_direction` step names, each `nil` when the step leaves it out.
struct SwipeRequest {
    var distance: Double?
    var milliseconds: Int?

    init(_ arguments: [String: String]) {
        distance = arguments["distance"].flatMap(Double.init)
        milliseconds = arguments["duration_ms"].flatMap(Int.init)
    }
}

extension DriverToolExecutor {
    /// The smallest finger travel that is a swipe. Anything shorter is a press that happens to move a
    /// pixel: a `scroll distance=0.4` long-pressed the screen centre, raised a keyboard and a loupe,
    /// and wedged the companion.
    static let minimumGestureDistance = 10.0

    /// A refusal for a `scroll` / `swipe_in_direction` too short to be a swipe, or `nil` if it is fine.
    static func gestureDistanceError(tool: String, distance: Double) -> ToolResult? {
        guard distance.isFinite, distance >= minimumGestureDistance else {
            return .error(
                "\(tool) failed: distance is points of finger travel and must be at least"
                    + " \(Int(minimumGestureDistance)) (got \(distance)); a shorter gesture is a press, not a"
                    + " swipe. Omit it for the 300-point default, or use scroll_to_element to bring a row on screen."
            )
        }
        return nil
    }

    /// Scrolls until the element is on screen, reversing once if the content ends first.
    ///
    /// Without it, reaching a below-the-fold row meant guessing a `scroll` distance and re-querying
    /// by hand. A target the hierarchy already holds off screen (lists keep rows near the viewport)
    /// is scrolled to directly, by its measured offset; one the hierarchy does not hold yet is paged
    /// toward, a viewport fraction at a time. "On screen" is the companion's own visibility verdict for the element, so
    /// a row
    /// clipped by the viewport counts as not yet there. So does a row under a bottom bar or
    /// other overlay, which the companion still reports as visible but a tap would miss. If scrolling
    /// never frees it, the step fails with `target_covered`; a target never brought on screen fails
    /// with `not_reached`. A match whose frame lies wholly past the screen's edge is off screen
    /// whatever its visible flag says. An attempt that leaves the screen unchanged means the content
    /// ended in that direction.
    func executeScrollToElement(arguments: [String: String], driver: any PlatformDriver) async throws -> ToolResult {
        let request: ScrollRequest
        switch try scrollRequest(arguments) {
        case let .parsed(parsed): request = parsed
        case let .refused(refusal): return refusal
        }
        let appID = queryScopeAppID(arguments: arguments, driver: driver)
        let screen = await screenViewport(driver: driver)
        let (area, aboveKeyboard) = await scrollArea(
            driver: driver,
            appID: appID,
            targetID: request.selector.id,
            screen: screen
        )
        let miss = ScrollMiss(
            reason: "", scrolls: 0, contentMoved: 0, screen: screen, area: area, aboveKeyboard: aboveKeyboard
        )
        return try await scrolling(to: request, from: miss, appID: appID, driver: driver)
    }

    /// The scroll loop of `scroll_to_element`, from the screen and scroll area `start` holds.
    private func scrolling(
        to request: ScrollRequest,
        from start: ScrollMiss,
        appID: String?,
        driver: any PlatformDriver
    ) async throws -> ToolResult {
        let selector = request.selector
        var direction = request.direction
        var miss = start
        var reversedAfter: Int?
        var before: ScreenLayout?
        var budget = ScrollBudget(limit: request.maxAttempts)
        for attempt in 0 ... Self.maximumScrollAttempts {
            let found = try await resolveElement(
                selector: selector, driver: driver, appID: appID, pick: request.pick, missingIsNil: true
            )
            miss.lastMatch = found ?? miss.lastMatch
            miss.scrolls = attempt
            let aim: ElementInfo?
            switch await matchState(found, miss: miss, driver: driver, appID: appID) {
            case let .reached(element): return scrollToElementSuccess(element, scrolls: attempt, miss: miss)
            case let .covered(element): (miss.covered, aim) = ((element, attempt), element)
            case let .elsewhere(target): aim = target
            }
            guard budget.allows(distance: found.flatMap { Self.distanceToArea($0, miss.area) }, attempt: attempt)
            else { break }
            // One read is enough before the first scroll: a screen still moving then can only read as
            // "moved", which delays detecting an end by a scroll; it never fakes one.
            if attempt == 0 {
                before = await screenLayout(driver: driver, appID: appID)
            }
            let move = Self.nextScroll(toward: aim, paging: direction, maximum: request.distance, viewport: miss.area)
            try await scroll(
                move.direction,
                by: move.distance,
                within: miss.aboveKeyboard ? miss.area : nil,
                driver: driver
            )
            let after = await settledScreenLayout(driver: driver, appID: appID)
            miss.contentMoved += before.flatMap { earlier in after.map { $0.shift(since: earlier) } } ?? 0
            if let before, let after, !after.contentMoved(since: before) {
                // A drag over keys that rose after the area was read moves nothing: drag above them
                // before calling this an end.
                if let risen = await risenKeyboardArea(miss, driver: driver, appID: appID, targetID: selector.id) {
                    (miss.area, miss.aboveKeyboard) = (risen, true)
                    continue
                }
                guard reversedAfter == nil else {
                    miss.reason = "reached both ends without finding the element."
                    throw Self.scrollToElementFailure(miss)
                }
                reversedAfter = attempt + 1
                direction = direction.opposite
            }
            before = after
        }
        let trail = Self.scrollTrail(from: request.direction, reversedAfter: reversedAfter)
        miss.reason = "element not on screen after \(miss.scrolls) scroll(s)\(trail)."
        throw Self.scrollToElementFailure(miss)
    }

    /// The most scrolls one `scroll_to_element` makes, however steadily its target approaches.
    static let maximumScrollAttempts = 50

    /// How far `element`'s centre lies from `area`'s along the axis it is off by, or nil without both.
    static func distanceToArea(_ element: ElementInfo, _ area: Rect?) -> Double? {
        guard let frame = element.frame, let area else { return nil }
        return max(abs(frame.centre.y - area.centre.y), abs(frame.centre.x - area.centre.x))
    }

    struct ScrollRequest {
        var selector: ElementSelector
        var direction: Direction
        var pick: ElementPick?
        var maxAttempts: Int
        var distance: Double?
    }

    enum ScrollArguments {
        case parsed(ScrollRequest)
        case refused(ToolResult)
    }

    /// `scroll_to_element`'s arguments, or the result refusing them.
    private func scrollRequest(_ arguments: [String: String]) throws -> ScrollArguments {
        guard let selector = try preferredSelector(arguments: arguments) else {
            return .refused(.error("At least one of id, label, or contains_text is required"))
        }
        var direction = Direction.down
        if let raw = arguments["direction"] {
            guard let parsed = parseDirection(raw) else {
                return .refused(.error("Invalid direction: \(raw). Use up, down, left, or right."))
            }
            direction = parsed
        }
        // As for a tap, several matches are an error unless the step picks one with `first` or `index`,
        // so the generated test, which checks for one match, finds what the flow found.
        return try .parsed(ScrollRequest(
            selector: selector,
            direction: direction,
            pick: ElementPick.parse(arguments),
            maxAttempts: min(max(arguments["max_attempts"].flatMap(Int.init) ?? 8, 1), 50),
            distance: arguments["distance"].flatMap(Double.init)
        ))
    }

    /// Whether a visible match is covered: below the area above the keyboard (the keyboard is its own
    /// window, so the hierarchy check cannot see it), or under another element.
    func isCovered(
        _ element: ElementInfo,
        keyboardArea: Rect?,
        driver: any PlatformDriver,
        appID: String?
    ) async -> Bool {
        if let keyboardArea, !Self.lies(element, within: keyboardArea) {
            return true
        }
        return await isCoveredOnScreen(element, driver: driver, appID: appID)
    }

    /// Whether `element`'s tap point lies inside `area`.
    static func lies(_ element: ElementInfo, within area: Rect) -> Bool {
        guard let point = element.hitPoint ?? element.frame?.centre else { return false }
        return (area.x ... area.x + area.width).contains(point.x) && (area.y ... area.y + area.height).contains(point.y)
    }

    /// Share of the viewport one paging scroll travels: most of a screen, with enough overlap that a
    /// row clipped at one edge is whole after the scroll.
    static let pageFraction = 0.6

    /// Paging distance when the viewport is unknown.
    static let fallbackScrollDistance = 300.0

    /// The next scroll: straight at a `target` the hierarchy places off screen, by the distance
    /// between its centre and the viewport's, or a page in `direction` when there is no target.
    /// Either is capped at one page and at `maximum`, the caller's `distance`.
    static func nextScroll(
        toward target: ElementInfo?,
        paging direction: Direction,
        maximum: Double?,
        viewport: Rect?
    ) -> (direction: Direction, distance: Double) {
        let vertical = direction == .up || direction == .down
        var page = viewport.map { (vertical ? $0.height : $0.width) * pageFraction } ?? fallbackScrollDistance
        if let maximum {
            page = min(page, maximum)
        }
        guard let frame = target?.frame, let viewport else { return (direction, page) }
        let offset = vertical ? frame.centre.y - viewport.centre.y : frame.centre.x - viewport.centre.x
        let travel = min(abs(offset), page)
        guard travel >= minimumGestureDistance else { return (direction, page) }
        let toward: Direction = vertical ? (offset > 0 ? .down : .up) : (offset > 0 ? .right : .left)
        return (toward, travel)
    }

    /// The screen in the units element frames and scroll distances share: points on iOS, pixels on
    /// Android (its frames and swipes are both in pixels, so dp are scaled back up). Best effort: an
    /// unknown screen pages a fixed distance and never jumps.
    func screenViewport(driver: any PlatformDriver) async -> Rect? {
        await Self.withinBudget(milliseconds: 2000) {
            guard let screen = try? await driver.screenGeometry(),
                  screen.widthPoints > 0, screen.heightPoints > 0 else { return nil }
            let framesPerUnit = await (try? driver.elementGeometry())?.framesPerUnit ?? 1
            return Rect(
                x: 0,
                y: 0,
                width: screen.widthPoints * framesPerUnit,
                height: screen.heightPoints * framesPerUnit
            )
        }
    }

    /// Where the scrolling went, so a miss says whether either end of the content was ever reached.
    static func scrollTrail(from direction: Direction, reversedAfter: Int?) -> String {
        guard let reversedAfter else {
            return " (all \(direction.rawValue); the content never stopped moving, so no end was detected)"
        }
        return " (\(direction.rawValue) reached its end after \(reversedAfter), then \(direction.opposite.rawValue))"
    }

    /// How long a scroll may keep the screen moving before its fingerprint is taken as it stands.
    static let scrollSettleBudgetMilliseconds = 1200

    /// The pause between two fingerprint reads while waiting for a scroll to settle.
    static let scrollSettlePollMilliseconds = 120

    /// The screen layout once two consecutive reads show no movement, or the last read when the
    /// budget runs out.
    ///
    /// A read taken right after the finger lifts catches the list mid-flight: at either end, iOS
    /// rubber-bands the content past the edge and animates it back, and Android stretches and
    /// relaxes it. Compared unsettled, a scroll that hit the end never looked like "nothing moved",
    /// so `scroll_to_element` never reversed and spent every attempt pushing against the end of
    /// a SwiftUI List whose target sat the other way.
    func settledScreenLayout(driver: any PlatformDriver, appID: String?) async -> ScreenLayout? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(Self.scrollSettleBudgetMilliseconds))
        var readStarted = clock.now
        var previous = await screenLayout(driver: driver, appID: appID)
        while clock.now < deadline {
            // Reads are the spacing: on a device one takes about a quarter of a second, which is
            // already longer than the poll interval, so only a faster read waits out the rest.
            try? await Task.sleep(until: readStarted.advanced(by: .milliseconds(Self.scrollSettlePollMilliseconds)))
            readStarted = clock.now
            let current = await screenLayout(driver: driver, appID: appID)
            if let previous, let current, !current.contentMoved(since: previous) {
                return current
            }
            previous = current
        }
        return previous
    }

    private func scrollToElementSuccess(_ element: ElementInfo, scrolls: Int, miss: ScrollMiss) -> ToolResult {
        var fields: [String: Value] = [
            "scrolls": .int(scrolls),
            "element_id": .string(element.id),
            "content_moved": .double(miss.contentMoved.rounded()),
            "above_keyboard": .bool(miss.aboveKeyboard)
        ]
        fields["scroll_area"] = miss.area.map(Self.rectValue)
        return .success(
            "Element [\(element.id)] \(element.label) is on screen after \(scrolls) scroll(s)",
            structuredContent: .object(fields)
        )
    }

    /// Whether the hierarchy shows another control painted over the element's tap point or a
    /// container clipping it. Best effort: a platform without hierarchy checks, or a read that does not
    /// finish in time, reports it uncovered.
    private func isCoveredOnScreen(_ element: ElementInfo, driver: any PlatformDriver, appID: String?) async -> Bool {
        guard let point = element.hitPoint ?? element.frame?.centre,
              let hierarchy = await Self.withinBudget(milliseconds: 1500, {
                  try? await driver.getViewHierarchy(appID: appID)
              })
        else { return false }
        return TapHittability.block(for: element, at: point, in: hierarchy) != nil
    }

    /// Swipes from the centre of the match `pick` names, for elements the device cannot tell apart by
    /// selector alone (the companion refuses an ambiguous `element_id`). The step is recorded with its
    /// `element_id` and pick, so generated code scopes the gesture to the same match.
    /// `swipe_in_direction`'s element matched nothing, so nothing was swiped.
    static let swipeSelectorMiss = ToolExecutionError(
        code: "element_not_found",
        message: "swipe_in_direction failed: no element matched the selector",
        extra: ["dispatch_status": .string("not_dispatched"), "failure_kind": .string("selector_miss")]
    )

    /// A companion's answer to a swipe whose element it could not find; it sends nothing then. An
    /// Android companion built before this answer swiped the screen's centre instead.
    static func isSwipeSelectorMiss(_ error: AmooError) -> Bool {
        guard case let .commandFailed(command, output) = error else { return false }
        return command == "swipeInDirection" && output == "Element not found for swipe"
    }

    /// How long `swipe_in_direction` keeps looking for its element when the call sets no `timeout_ms`.
    static let swipeAppearanceGraceMilliseconds = 2000

    /// When `swipe_in_direction` stops looking for an element that is not there yet: `timeout_ms`, else
    /// a two-second grace. A miss sends nothing, so looking again is safe; a tree still recovering
    /// after a system sheet closes shows only the application element for a moment.
    static func swipeLookDeadline(arguments: [String: String]) -> ContinuousClock.Instant {
        let timeout = arguments["timeout_ms"].flatMap(Int.init) ?? swipeAppearanceGraceMilliseconds
        return .now + .milliseconds(max(0, timeout))
    }

    /// Swipes on `element` (or the screen when nil), looking for it again until `gesture.lookUntil` while the
    /// companion reports it missing.
    func swipeWaitingForElement(
        _ element: ElementSelector?,
        gesture: PickedSwipe,
        requested: SwipeRequest,
        driver: any PlatformDriver
    ) async throws {
        // A step's own travel reaches the companion, a distance in the device's frame units (pixels
        // on Android, dp × density, as the generated test swipes); what it leaves out goes as 0, so
        // the companion keeps the toolkit's own swipe there, as the generated test does.
        let framesPerUnit = requested.distance == nil ? 1 : await (try? driver.elementGeometry())?.framesPerUnit ?? 1
        let distance = requested.distance.map { $0 * framesPerUnit } ?? 0
        let duration = Duration(milliseconds: requested.milliseconds ?? 0)
        var attempts = 0
        while true {
            attempts += 1
            do {
                try await driver.swipe(
                    direction: gesture.direction,
                    distance: distance,
                    duration: duration,
                    element: element
                )
                return
            } catch let error as AmooError where element != nil && Self.isSwipeSelectorMiss(error) {
                guard ContinuousClock.now + .milliseconds(200) < gesture.lookUntil else {
                    logger.info("Swipe element never appeared", context: "attempts=\(attempts)")
                    throw Self.swipeSelectorMiss
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func swipePickedElement(
        _ selector: ElementSelector,
        pick: ElementPick,
        gesture: PickedSwipe,
        driver: any PlatformDriver,
        appID: String?
    ) async throws -> ToolResult {
        let (direction, distance, duration) = (gesture.direction, gesture.distance, gesture.durationMilliseconds)
        var found = try await resolveElement(selector: selector, driver: driver, appID: appID, pick: pick)
        while found == nil, ContinuousClock.now + .milliseconds(200) < gesture.lookUntil {
            try await Task.sleep(for: .milliseconds(200))
            found = try await resolveElement(selector: selector, driver: driver, appID: appID, pick: pick)
        }
        guard let matched = found else { throw Self.swipeSelectorMiss }
        guard let start = matched.hitPoint ?? matched.frame?.centre else {
            return ToolResult(
                content: "swipe_in_direction failed: the matched element reports no position to swipe from",
                isError: true,
                structuredContent: .object(["dispatch_status": .string("not_dispatched")])
            )
        }
        let (dx, dy): (Double, Double) = switch direction {
        case .up: (0, -distance)
        case .down: (0, distance)
        case .left: (-distance, 0)
        case .right: (distance, 0)
        }
        try await driver.swipe(
            from: start,
            to: Point(x: start.x + dx, y: start.y + dy),
            duration: Duration(milliseconds: duration)
        )
        return .success("Swiped \(direction.rawValue) by \(distance) pts from [\(matched.id)] \(matched.label)")
    }

    /// What is on screen, as ids, labels and positions, for telling whether a scroll moved anything.
    /// The screen *summary* cannot stand in: on Android it holds only status-bar text, which never
    /// changes while a list scrolls.
    func screenLayout(driver: any PlatformDriver, appID: String?) async -> ScreenLayout? {
        guard let elements = try? await driver.findElements(ElementSelector(), appID: appID) else { return nil }
        return ScreenLayout(elements.prefix(300))
    }
}

extension Direction {
    var opposite: Self {
        switch self {
        case .up: .down
        case .down: .up
        case .left: .right
        case .right: .left
        }
    }
}

/// Where each element sat on one read of the screen, keyed by id, label and occurrence.
struct ScreenLayout: Equatable {
    /// Points an element may shift without counting as moved: layout rounding, not scrolling.
    static let tolerance = 2.0

    /// Elements that must move, or appear or vanish, before the content counts as moved. A scroll
    /// shifts every row it carries; a control animating its own press or selection state shifts
    /// only itself and its label, and must not read as an endless scroll.
    static let movedElementThreshold = 3

    let positions: [String: Point]

    init(_ elements: some Sequence<ElementInfo>) {
        var positions: [String: Point] = [:]
        var occurrences: [String: Int] = [:]
        for element in elements {
            let base = "\(element.id)|\(element.label)"
            let occurrence = occurrences[base, default: 0]
            occurrences[base] = occurrence + 1
            positions["\(base)|\(occurrence)"] = Point(x: element.frame?.x ?? -1, y: element.frame?.y ?? -1)
        }
        self.positions = positions
    }

    /// Whether enough of the screen changed between `earlier` and this read to call it a scroll.
    /// The threshold drops to the element count on a screen with fewer elements than it.
    func contentMoved(since earlier: Self) -> Bool {
        var changed = 0
        for (key, point) in positions {
            guard let previous = earlier.positions[key] else {
                changed += 1
                continue
            }
            if abs(point.x - previous.x) > Self.tolerance || abs(point.y - previous.y) > Self.tolerance {
                changed += 1
            }
        }
        changed += earlier.positions.keys.count(where: { positions[$0] == nil })
        let needed = min(Self.movedElementThreshold, max(1, max(positions.count, earlier.positions.count)))
        return changed >= needed
    }
}
