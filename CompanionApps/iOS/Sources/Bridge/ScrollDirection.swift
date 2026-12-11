import CoreGraphics

enum ScrollDirection {
    case up
    case down
    case left
    case right
}

/// How far, in points, and how long a directional swipe's finger travels when the step names it.
struct SwipeTravel {
    let distance: CGFloat
    let milliseconds: Int
}
