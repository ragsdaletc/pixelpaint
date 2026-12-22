import CoreGraphics
import Foundation

enum RadialHit: Equatable {
    case slot(Int), center, outside
}

/// Geometry of the radial menu: a ring of slots around a center dot, kept on screen.
struct RadialLayout {
    let center: CGPoint
    let slotCenters: [CGPoint]
    let radius: CGFloat
    let slot: CGFloat
    static let centerRadius: CGFloat = 30

    /// `center` is where the menu was asked for; the ring moves inward if it would
    /// otherwise poke past `bounds`. The first slot is at 12 o'clock, then clockwise.
    init(center: CGPoint, count: Int, bounds: CGRect, radius: CGFloat = 85, slot: CGFloat = 52) {
        self.radius = radius
        self.slot = slot
        let reach = radius + slot / 2 + 8 // includes the backdrop disk's margin
        var c = center
        if bounds.width >= reach * 2 { c.x = min(max(c.x, bounds.minX + reach), bounds.maxX - reach) }
        if bounds.height >= reach * 2 { c.y = min(max(c.y, bounds.minY + reach), bounds.maxY - reach) }
        self.center = c
        let n = max(count, 1)
        slotCenters = (0..<count).map { i in
            let a = -Double.pi / 2 + 2 * Double.pi * Double(i) / Double(n)
            return CGPoint(x: c.x + radius * CGFloat(cos(a)), y: c.y + radius * CGFloat(sin(a)))
        }
    }

    func hit(_ p: CGPoint) -> RadialHit {
        func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        if dist(p, center) <= Self.centerRadius { return .center }
        var best: (Int, CGFloat)?
        for (i, s) in slotCenters.enumerated() {
            let d = dist(p, s)
            if d <= slot / 2 + 6, best == nil || d < best!.1 { best = (i, d) }
        }
        if let b = best { return .slot(b.0) }
        return .outside
    }
}

/// Where the wheel opens. Every point here is in overlay space (SwiftUI `.global`, see `UIView.overlayPoint`).
extension RadialLayout {
    /// A window point in the overlay's own coordinates.
    static func localCenter(windowPoint: CGPoint, overlayFrameInWindow: CGRect) -> CGPoint {
        CGPoint(x: windowPoint.x - overlayFrameInWindow.minX, y: windowPoint.y - overlayFrameInWindow.minY)
    }

    /// A finger hold opens the wheel where the finger went down, not where it had drifted
    /// to when the hold fired. `touchDown` is ignored if it can't belong to this hold
    /// (farther than `slop` from where the hold was recognized).
    static func holdPoint(touchDown: CGPoint?, recognized: CGPoint, slop: CGFloat) -> CGPoint {
        guard let d = touchDown, hypot(d.x - recognized.x, d.y - recognized.y) <= slop else { return recognized }
        return d
    }

    /// A squeeze opens the wheel at the hover pose only if the Pencil is over the view that
    /// owns the Pencil interaction (`ownerFrame`); otherwise at the last point the Pencil
    /// hovered or touched in whichever canvas it was over.
    static func squeezePoint(hover: CGPoint?, ownerFrame: CGRect, lastPencil: CGPoint) -> CGPoint {
        guard let h = hover, ownerFrame.width > 0, ownerFrame.height > 0, ownerFrame.contains(h) else { return lastPencil }
        return h
    }
}

/// A panel floating near where it was opened (radial menu, Pencil double-tap).
struct FloatingPanelState: Equatable {
    enum Kind: Equatable { case brush, stencil, color, palette }
    var kind: Kind
    /// Window coordinates.
    var anchor: CGPoint
}

extension RadialLayout {
    enum RingHit: Equatable { case outer(Int), mode(Int), none }

    // Drag targets are sectors. A release in the central dead zone keeps the menu open.
    func ringHit(_ p: CGPoint, modeCount: Int) -> RingHit {
        // Edit has three modes, UV has four, and single rings have none.
        let dual = modeCount > 0
        let x = p.x-center.x, y = p.y-center.y, d = hypot(x,y)
        guard d > (dual ? 31 : 47), d <= radius + slot/2 + 12 else { return .none }
        let inner = dual && d < 77
        let n = inner ? modeCount : slotCenters.count
        guard n > 0 else { return .none }
        let index = (Int((atan2(x,-y) * CGFloat(n) / (2 * .pi)).rounded()) + n) % n
        return inner ? .mode(index) : .outer(index)
    }
}
