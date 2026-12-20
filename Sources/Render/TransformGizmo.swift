import UIKit
import simd

/// Each path is shared by the renderer and Pencil picker.
struct TransformGizmo {
    typealias V = SIMD2<Float>
    static let axes: [SIMD3<Float>] = [SIMD3(1,0,0), SIMD3(0,0,-1), SIMD3(0,1,0)]
    enum Kind { case arrow, box, arc, plane, hub, rim }
    struct Handle {
        let kind: Kind
        let axis: Int
        let path: [V]
        var operation: MeshAction {
            switch kind {
            case .arrow, .plane: return .move
            case .arc, .rim: return .rotate
            case .box, .hub: return .scale
            }
        }
        var constraint: Set<Int> {
            switch kind {
            case .rim, .hub: return [0,1,2]
            case .plane: return Set([0,1,2]).subtracting([axis])
            default: return [axis]
            }
        }
    }
    struct Drag {
        let handle: Handle
        let direction: V
        let sensitivity: Float
        var axis: Int { handle.axis }
        func change(_ delta: V) -> Float { simd_dot(delta, direction) * sensitivity }
    }
    let center: V
    let units: Float
    var handles: [Handle] = []

    init(center: V, right: SIMD3<Float>, up: SIMD3<Float>, units: Float,
         frame: simd_quatf = simd_quatf(real: 1, imag: .zero), moveOnly: Bool = false) {
        self.center = center
        self.units = units
        let projected = Self.axes.map { axis -> V in
            let a = frame.act(axis)
            return V(simd_dot(right,a), -simd_dot(up,a))
        }
        for i in 0...3 {
            let rim = i == 3
            let u = rim ? V(1,0) : projected[(i+1)%3]
            let v = rim ? V(0,-1) : projected[(i+2)%3]
            let radius: Float = rim ? 132 : 81
            // Edge-on rings collapse onto the axes and intercept arrow drags.
            let facing = abs(u.x*v.y - u.y*v.x)
            if rim || facing > 0.26 {
            var points: [V] = []
            for k in 0...96 {
                let a = Float(k) * .pi / 48
                points.append(center + (u * cos(a) + v * sin(a)) * radius)
            }
            handles.append(Handle(kind: rim ? .rim : .arc, axis: i, path: points))
            }
            guard !rim else { continue }
            if facing > 0.35 {
                let p = center + (u+v)*29
                handles.append(Handle(kind: .plane, axis: i, path: [p]))
            }
            let length = simd_length(projected[i])
            // Keep the depth handle in the free quadrant opposite the plane pad.
            // The near-zero projection otherwise reverses direction across the pole.
            let dir = length < 0.28 ? -simd_normalize(u+v) : projected[i]/length
            handles.append(Handle(kind: .arrow, axis: i, path: [center+dir*15,center+dir*108]))
            handles.append(Handle(kind: .box, axis: i, path: [center+dir*54]))
        }
        if moveOnly { handles.removeAll { $0.kind != .arrow }; return }
        handles.append(Handle(kind: .hub, axis: 3, path: [center]))
    }

    func hit(_ p: V) -> Drag? {
        var best: Float = 12
        var result: Drag?
        for h in handles {
            if h.path.count == 1 {
                let d = simd_distance(h.path[0],p)
                guard d < 16, d-16 < best else { continue }
                best = d-16
                let dir = h.kind == .box ? simd_normalize(h.path[0]-center) : V(0,-1)
                result = Drag(handle: h, direction: dir, sensitivity: 0.01)
                continue
            }
            for (a,b) in zip(h.path,h.path.dropFirst()) {
                let length = simd_distance(a,b)
                guard length > 0.05 else { continue }
                let dir = (b-a)/length
                let along = min(length,max(0,simd_dot(p-a,dir)))
                let d = simd_distance(p,a+dir*along)
                let score = h.kind == .arrow && along > length-20 ? d-4 : d
                guard d < 12, score < best else { continue }
                best = score
                let factor = h.kind == .arrow ? units : 3.75 / max(4,length)
                result = Drag(handle: h, direction: dir, sensitivity: factor)
            }
        }
        return result
    }
}

