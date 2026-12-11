import StudioProtocol

/// What a `swipe_in_direction` step records beyond its direction, which the toolkits' own swipes
/// (`swipeUp()` and the like) cannot honour: how far the finger travels (`distance`, in points, dp
/// on Android), over how long (`duration_ms`), and where it starts (`from_x`/`from_y`, screen
/// points). A step that records none of them keeps the toolkit's swipe. One that does replays them
/// from the element's centre, else the screen's, or is refused, naming the argument, where a
/// toolkit cannot; it is never replayed as a plain swipe. A `distance_fraction` instead travels that
/// share of the element's height (up, down) or width (left, right), centred on the element.
struct SwipeGeometry {
    /// The live tool's defaults, for the one of `distance` and `duration_ms` a step leaves out.
    static let defaultDistance = 300.0
    static let defaultDurationMilliseconds = 400

    let direction: GestureDirection
    let distance: Double
    let durationMilliseconds: Int
    /// The screen point the swipe starts at, when the step names one.
    let start: (x: Double, y: Double)?
    /// The share of the element's extent the swipe travels, when the step names one.
    let fraction: Double?

    /// The step's geometry, or nil when it records none.
    init?(_ operation: StudioToolOperation) throws {
        let keys = ["distance", "distance_fraction", "duration_ms", "from_x", "from_y"]
        guard operation.tool == StudioTool.swipeInDirection.rawValue,
              keys.contains(where: { operation.arguments[$0] != nil }) else { return nil }
        guard let rawDirection = operation.arguments["direction"] else {
            throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "direction")
        }
        direction = try GestureDirection.gestureDirection(for: operation.tool, rawDirection: rawDirection)
        distance = try Self.number(operation, "distance", positive: true) ?? Self.defaultDistance
        let duration = try Self.number(operation, "duration_ms", positive: true)
        if let duration, duration.rounded() != duration {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool, argument: "duration_ms", value: operation.arguments["duration_ms"] ?? ""
            )
        }
        durationMilliseconds = duration.map { Int($0) } ?? Self.defaultDurationMilliseconds
        let fromX = try Self.number(operation, "from_x", positive: false)
        let fromY = try Self.number(operation, "from_y", positive: false)
        switch (fromX, fromY) {
        case let (x?, y?): start = (x, y)
        case (nil, nil): start = nil
        case (nil, _): throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "from_x")
        case (_, nil): throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "from_y")
        }
        fraction = try Self.fraction(operation)
    }

    /// The step's `distance_fraction`, which needs an element and leaves no room for a `distance`
    /// or a start point.
    private static func fraction(_ operation: StudioToolOperation) throws -> Double? {
        guard let raw = operation.arguments["distance_fraction"] else { return nil }
        guard let value = Double(raw), value > 0, value <= 1 else {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool,
                argument: "distance_fraction",
                value: raw
            )
        }
        for key in ["distance", "from_x", "from_y"] where operation.arguments[key] != nil {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool, argument: key, value: "\(operation.arguments[key] ?? "") beside distance_fraction"
            )
        }
        guard operation.arguments["element_id"] != nil || operation.arguments["element_label"] != nil else {
            throw TestCodeGeneratorError.missingArgument(tool: operation.tool, argument: "element_id")
        }
        return value
    }

    /// Where a fraction swipe starts and ends, as shares of the element's width and height.
    var fractionEnds: (from: (x: Double, y: Double), to: (x: Double, y: Double))? {
        guard let fraction else { return nil }
        let near = Self.share((1 - fraction) / 2)
        let far = Self.share((1 + fraction) / 2)
        return switch direction {
        case .down: ((0.5, near), (0.5, far))
        case .up: ((0.5, far), (0.5, near))
        case .right: ((near, 0.5), (far, 0.5))
        case .left: ((far, 0.5), (near, 0.5))
        }
    }

    /// `value` rounded to four places, so `(1 - 0.7) / 2` prints as 0.15.
    private static func share(_ value: Double) -> Double {
        (value * 10000).rounded() / 10000
    }

    /// The finger's travel as (dx, dy) in points: up is toward the top of the screen.
    var offset: (dx: Double, dy: Double) {
        switch direction {
        case .up: (0, -distance)
        case .down: (0, distance)
        case .left: (-distance, 0)
        case .right: (distance, 0)
        }
    }

    /// `value` as Swift or Kotlin source: whole numbers without a fraction.
    static func literal(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }

    private static func number(_ operation: StudioToolOperation, _ key: String, positive: Bool) throws -> Double? {
        guard let raw = operation.arguments[key] else { return nil }
        guard let value = Double(raw), value.isFinite, positive ? value > 0 : value >= 0 else {
            throw TestCodeGeneratorError.invalidArgument(tool: operation.tool, argument: key, value: raw)
        }
        return value
    }

    /// The step's geometry for an Android `target`, which has no stable screen point: density and
    /// window insets move it. A step that names one is refused rather than swiped from elsewhere.
    static func onAndroid(_ operation: StudioToolOperation, target: String) throws -> Self? {
        let geometry = try Self(operation)
        guard geometry?.start != nil else { return geometry }
        throw TestCodeGeneratorError.unsupportedOnTarget(
            tool: operation.tool,
            target: target,
            reason: "from_x/from_y name a screen point, which density and window insets move on Android;"
                + " record the swipe on an element (element_id or element_label) instead"
        )
    }
}

