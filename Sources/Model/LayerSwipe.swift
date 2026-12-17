import Foundation
import CoreGraphics

/// Swipe-to-reveal math for layer rows: drag right-to-left to show Lock, Duplicate and
/// Delete behind the row. Offsets are negative (the row slides left).
enum LayerSwipe {
    static let buttonWidth: CGFloat = 64
    static let revealWidth: CGFloat = 192
    /// How far past `revealWidth` the row may stretch (rubber band).
    static let overshoot: CGFloat = 24
    /// Velocity (points per second) that settles the row regardless of position.
    static let flickVelocity: CGFloat = 300

    /// Row offset while dragging, from the drag's x translation and whether the row was open
    /// when the drag began. Clamped to −revealWidth−overshoot…0; past −revealWidth it
    /// follows the finger at a fifth of the speed.
    static func offset(dragX: CGFloat, startOpen: Bool) -> CGFloat {
        let raw = (startOpen ? -revealWidth : 0) + dragX
        if raw >= 0 { return 0 }
        if raw >= -revealWidth { return raw }
        let excess = -revealWidth - raw
        return -revealWidth - min(overshoot, excess * 0.2)
    }

    /// Where the row comes to rest when the drag ends: 0 (closed) or −revealWidth (open).
    /// A fast flick decides; otherwise it opens iff it's past half way.
    static func settle(offset: CGFloat, velocityX: CGFloat) -> CGFloat {
        if velocityX <= -flickVelocity { return -revealWidth }
        if velocityX >= flickVelocity { return 0 }
        return offset < -revealWidth / 2 ? -revealWidth : 0
    }

    /// True when a movement is a horizontal swipe rather than a scroll: clearly sideways
    /// (|dx| > 12 and |dx| > 1.5·|dy|).
    static func isHorizontalSwipe(translation: CGSize) -> Bool {
        let dx = abs(translation.width)
        let dy = abs(translation.height)
        return dx > 12 && dx > 1.5 * dy
    }

    /// A touch position along x at a moment, for the release velocity.
    struct Sample: Equatable {
        let time: TimeInterval
        let x: CGFloat
    }

    /// Samples older than this before the last one don't count toward the release velocity.
    static let velocityWindow: TimeInterval = 0.1

    /// Release velocity (points per second) averaged over the last `velocityWindow` of
    /// samples, so one noisy touch event doesn't decide a flick. Zero with fewer than two
    /// samples in the window (a lift after a pause carries no flick).
    static func releaseVelocity(_ samples: [Sample]) -> CGFloat {
        guard let last = samples.last else { return 0 }
        guard let first = samples.first(where: { last.time - $0.time <= velocityWindow }) else { return 0 }
        let dt = last.time - first.time
        guard dt > 0 else { return 0 }
        return (last.x - first.x) / CGFloat(dt)
    }
}
