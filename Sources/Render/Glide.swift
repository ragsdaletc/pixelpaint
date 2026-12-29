import QuartzCore
import UIKit

/// Moves a view to a new place in a quarter of a second. A touch stops it where it is.
final class Glide: NSObject {
    static let duration = 0.25
    private var link: CADisplayLink?
    private var started: CFTimeInterval = 0
    private var step: ((Double) -> Void)?

    /// Fast at first, then slowing into place.
    static func ease(_ t: Double) -> Double {
        let left = 1 - min(1, max(0, t))
        return 1 - left * left * left
    }

    /// Calls `step` with 0...1 on every frame, ending with exactly 1.
    func start(_ step: @escaping (Double) -> Void) {
        stop()
        guard !MainActor.assumeIsolated({ UIAccessibility.isReduceMotionEnabled }) else { step(1); return }
        self.step = step
        started = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        step = nil
    }

    @objc private func tick() {
        let t = (CACurrentMediaTime() - started) / Self.duration
        let step = self.step
        if t >= 1 { stop() }
        step?(Self.ease(t))
    }
}

/// Where a flat canvas sits: its corner or offset, and its scale.
struct SheetPlace: Equatable {
    var origin: CGPoint
    var scale: CGFloat

    /// Zooms around one fixed point on the way, so nothing swerves.
    func toward(_ goal: SheetPlace, _ t: Double) -> SheetPlace {
        if t >= 1 { return goal }
        let size = scale * pow(goal.scale / scale, CGFloat(t))
        let same = abs(goal.scale - scale) < 0.0001 * scale
        let k = same ? CGFloat(t) : (size - scale) / (goal.scale - scale)
        return SheetPlace(origin: CGPoint(x: origin.x + (goal.origin.x - origin.x) * k,
                                          y: origin.y + (goal.origin.y - origin.y) * k), scale: size)
    }
}
