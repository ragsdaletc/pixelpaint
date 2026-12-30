import QuartzCore
import UIKit

/// The time shaders read. It only runs while something that uses it is being drawn, and stands still during a stroke,
/// so the Pencil doesn't chase a moving model.
final class ShaderClock: NSObject {
    private(set) var time: Float = 0
    /// The View menu's Play time.
    var plays = true { didSet { if !plays { stop() } } }
    /// A stroke is being drawn in the 3D view.
    var held = false
    /// Draws the views that show something moving.
    var advanced: () -> Void = {}

    private var link: CADisplayLink?
    private var seconds = 0.0
    private var last: CFTimeInterval = 0
    private var used: CFTimeInterval = 0

    /// Called by whatever drew something that uses time. Without these, the clock stops.
    func keepGoing() {
        used = CACurrentMediaTime()
        guard plays, link == nil else { return }
        last = used
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        // The app may have been away for a while.
        let passed = min(0.1, now - last)
        last = now
        if held { used = now; return }
        guard now - used < 0.5 else { stop(); return }
        seconds += passed
        time = Float(seconds)
        advanced()
    }
}
