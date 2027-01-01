import QuartzCore

/// The turn from one story to the next: two sides of a cube that hinge on a shared edge. The edge slides across
/// the screen and stays on its surface, so it is always full height.
enum Turn {
    static let seconds: TimeInterval = 0.35
    /// A plain fade instead, when the phone asks for no motion.
    static let fadeSeconds: TimeInterval = 0.15
    /// The eye is this many screen widths away.
    private static let distance: CGFloat = 2.5

    /// The curve of the turn: cubic-bezier(0.42, 0, 0.58, 1).
    static func curve(_ time: Double) -> Double {
        if time <= 0 { return 0 }
        if time >= 1 { return 1 }
        func at(_ u: Double, _ a: Double, _ b: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * u * a + 3 * v * u * u * b + u * u * u
        }
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if at(middle, 0.42, 0.58) < time { low = middle } else { high = middle }
        }
        return at((low + high) / 2, 0, 1)
    }

    struct Side {
        /// Around the middle of the screen.
        var transform: CATransform3D
        /// How much black lies over it.
        var shade: CGFloat
        /// Near the start or the end a side is still behind the other one, seen from its back: there is nothing
        /// to draw.
        var isVisible: Bool
    }

    /// One side when the turn from a story to the one after it has got to `p` (0 to 1). Going back, `p` runs
    /// from 1 to 0. `later` is the side of the story that comes after.
    static func side(_ p: CGFloat, later: Bool, rightToLeft: Bool, width: CGFloat) -> Side {
        guard width > 0 else { return Side(transform: CATransform3DIdentity, shade: 0, isVisible: true) }
        let way: CGFloat = rightToLeft ? -1 : 1
        let edge = way * (width / 2 - p * width)
        let angle = way * (later ? .pi / 2 * (1 - p) : -.pi / 2 * p)
        // from the middle of this side to its middle beside the shared edge
        let away = way * (later ? width / 2 : -width / 2)
        var transform = CATransform3DIdentity
        transform.m34 = -1 / (distance * width)
        transform = CATransform3DTranslate(transform, edge, 0, 0)
        transform = CATransform3DRotate(transform, angle, 0, 1, 0)
        transform = CATransform3DTranslate(transform, away, 0, 0)
        let reach = point(transform, x: away, y: 0).x - point(transform, x: -away, y: 0).x
        return Side(transform: transform, shade: 0.5 * (later ? 1 - p : p), isVisible: reach * (away < 0 ? -1 : 1) > 0.5)
    }

    /// Where a point of a side, from its middle, is seen on the screen, from the screen's middle.
    static func point(_ t: CATransform3D, x: CGFloat, y: CGFloat) -> CGPoint {
        let w = x * t.m14 + y * t.m24 + t.m44
        return CGPoint(x: (x * t.m11 + y * t.m21 + t.m41) / w, y: (x * t.m12 + y * t.m22 + t.m42) / w)
    }
}
