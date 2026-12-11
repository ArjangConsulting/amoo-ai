import AmooCore
import AmooLogging

private let fractionLogger = AmooLogger.forType(SwipeRequest.self)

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
    /// What a `swipe_in_direction` ran: the step's travel, with the companion's 300 or 400 for the
    /// one it left out, or with neither given the platform's own swipe, which is XCUITest's
    /// directional swipe on iOS and 300 px over 400 ms on Android.
    func swipeOutcome(
        _ direction: String,
        requested: SwipeRequest,
        driver: any PlatformDriver,
        arguments: [String: String]
    ) async -> ToolResult {
        guard requested.distance != nil || requested.milliseconds != nil else {
            let platform = await knownPlatform(driver: driver, arguments: arguments)
            let ran = switch platform {
            case .android: "the companion's default swipe (300 px over 400 ms)"
            case .ios: "XCUITest's own swipe"
            default: "the platform's default swipe"
            }
            return .success("Swiped \(direction) with \(ran); pass distance or duration_ms to set the travel.")
        }
        let distance = requested.distance ?? 300
        let milliseconds = requested.milliseconds ?? 400
        return .success(
            "Swiped \(direction) by \(distance) pts over \(milliseconds) ms",
            structuredContent: .object(["distance": .double(distance), "duration_ms": .int(milliseconds)])
        )
    }
}

extension DriverToolExecutor {
    /// A `swipe_in_direction` whose travel is `distance_fraction` of the element's height (up, down)
    /// or width (left, right), centred on the element so both ends stay inside it: 0.7 down runs from
    /// 15% to 85% of its height. The same step travels the same share of the element on any screen,
    /// where a `distance` in points or dp overshoots on a small one and falls short on a large one.
    func swipeElementByFraction(
        _ direction: Direction,
        arguments: [String: String],
        driver: any PlatformDriver
    ) async throws -> ToolResult {
        guard let raw = arguments["distance_fraction"], let fraction = Double(raw), fraction > 0, fraction <= 1 else {
            return .error("swipe_in_direction failed: distance_fraction must be more than 0 and at most 1.")
        }
        let selector: ElementSelector
        switch Self.fractionSelector(arguments) {
        case let .success(found): selector = found
        case let .failure(refusal): return refusal.result
        }
        let pick = try ElementPick.parse(arguments)
        let appID = queryScopeAppID(arguments: arguments, driver: driver)
        let lookUntil = Self.swipeLookDeadline(arguments: arguments)
        var found = try await resolveElement(selector: selector, driver: driver, appID: appID, pick: pick)
        while found == nil, ContinuousClock.now + .milliseconds(200) < lookUntil {
            try await Task.sleep(for: .milliseconds(200))
            found = try await resolveElement(selector: selector, driver: driver, appID: appID, pick: pick)
        }
        guard let matched = found else { throw Self.swipeSelectorMiss }
        guard let frame = matched.frame, frame.width > 0, frame.height > 0 else {
            return ToolResult(
                content: "swipe_in_direction failed: the matched element reports no size to take a fraction of",
                isError: true,
                structuredContent: .object(["dispatch_status": .string("not_dispatched")])
            )
        }
        let vertical = direction == .up || direction == .down
        // Frames are in the device's frame units (pixels on Android); the travel is reported, and held
        // to the minimum, in the unit `distance` takes: points on iOS, dp on Android.
        let geometry = try? await driver.elementGeometry()
        let travel = fraction * (vertical ? frame.height : frame.width)
        let unitTravel = ((travel / (geometry?.framesPerUnit ?? 1)) * 10).rounded() / 10
        let unit = geometry?.unit == "dp" ? "dp" : "pts"
        guard unitTravel >= Self.minimumGestureDistance else {
            return .error(
                "swipe_in_direction failed: distance_fraction \(raw) of the element's"
                    + " \(vertical ? "height" : "width") is \(unitTravel) \(unit), under the"
                    + " \(Int(Self.minimumGestureDistance))-\(unit == "dp" ? "dp" : "point") minimum for a swipe."
            )
        }
        let (from, to) = Self.fractionEnds(direction, centre: frame.centre, travel: travel)
        if let refusal = await fractionStartRefusal(
            direction, start: from, element: matched, appID: appID, driver: driver
        ) {
            return refusal
        }
        let milliseconds = SwipeRequest(arguments).milliseconds ?? 400
        fractionLogger.info(
            "Swiping by element fraction",
            context: "direction=\(direction.rawValue) fraction=\(fraction) travel=\(travel) ms=\(milliseconds)"
        )
        try await driver.swipe(from: from, to: to, duration: Duration(milliseconds: milliseconds))
        fractionLogger.info("Swiped by element fraction", context: "direction=\(direction.rawValue)")
        return .success(
            "Swiped \(direction.rawValue) across \(raw) of [\(matched.id)]'s \(vertical ? "height" : "width")"
                + " (\(unitTravel) \(unit)) over \(milliseconds) ms",
            structuredContent: Self.fractionSwipeFields(
                fraction: fraction, travel: (unitTravel, unit), milliseconds: milliseconds, ends: (from, to)
            )
        )
    }

    private static func fractionSwipeFields(
        fraction: Double,
        travel: (distance: Double, unit: String),
        milliseconds: Int,
        ends: (from: Point, to: Point)
    ) -> Value {
        .object([
            "distance_fraction": .double(fraction),
            "distance": .double(travel.distance),
            "unit": .string(travel.unit == "dp" ? "dp" : "points"),
            "duration_ms": .int(milliseconds),
            "from": .object(["x": .double(ends.from.x), "y": .double(ends.from.y)]),
            "to": .object(["x": .double(ends.to.x), "y": .double(ends.to.y)])
        ])
    }

    /// Where a swipe of `travel` points in `direction`, centred on `centre`, starts and ends.
    static func fractionEnds(_ direction: Direction, centre: Point, travel: Double) -> (from: Point, to: Point) {
        let half = travel / 2
        return switch direction {
        case .down: (Point(x: centre.x, y: centre.y - half), Point(x: centre.x, y: centre.y + half))
        case .up: (Point(x: centre.x, y: centre.y + half), Point(x: centre.x, y: centre.y - half))
        case .right: (Point(x: centre.x - half, y: centre.y), Point(x: centre.x + half, y: centre.y))
        case .left: (Point(x: centre.x + half, y: centre.y), Point(x: centre.x - half, y: centre.y))
        }
    }

    /// The element a fraction swipe is a share of, or why the step cannot have one.
    static func fractionSelector(_ arguments: [String: String]) -> Result<ElementSelector, FractionRefusal> {
        guard arguments["distance"] == nil, arguments["from_x"] == nil, arguments["from_y"] == nil else {
            return .failure(FractionRefusal(
                "distance_fraction sets the travel from the element's size, so it takes neither distance nor"
                    + " from_x/from_y."
            ))
        }
        let elementID = arguments["element_id"].flatMap { $0.isEmpty ? nil : $0 }
        let elementLabel = arguments["element_label"].flatMap { $0.isEmpty ? nil : $0 }
        guard elementID != nil || elementLabel != nil else {
            return .failure(FractionRefusal(
                "distance_fraction is a share of an element's size; pass element_id (preferred) or element_label."
            ))
        }
        return .success(ElementSelector(id: elementID, label: elementLabel))
    }
}

/// Why a `distance_fraction` swipe was refused before anything was sent.
struct FractionRefusal: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var result: ToolResult {
        .error("swipe_in_direction failed: \(message)")
    }
}
