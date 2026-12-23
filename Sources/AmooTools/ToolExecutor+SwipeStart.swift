import AmooCore
import AmooLogging

private let swipeStartLogger = AmooLogger.forType(SwipeStart.self)

/// Where a `distance_fraction` swipe would start, checked against what is drawn over it.
///
/// The fraction is taken of the element's frame, and a scroll view's frame can run under the
/// navigation bar or tab bar. A swipe that starts on a bar moves the bar, not the content, yet
/// reports itself dispatched; refusing it says so before anything is sent.
enum SwipeStart {
    /// Bars the system draws above an app's content, whatever their place in the accessibility tree.
    /// (SwiftUI lists the navigation bar before the content it floats over, so tree order says nothing.)
    static let bars: Set<ElementType> = [.navigationBar, .tabBar]

    /// A visible bar over `point` that is not part of `target`, with the band it blocks: a bar in the
    /// window's top half reaches up to the window's edge (the status bar above it is not in the app's
    /// tree, and a swipe down from there opens Notification Center), one in the bottom half down to it.
    static func bar(
        over point: Point,
        outside target: ElementInfo,
        in root: ViewNode
    ) -> (node: ViewNode, band: Rect)? {
        func walk(_ node: ViewNode, insideTarget: Bool) -> (node: ViewNode, band: Rect)? {
            let inside = insideTarget ||
                (node.id == target.id && node.label == target.label && node.frame == target.frame)
            if !inside, node.isVisible, let type = node.type, bars.contains(type), let frame = node.frame {
                let band = band(of: frame, in: root.frame)
                if TapHittability.contains(band, point) {
                    return (node, band)
                }
            }
            for child in node.children {
                if let found = walk(child, insideTarget: inside) {
                    return found
                }
            }
            return nil
        }
        return walk(root, insideTarget: false)
    }

    private static func band(of bar: Rect, in window: Rect?) -> Rect {
        guard let window else { return bar }
        if bar.y + bar.height / 2 < window.y + window.height / 2 {
            return Rect(x: bar.x, y: window.y, width: bar.width, height: bar.y + bar.height - window.y)
        }
        return Rect(x: bar.x, y: bar.y, width: bar.width, height: window.y + window.height - bar.y)
    }

    /// The largest `distance_fraction`, in steps of 0.05, whose start stays clear of `bar`, or nil when
    /// the bar reaches past the element's middle.
    static func clearFraction(_ direction: Direction, element frame: Rect, bar: Rect) -> Double? {
        let centre = frame.centre
        let (room, size) = switch direction {
        case .down: (centre.y - (bar.y + bar.height), frame.height)
        case .up: (bar.y - centre.y, frame.height)
        case .right: (centre.x - (bar.x + bar.width), frame.width)
        case .left: (bar.x - centre.x, frame.width)
        }
        let fraction = ((2 * room / size) * 20).rounded(.down) / 20
        return fraction > 0 ? fraction : nil
    }
}

extension DriverToolExecutor {
    /// The refusal for a fraction swipe whose start lies under a bar, under another control, or off
    /// the visible screen; nil when the start is clear or the hierarchy cannot be read or checked.
    func fractionStartRefusal(
        _ direction: Direction,
        start: Point,
        element matched: ElementInfo,
        appID: String?,
        driver: any PlatformDriver
    ) async -> ToolResult? {
        guard let frame = matched.frame,
              let root = try? await driver.getViewHierarchy(appID: appID),
              TapHittability.supportsChecks(in: root)
        else { return nil }
        var fields: [String: Value] = [
            "dispatch_status": .string("not_dispatched"),
            "failure_kind": .failureKind(.startCovered),
            "start": .object(["x": .double(start.x), "y": .double(start.y)])
        ]
        let reason: String
        var advice = " Use a smaller distance_fraction, which starts nearer the element's middle."
        if let (bar, band) = SwipeStart.bar(over: start, outside: matched, in: root) {
            let place = if let barFrame = bar.frame, !TapHittability.contains(barFrame, start) {
                start.y < barFrame.y ? "above" : "below"
            } else {
                "under"
            }
            reason = "\(place) \(TapHittability.describe(bar)), which the element's frame runs beneath"
            if let clear = SwipeStart.clearFraction(direction, element: frame, bar: band) {
                fields["suggested_distance_fraction"] = .double(clear)
                advice = " A distance_fraction of \(clear) or less starts clear of it."
            }
        } else if let block = TapHittability.block(for: matched, at: start, in: root) {
            reason = switch block {
            case .offScreen: "off the visible screen"
            case let .covered(blocker): "under \(blocker)"
            case let .clipped(container): "outside \(container), which clips the element"
            }
        } else {
            return nil
        }
        swipeStartLogger.info(
            "Refused a fraction swipe whose start is covered",
            context: "element_id=\(matched.id) direction=\(direction.rawValue)"
        )
        let point = "(\(geometryNumber(start.x)), \(geometryNumber(start.y)))"
        return ToolResult(
            content: "swipe_in_direction failed: the swipe would start at \(point), \(reason), so it would"
                + " not reach [\(matched.id)]; nothing was sent." + advice,
            isError: true,
            structuredContent: .object(fields)
        )
    }
}
