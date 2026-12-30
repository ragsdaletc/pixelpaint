import UIKit

/// The outline of what's being dragged out: black with white dashes, so it shows on any color.
final class DragLine {
    private let dark = CAShapeLayer(), light = CAShapeLayer()

    func show(_ path: CGPath?, in view: UIView) {
        if dark.superlayer == nil {
            guard path != nil else { return }
            for (line, color) in [(dark, UIColor.black), (light, UIColor.white)] {
                line.actions = ["path": NSNull()]
                line.fillColor = nil
                line.strokeColor = color.cgColor
                line.lineWidth = 1.5
                view.layer.addSublayer(line)
            }
            light.lineDashPattern = [5, 5]
        }
        dark.path = path
        light.path = path
    }

    /// A line with a dot at each end.
    static func path(from a: CGPoint, to b: CGPoint) -> CGPath {
        let line = UIBezierPath()
        line.move(to: a)
        line.addLine(to: b)
        for p in [a, b] { line.append(UIBezierPath(ovalIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))) }
        return line.cgPath
    }
}