final class GizmoOverlay: UIView {
    var curvePoints: [CGPoint?] = []
    var latheAxis: (CGPoint,CGPoint)?
    var selectedPoint: Int?
    var closed = false
    var layoutData: TransformGizmo? { didSet { setNeedsDisplay() } }
    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        if let (a,b) = latheAxis {
            ctx.saveGState()
            ctx.setStrokeColor(UIColor.systemOrange.cgColor)
            ctx.setLineWidth(2)
            ctx.setLineDash(phase:0,lengths:[6,5])
            ctx.move(to:a)
            ctx.addLine(to:b)
            ctx.strokePath()
            ctx.restoreGState()
        }
        if !curvePoints.isEmpty {
            let path = UIBezierPath()
            for (i,p) in curvePoints.enumerated() {
                guard let p else { continue }
                if i == 0 || curvePoints[i-1] == nil { path.move(to:p) } else { path.addLine(to:p) }
            }
            if closed { path.close() }
            path.lineWidth = 2
            UIColor.cyan.setStroke()
            path.stroke()
            for (i,p) in curvePoints.enumerated() {
                guard let p else { continue }
                let r: CGFloat = i == selectedPoint ? 8 : 6
                let dot = UIBezierPath(ovalIn:CGRect(origin:p,size:.zero).insetBy(dx:-r,dy:-r))
                (i == selectedPoint ? UIColor.systemOrange : UIColor.white).setFill()
                dot.fill()
                UIColor.black.setStroke()
                dot.stroke()
            }
        }
        guard let g = layoutData else { return }
        func point(_ v: TransformGizmo.V) -> CGPoint { CGPoint(x: CGFloat(v.x), y: CGFloat(v.y)) }
        let colors: [UIColor] = [.systemRed, .systemGreen, .systemBlue, .white]
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.cgColor)
        for h in g.handles.sorted(by: { $0.path.count > $1.path.count }) {
            let color = colors[h.axis]
            color.setStroke()
            color.setFill()
            let end = h.path.last!
            let box = CGRect(origin: point(end - SIMD2<Float>(repeating: 9)), size: CGSize(width: 18,height: 18))
            let path = UIBezierPath()
            path.move(to: point(h.path[0]))
            for v in h.path.dropFirst() { path.addLine(to: point(v)) }
            path.lineWidth = h.kind == .rim ? 2 : 3
            path.lineCapStyle = .round
            path.stroke()
            switch h.kind {
            case .arrow:
                let dir = simd_normalize(end-g.center)
                let side = SIMD2<Float>(-dir.y,dir.x)*8
                let arrow = UIBezierPath()
                arrow.move(to: point(end + dir * 6))
                arrow.addLine(to: point(end - dir * 12 + side))
                arrow.addLine(to: point(end - dir * 12 - side))
                arrow.close()
                arrow.fill()
                let name = ["X","Y","Z"][h.axis] as NSString
                name.draw(at: point(end + dir*14 - SIMD2<Float>(5,8)), withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: 12), .foregroundColor: UIColor.white
                ])
            case .box: UIBezierPath(roundedRect: box, cornerRadius: 3).fill()
            case .hub: UIBezierPath(ovalIn: box.insetBy(dx: -3, dy: -3)).fill()
            case .plane:
                let diamond = UIBezierPath()
                for (index, offset) in [SIMD2<Float>(0,-11), SIMD2(11,0), SIMD2(0,11), SIMD2(-11,0)].enumerated() {
                    if index == 0 { diamond.move(to: point(end + offset)) }
                    else { diamond.addLine(to: point(end + offset)) }
                }
                diamond.close()
                color.withAlphaComponent(0.65).setFill()
                diamond.fill()
                diamond.stroke()
            case .rim, .arc: break
            }
        }
    }
}
