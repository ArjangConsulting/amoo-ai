import AmooCore

/// Where in its target a tap lands, as fractions of the element's frame: `position_x` and `position_y`.
struct TapPosition: Equatable {
    var x: Double
    var y: Double

    /// The position the arguments ask for, or nil when they ask for none.
    static func parse(_ arguments: [String: String]) throws -> Self? {
        let (rawX, rawY) = (arguments["position_x"], arguments["position_y"])
        guard rawX != nil || rawY != nil else { return nil }
        guard let x = rawX.flatMap(Double.init), let y = rawY.flatMap(Double.init),
              (0 ... 1).contains(x), (0 ... 1).contains(y) else {
            throw ToolExecutionError(
                code: "invalid_argument",
                message: "position_x and position_y go together, each from 0 to 1 across the element's frame.",
                extra: ["dispatch_status": .string("not_dispatched")]
            )
        }
        return Self(x: x, y: y)
    }

    /// `element` with its hit point moved to this position.
    func applied(to element: ElementInfo) throws -> ElementInfo {
        guard let frame = element.frame else {
            throw ToolExecutionError(
                code: "invalid_argument",
                message: "tap_element failed: the element reports no frame to take a position in.",
                extra: ["dispatch_status": .string("not_dispatched")]
            )
        }
        var positioned = element
        positioned.hitPoint = Point(x: frame.x + frame.width * x, y: frame.y + frame.height * y)
        return positioned
    }
}

extension TapHittability {
    private static let controls: Set<ElementType> = [.button, .textField, .switchControl, .slider, .picker]

    /// The innermost control inside `target` that `point` is on, which takes the tap instead of it. A
    /// child that covers the whole element, or repeats its id or label, is the element's own wrapper.
    static func nestedControl(of target: ElementInfo, at point: Point, in root: ViewNode) -> ViewNode? {
        func find(_ node: ViewNode) -> ViewNode? {
            if node.id == target.id, node.label == target.label, node.frame == target.frame {
                return node
            }
            return node.children.lazy.compactMap(find).first
        }
        var found: ViewNode?
        func walk(_ node: ViewNode) {
            for child in node.children {
                if let type = child.type, controls.contains(type), child.isVisible,
                   let frame = child.frame, frame != target.frame, contains(frame, point),
                   target.id.isEmpty || child.id != target.id,
                   target.label.isEmpty || child.label != target.label {
                    found = child
                }
                walk(child)
            }
        }
        find(root).map(walk)
        return found
    }
}

extension DriverToolExecutor {
    /// The control inside the target that the tap point is on, and what to say about it.
    func nestedControlWarning(_ context: TapOutcomeContext, name: String) -> (control: String, note: String)? {
        let matched = context.matched
        guard let point = matched.hitPoint ?? matched.frame?.centre, let hierarchy = context.hierarchyBefore,
              let nested = TapHittability.nestedControl(of: matched, at: point, in: hierarchy) else { return nil }
        let control = TapHittability.describe(nested)
        let note = "Warning: the tap point is on \(control) inside \(name), which takes the tap. To tap the"
            + " element itself, give position_x and position_y away from that control."
        return (control, note)
    }
}
