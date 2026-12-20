import UIKit
import simd

/// Each path is shared by the renderer and Pencil picker.
struct TransformGizmo {
    typealias V = SIMD2<Float>
    static let axes: [SIMD3<Float>] = [SIMD3(1,0,0), SIMD3(0,0,-1), SIMD3(0,1,0)]
    enum Kind { case arrow, scaleDot, arc, crossbar, plane, hub, rim }
    struct Handle {
        let kind: Kind
        let axis: Int
        let path: [V]
        var operation: MeshAction {
            switch kind {
            case .arrow, .plane: return .move
            case .arc, .crossbar, .rim: return .rotate
            case .scaleDot, .hub: return .scale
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

    static let inner: Float = 52
    static let outer: Float = 70
    static let dotRadius: Float = 84
    var rearSegments = [Int:Set<Int>]()
    var moveOnly = false

    init(center: V, right: SIMD3<Float>, up: SIMD3<Float>, units: Float,
         frame: simd_quatf = simd_quatf(real: 1, imag: .zero), moveOnly: Bool = false,
         scaling: Bool = false) {
        self.center = center
        self.units = units
        self.moveOnly = moveOnly
        let camera = simd_cross(right,up)
        let axes = Self.axes.map { frame.act($0) }
        let depth = axes.map { simd_dot($0,camera) }
        let projected = axes.map { V(simd_dot(right,$0),-simd_dot(up,$0)) }

        // At a pole the projection of the depth axis is unstable. Anchor its
        // triangle to the two visible axes so it cannot flip as the camera crosses.
        var directions = [V]()
        for i in 0..<3 {
            let d = projected[i]
            let diagonal = projected[(i+1)%3]+projected[(i+2)%3]
            directions.append(simd_normalize(simd_length(d)<0.28 ? diagonal : d))
        }
        // Fan coincident arrows apart when viewing two axes from the side.
        for i in 0..<3 {
            let j = (i+1)%3
            let a = directions[i], b = directions[j]
            if simd_dot(a,b) > 0.91 {
                let mid = simd_normalize(a+b)
                let side = V(-mid.y,mid.x)
                let sign: Float = simd_dot(a-b,side) < 0 ? -1 : 1
                directions[i] = simd_normalize(mid+side*(0.23*sign))
                directions[j] = simd_normalize(mid-side*(0.23*sign))
            }
        }
        if !moveOnly {
            for i in 0...3 {
                let rim = i == 3
                let u = rim ? V(1,0) : projected[(i+1)%3]
                let v = rim ? V(0,-1) : projected[(i+2)%3]
                if !rim && abs(depth[i]) < 0.24 {
                    // The front of an edge-on ring is a single signed rotation track.
                    let d = simd_normalize(V(-projected[i].y,projected[i].x))*Self.inner
                    handles.append(Handle(kind:.crossbar,axis:i,path:[center-d,center+d]))
                    continue
                }
                let radius = rim ? Self.outer : Self.inner
                var path = [V]()
                for k in 0...96 {
                    let a = Float(k) * .pi / 48
                    let offset = u*cosf(a)+v*sinf(a)
                    path.append(center+offset*radius)
                    if !rim && k>0 {
                        let z = depth[(i+1)%3]*cosf(a)+depth[(i+2)%3]*sinf(a)
                        if (abs(depth[i]) > 0.96 ? offset.y > 0 : z < 0) {
                            rearSegments[i,default:[]].insert(k-1)
                        }
                    }
                }
                handles.append(Handle(kind:rim ? .rim : .arc,axis:i,path:path))
                if !rim && abs(depth[i])>0.38 {
                    let pad = center+simd_normalize(u+v)*32
                    handles.append(Handle(kind:.plane,axis:i,path:[pad]))
                }
            }
            handles.append(Handle(kind:.hub,axis:3,path:[center]))
        }
        for i in 0..<3 {
            let pole = simd_length(projected[i]) < 0.28
            let dir = directions[i]
            let radius = pole ? Self.dotRadius : Self.outer
            let start: Float = moveOnly ? 16 : (pole ? radius-10 : Self.inner)
            handles.append(Handle(kind:.arrow,axis:i,path:[center+dir*start,center+dir*radius]))
            if !moveOnly && (!pole || scaling) {
                let offset = dir * (pole ? -Self.dotRadius : Self.dotRadius)
                handles.append(Handle(kind:.scaleDot,axis:i,path:[center+offset]))
            }
        }
    }

    func hit(_ p: V) -> Drag? {
        // Choose the nearest control before testing rotation tracks. The larger
        // invisible targets overlap, but an exact hit always wins.
        var best: Float = 13
        var result: Drag?
        for h in handles {
            switch h.kind {
            case .arc, .crossbar, .rim: continue
            case .arrow:
                let a = h.path[0], b = h.path[1]
                let dir = simd_normalize(b-a)
                let t = min(simd_distance(a,b),max(0,simd_dot(p-a,dir)))
                let d = simd_distance(p,a+dir*t)
                guard d < best else { continue }
                result = Drag(handle:h,direction:dir,sensitivity:units)
                best = d
            default:
                let d = simd_distance(p,h.path[0])
                guard d < best else { continue }
                let dir = h.kind == .scaleDot ? simd_normalize(h.path[0]-center) : V(0,-1)
                result = Drag(handle:h,direction:dir,sensitivity:0.01)
                best = d
            }
        }
        if let result { return result }
        best = 9
        for h in handles where h.kind == .arc || h.kind == .crossbar || h.kind == .rim {
            for (a,b) in zip(h.path,h.path.dropFirst()) {
                let length = simd_distance(a,b)
                guard length>0.05 else { continue }
                let dir = (b-a)/length
                let along = min(length,max(0,simd_dot(p-a,dir)))
                let d = simd_distance(p,a+dir*along)
                guard d < best else { continue }
                best = d
                let factor: Float = h.kind == .crossbar ? 1 : 3.75/max(2.5,length)
                result = Drag(handle:h,direction:dir,sensitivity:factor)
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
        let colors = [UIColor(red:1,green:0.33,blue:0.32,alpha:1),
                      UIColor(red:0.35,green:1,blue:0.42,alpha:1),
                      UIColor(red:0.42,green:0.55,blue:1,alpha:1),
                      UIColor(red:0.87,green:0.49,blue:0.28,alpha:0.88)]
        ctx.setShadow(offset:CGSize(width:0,height:0.5),blur:1,color:UIColor.black.withAlphaComponent(0.5).cgColor)
        for h in g.handles.sorted(by:{ $0.path.count > $1.path.count }) {
            let color = colors[h.axis]
            let end = h.path.last!
            func box(_ radius: CGFloat) -> CGRect {
                CGRect(origin:point(end),size:.zero).insetBy(dx:-radius,dy:-radius)
            }
            color.setFill()
            switch h.kind {
            case .rim, .arc, .crossbar:
                let front = UIBezierPath(), back = UIBezierPath()
                let rear = g.rearSegments[h.axis] ?? []
                for k in 0..<(h.path.count-1) {
                    let path = rear.contains(k) ? back : front
                    if k == 0 || rear.contains(k) != rear.contains(k-1) {
                        path.move(to:point(h.path[k]))
                    }
                    path.addLine(to:point(h.path[k+1]))
                }
                UIColor(white:0.12,alpha:0.72).setStroke()
                back.lineWidth = 1.5
                back.stroke()
                color.setStroke()
                front.lineWidth = h.kind == .crossbar ? 2 : 1.6
                front.stroke()
            case .arrow:
                let dir = simd_normalize(end-g.center)
                let side = SIMD2<Float>(-dir.y,dir.x)*5.5
                if g.moveOnly {
                    color.setStroke()
                    ctx.setLineWidth(1.8)
                    ctx.move(to:point(h.path[0]))
                    ctx.addLine(to:point(end))
                    ctx.strokePath()
                }
                let base = g.moveOnly ? end-dir*15 : h.path[0]
                let arrow = UIBezierPath()
                arrow.move(to:point(end))
                arrow.addLine(to:point(base+side))
                arrow.addLine(to:point(base-side))
                arrow.close()
                arrow.fill()
            case .scaleDot: UIBezierPath(ovalIn:box(5.5)).fill()
            case .hub:
                color.withAlphaComponent(0.55).setFill()
                UIBezierPath(ovalIn:box(7)).fill()
            case .plane:
                color.withAlphaComponent(0.92).setFill()
                UIBezierPath(rect:box(7)).fill()
            }
        }
    }
}
