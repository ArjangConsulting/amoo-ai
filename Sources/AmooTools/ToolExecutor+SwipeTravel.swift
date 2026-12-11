import AmooCore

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
