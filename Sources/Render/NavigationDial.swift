import UIKit
import simd

func parallelProjection(height: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let z = 1 / (near-far)
    return simd_float4x4(columns: (
        SIMD4(2/(height*aspect),0,0,0), SIMD4(0,2/height,0,0),
        SIMD4(0,0,z,0), SIMD4(0,0,z*near,1)))
}

// A dial snap only overrides perspective in this viewport. The document's
// projection preference remains unchanged, including in other workspaces.
struct AxisProjection {
    private(set) var temporary = false

    mutating func snap(orthographic: Bool) {
        temporary = !orthographic
    }

    static func gridAxes(forward:SIMD3<Float>, parallel:Bool) -> (Int,Int) {
        if parallel && abs(forward.x) > 0.9999 { return (2,1) }
        if parallel && abs(forward.z) > 0.9999 { return (0,1) }
        return (0,2)
    }

    mutating func moved() { temporary = false }

    func usesParallelProjection(orthographic: Bool) -> Bool {
        orthographic || temporary
    }
}

/// Labels use the same Z-up basis as TransformGizmo.
final class NavigationDial: UIView {
    static func placement(width: CGFloat, trailingInset: CGFloat) -> CGRect {
        CGRect(x: max(0, width - trailingInset - 134), y: 8, width: 124, height: 124)
    }

    struct Tip {
        let index: Int
        let center: CGPoint
        let depth: Float
    }
    private var tips: [Tip] = []

    func refresh(_ basis: CameraBasis) {
        tips = (0..<6).map { i -> Tip in
            let axis = TransformGizmo.axes[i%3] * Float(i < 3 ? 1 : -1)
            let x = CGFloat(simd_dot(axis,basis.right))*43
            let y = CGFloat(simd_dot(axis,basis.up))*43
            return Tip(index: i, center: CGPoint(x: 62+x,y: 62-y), depth: -simd_dot(axis,basis.forward))
        }.sorted { $0.depth < $1.depth }
        setNeedsDisplay()
    }

    func axis(at p: CGPoint) -> Int? {
        tips.reversed().first { hypot($0.center.x-p.x,$0.center.y-p.y) < 16 }?.index
    }

    override func draw(_ rect: CGRect) {
        UIColor.black.withAlphaComponent(0.24).setFill()
        UIBezierPath(ovalIn: bounds).fill()
        for tip in tips {
            let i = tip.index
            let color = [UIColor.systemRed, .systemGreen, .systemBlue][i%3]
            color.setStroke()
            let line = UIBezierPath()
            line.move(to: CGPoint(x: 62,y: 62))
            line.addLine(to: tip.center)
            line.lineWidth = 2
            line.stroke()
            let circle = UIBezierPath(ovalIn: CGRect(origin: tip.center,size: .zero).insetBy(dx: -12,dy: -12))
            (i < 3 ? color : UIColor.darkGray).setFill()
            circle.fill()
            circle.stroke()
            let label = ["X","Y","Z","−X","−Y","−Z"][i] as NSString
            let style: [NSAttributedString.Key:Any] = [.font: UIFont.boldSystemFont(ofSize: 12), .foregroundColor: UIColor.white]
            let size = label.size(withAttributes: style)
            label.draw(at: CGPoint(x: tip.center.x-size.width/2,y: tip.center.y-size.height/2), withAttributes: style)
        }
    }
}