// MARK: - XCUITest

extension SwipeGeometry {
    /// The call swiping from `element`'s centre (nil: the screen's, or the step's screen point).
    func xcuiTestCall(on element: String?) -> String {
        if let element, let fraction, let ends = fractionEnds {
            let vertical = direction == .up || direction == .down
            let sign = direction == .up || direction == .left ? "-" : ""
            let extent = "\(sign)\(element).frame.\(vertical ? "height" : "width") * \(Self.literal(fraction))"
            let travel = vertical ? "dx: 0, dy: \(extent)" : "dx: \(extent), dy: 0"
            return "swipe(from: \(element).coordinate(withNormalizedOffset: CGVector(dx: \(Self.literal(ends.from.x)),"
                + " dy: \(Self.literal(ends.from.y)))), by: CGVector(\(travel)), milliseconds: \(durationMilliseconds))"
        }
        let origin = if let element {
            "\(element).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))"
        } else if let start {
            "app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))"
                + ".withOffset(CGVector(dx: \(Self.literal(start.x)), dy: \(Self.literal(start.y))))"
        } else {
            "app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))"
        }
        return "swipe(from: \(origin), by: CGVector(dx: \(Self.literal(offset.dx)), dy: \(Self.literal(offset.dy))),"
            + " milliseconds: \(durationMilliseconds))"
    }

    static let xcuiTestHelper = """
        /// Swipes from `start` by `offset` points over `milliseconds`, as the flow's swipe did.
        private func swipe(from start: XCUICoordinate, by offset: CGVector, milliseconds: Int) {
            let seconds: CGFloat = CGFloat(milliseconds) / 1000
            let speed: CGFloat = (offset.dx * offset.dx + offset.dy * offset.dy).squareRoot() / seconds
            start.press(
                forDuration: 0.05,
                thenDragTo: start.withOffset(offset),
                withVelocity: XCUIGestureVelocity(speed),
                thenHoldForDuration: 0
            )
        }

    """
}

// MARK: - Espresso and Compose

extension SwipeGeometry {
    /// The Espresso action swiping from the matched view's centre by `distance` dp.
    var espressoAction: String {
        if let ends = fractionEnds {
            let points = [ends.from.x, ends.from.y, ends.to.x, ends.to.y].map { "\(Self.literal($0))f" }
            return "swipeAcross(\(points.joined(separator: ", ")), \(durationMilliseconds)L)"
        }
        return "swipeBy(\(Self.literal(offset.dx))f, \(Self.literal(offset.dy))f, \(durationMilliseconds)L)"
    }

    /// The Compose touch input swiping from the node's centre by `distance` dp.
    var composeTouchInput: String {
        if let ends = fractionEnds {
            return "swipe(start = percentOffset(\(Self.literal(ends.from.x))f, \(Self.literal(ends.from.y))f),"
                + " end = percentOffset(\(Self.literal(ends.to.x))f, \(Self.literal(ends.to.y))f),"
                + " durationMillis = \(durationMilliseconds)L)"
        }
        return "swipe(start = center, end = center + Offset(\(Self.literal(offset.dx)).dp.toPx(),"
            + " \(Self.literal(offset.dy)).dp.toPx()), durationMillis = \(durationMilliseconds)L)"
    }

    /// The imports `body`'s touch-input swipes need: a fraction swipe's `percentOffset` is a member
    /// of the touch scope, so it needs neither `Offset` nor `dp`.
    static func composeImports(body: String) -> [String] {
        guard body.contains("swipe(start = ") else { return [] }
        return (body.contains("+ Offset(") ? ["import androidx.compose.ui.geometry.Offset"] : [])
            + ["import androidx.compose.ui.test.swipe"]
            + (body.contains(".dp.toPx()") ? ["import androidx.compose.ui.unit.dp"] : [])
    }
}
