import UIKit
import simd

/// Screen-space paths shared by drawing and Pencil picking. World axes are Z-up.
struct TransformGizmo {
    typealias V = SIMD2<Float>
    static let axes: [SIMD3<Float>] = [SIMD3(1,0,0), SIMD3(0,0,-1), SIMD3(0,1,0)]
    struct Handle {
        let axis: Int
        let path: [V]
    }
    struct Drag {
        let axis: Int
        let direction: V
        let sensitivity: Float
        func change(_ delta: V) -> Float { simd_dot(delta, direction) * sensitivity }
    }
    let center: V
    let operation: MeshAction
    let units: Float
    var handles: [Handle] = []

    init(center: V, operation: MeshAction, enabled: Set<Int>, right: SIMD3<Float>, up: SIMD3<Float>, units: Float) {
        self.center = center
        self.operation = operation
        self.units = units
        let projected = Self.axes.map { V(simd_dot(right,$0), -simd_dot(up,$0)) }
        for i in 0..<3 {
            if operation == .rotate {
                // A plane lock rotates around the perpendicular axis.
                guard enabled.count == 2 ? !enabled.contains(i) : enabled.contains(i) else { continue }
                let u = projected[(i+1)%3], v = projected[(i+2)%3]
                var points: [V] = []
                for k in 0...96 {
                    let a = Float(k) * .pi / 48
                    let radial = u * cos(a) + v * sin(a)
                    points.append(center + radial * 82)
                }
                handles.append(Handle(axis: i, path: points))
            } else if enabled.contains(i) {
                let length = simd_length(projected[i])
                guard length > 0.12 else { continue }
                let unit = projected[i] / length
                handles.append(Handle(axis: i, path: [center + unit * 17, center + unit * (64 + length * 40)]))
            }
        }
    }

    func hit(_ p: V) -> Drag? {
        guard simd_distance(p,center) > 15 else { return nil }
        var best: Float = 17
        var result: Drag?
        for handle in handles {
            for (a,b) in zip(handle.path,handle.path.dropFirst()) {
                let line = b-a
                let length = simd_length(line)
                guard length > 0.05 else { continue }
                let dir = line/length
                let along = min(length,max(0,simd_dot(p-a,dir)))
                let d = simd_distance(p, a + dir * along)
                guard d < best else { continue }
                best = d
                let factor: Float
                switch operation {
                case .move: factor = units
                case .scale: factor = 1 / 100
                case .rotate: factor = 3.75 / max(2,length)
                }
                result = Drag(axis: handle.axis, direction: dir, sensitivity: factor)
            }
        }
        return result
    }
}

/// Passive overlay so finger navigation and Pencil input stay with the Metal view.
final class GizmoOverlay: UIView {
    var layoutData: TransformGizmo? { didSet { setNeedsDisplay() } }
    override func draw(_ rect: CGRect) {
        guard let g = layoutData, let ctx = UIGraphicsGetCurrentContext() else { return }
        func point(_ v: TransformGizmo.V) -> CGPoint { CGPoint(x: CGFloat(v.x), y: CGFloat(v.y)) }
        let colors: [UIColor] = [.systemRed, .systemGreen, .systemBlue]
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.cgColor)
        for h in g.handles {
            let color = colors[h.axis]
            let line = UIBezierPath()
            line.move(to: point(h.path[0]))
            for v in h.path.dropFirst() { line.addLine(to: point(v)) }
            line.lineWidth = 3
            line.lineCapStyle = .round
            color.setStroke()
            line.stroke()
            color.setFill()
            let end = h.path.last!
            let dir = simd_normalize(end-g.center)
            var label = end + dir * 20
            switch g.operation {
            case .move:
                let side = SIMD2<Float>(-dir.y,dir.x)*8
                let arrow = UIBezierPath()
                arrow.move(to: point(end + dir * 6))
                arrow.addLine(to: point(end - dir * 12 + side))
                arrow.addLine(to: point(end - dir * 12 - side))
                arrow.close()
                arrow.fill()
            case .scale:
                UIBezierPath(roundedRect: CGRect(origin: point(end - SIMD2<Float>(repeating: 8)),size: CGSize(width: 16,height: 16)),cornerRadius: 3).fill()
            case .rotate:
                label = h.path[12 + h.axis * 8]
            }
            let name = ["X","Y","Z"][h.axis] as NSString
            name.draw(at: point(label - SIMD2<Float>(5,9)), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 14), .foregroundColor: UIColor.white
            ])
        }
        UIColor.white.setStroke()
        let hub = UIBezierPath(ovalIn: CGRect(origin: point(g.center - SIMD2<Float>(repeating: 10)),size: CGSize(width: 20,height: 20)))
        hub.lineWidth = 3
        hub.stroke()
    }
}
