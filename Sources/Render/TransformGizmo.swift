import UIKit
import simd

/// Each path is shared by the renderer and Pencil picker.
struct TransformGizmo {
    typealias V = SIMD2<Float>
    static let axes: [SIMD3<Float>] = [SIMD3(1,0,0), SIMD3(0,0,-1), SIMD3(0,1,0)]
    enum Kind { case arrow, scaleDot, arc, plane, planeScale, hub, rim }
    struct Handle {
        let kind: Kind
        let axis: Int
        let path: [V]
        var opacity: Float = 1
        var front: [Float] = []
        /// A ring facing the camera fills the whole circle, so all of it can be grabbed.
        var facing = false
        var operation: MeshAction {
            switch kind {
            case .arrow, .plane, .hub: return .move
            case .arc: return .rotate
            case .scaleDot, .planeScale, .rim: return .scale
            }
        }
        var constraint: Set<Int> {
            switch kind {
            case .rim, .hub: return [0,1,2]
            case .plane, .planeScale: return Set([0,1,2]).subtracting([axis])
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

        func displacement(_ delta: V, right: SIMD3<Float>, up: SIMD3<Float>,
                          frame: simd_quatf, units: Float) -> SIMD3<Float> {
            let offset = (right * delta.x - up * delta.y) * units
            if handle.kind == .hub { return offset }
            let normal = frame.act(TransformGizmo.axes[axis])
            let ray = simd_cross(right, up)
            let dot = simd_dot(ray, normal)
            guard abs(dot) > 0.001 else { return .zero }
            return offset - ray * (simd_dot(offset, normal) / dot)
        }
    }
    let center: V
    let units: Float
    var handles: [Handle] = []

    /// Everything grows together, so it looks the same but leaves more room between controls.
    static let size: Float = 1.4
    static let inner: Float = 52*size
    static let outer: Float = 70*size
    static let dotRadius: Float = 81*size
    let moveOnly: Bool

    private static func fade(_ v: Float, from low: Float, to high: Float) -> Float {
        let t = min(1, max(0, (v-low)/(high-low)))
        return t*t*(3-2*t)
    }

    init(center: V, right: SIMD3<Float>, up: SIMD3<Float>, units: Float,
         frame: simd_quatf = simd_quatf(real: 1, imag: .zero), moveOnly: Bool = false) {
        self.center = center
        self.units = units
        self.moveOnly = moveOnly
        let camera = simd_cross(right,up)
        let axes = Self.axes.map { frame.act($0) }
        let depth = axes.map { simd_dot($0,camera) }
        let projected = axes.map { V(simd_dot(right,$0),-simd_dot(up,$0)) }
        if !moveOnly {
            // Always project the same oriented circles. Edge-on views collapse
            // naturally, retaining the signed tangent on the front half.
            for i in 0..<3 {
                let j = (i+1)%3, k = (i+2)%3
                let u = projected[j], v = projected[k]
                let tilt = simd_length(projected[i])
                let weight = Self.fade(tilt, from: 0, to: 0.12)
                var path = [V](), front = [Float]()
                for n in 0...96 {
                    let angle = Float(n) * .pi / 48
                    let offset = u*cosf(angle) + v*sinf(angle)
                    path.append(center + offset * Self.inner)
                    if n == 0 { continue }
                    let mid = angle - Float.pi/96
                    let z = depth[j]*cosf(mid) + depth[k]*sinf(mid)
                    // At a pole depth cannot distinguish the halves. Crossfade
                    // into the upper semicircle without reorienting the ring.
                    let facing = Self.fade(z, from: -0.035, to: 0.035)
                    let top = Self.fade(-offset.y, from: -0.05, to: 0.05)
                    front.append(facing*weight + top*(1-weight))
                }
                handles.append(Handle(kind:.arc,axis:i,path:path,front:front,facing:weight < 1))
            }
            handles.append(Handle(kind:.rim, axis:3, path:[center]))
            for i in 0..<3 {
                let u = projected[(i+1)%3], v = projected[(i+2)%3]
                let alpha = Self.fade(abs(depth[i]), from: 0.04, to: 0.38)
                guard alpha > 0 else { continue }
                let diagonal = u+v
                let pad = center + diagonal*(22*Self.size)
                let a = (u+v)*(6*Self.size), b = (u-v)*(6*Self.size)
                handles.append(Handle(kind:.plane, axis:i, path:[pad,pad-a,pad+b,pad+a,pad-b],opacity:alpha))
                handles.append(Handle(kind:.planeScale,axis:i,path:[center+diagonal*(58*Self.size)],opacity:alpha))
            }
        }
        for i in 0..<3 {
            let d = projected[i]
            let alpha = Self.fade(simd_length(d), from: 0.08, to: 0.50)
            guard alpha > 0 else { continue }
            handles.append(Handle(kind:.arrow,axis:i,path:[center,center+d*Self.inner,center+d*Self.outer],opacity:alpha))
            if !moveOnly {
                handles.append(Handle(kind:.scaleDot,axis:i,path:[center+d*Self.dotRadius],opacity:alpha))
            }
        }
        if !moveOnly { handles.append(Handle(kind:.hub,axis:3,path:[center])) }
    }

    /// Inside the gizmo, where a drag that misses every control should do nothing.
    func surrounds(_ p: V) -> Bool {
        !moveOnly && simd_distance(p,center) < Self.dotRadius + 14
    }

    /// The control nearest the touch, measured to its drawn edge. Only what's drawn counts, so
    /// where controls crowd together at some camera angles each still owns the space around it.
    func hit(_ p: V) -> Drag? {
        var best: Float = 15
        var result: Drag?
        func offer(_ score: Float, _ drag: @autoclosure () -> Drag) {
            guard score < best else { return }
            best = score
            result = drag()
        }
        func away(_ a: V, _ b: V) -> Float {
            let v = b-a
            let t = min(1,max(0,simd_dot(p-a,v)/max(1e-9,simd_length_squared(v))))
            return simd_distance(p,a+v*t)
        }
        for h in handles where h.opacity >= 0.2 {
            // Prefer solid controls to ones fading out as they turn toward the camera.
            let fading = (1-h.opacity)*6
            switch h.kind {
            // The shaft is only a guide. Leave the space under it to the rings.
            case .arrow:
                let a = h.path[1], b = h.path[2]
                offer(max(0,away(a,b)-4.6*Self.size)+fading,Drag(handle:h,direction:simd_normalize(b-a),sensitivity:units))
            case .scaleDot, .planeScale:
                let q = h.path[0]
                offer(max(0,simd_distance(p,q)-5*Self.size)+fading,Drag(handle:h,direction:simd_normalize(q-center),sensitivity:0.01))
            case .hub:
                offer(max(0,simd_distance(p,center)-6.5*Self.size),Drag(handle:h,direction:.zero,sensitivity:0.01))
            case .plane:
                let corners = Array(h.path.dropFirst())
                let sides = corners.indices.map { k -> (V,V) in (corners[k],corners[(k+1)%corners.count]) }
                let turns = sides.map { uvCross($0.1-$0.0,p-$0.0) }
                let inside = turns.allSatisfy { $0 >= 0 } || turns.allSatisfy { $0 <= 0 }
                offer((inside ? 0 : sides.map { away($0.0,$0.1) }.min()!)+fading,Drag(handle:h,direction:.zero,sensitivity:0.01))
            case .rim:
                let radius = simd_distance(p,center)
                guard radius > 1 else { continue }
                offer(abs(radius-Self.outer)+3,Drag(handle:h,direction:(p-center)/radius,sensitivity:0.01))
            case .arc:
                for k in h.front.indices where h.facing || h.front[k] > 0.4 {
                    let a = h.path[k], b = h.path[k+1]
                    let length = simd_distance(a,b)
                    guard length > 0.05 else { continue }
                    offer(away(a,b)+3+(1-h.front[k])*2,Drag(handle:h,direction:(b-a)/length,sensitivity:3.75/max(2.5,length)))
                }
            }
        }
        return result
    }
}

final class GizmoOverlay: UIView {
    var curvePoints: [CGPoint?] = []
    /// The curve through them, as drawn.
    var curveLine: [CGPoint?] = []
    /// Points without automatic curving are square.
    var linearPoints = Set<Int>()
    /// A point held over another one, about to be deleted.
    var doomedPoint: CGPoint?
    var latheAxis: (CGPoint,CGPoint)?
    var selectedPoint: Int?
    /// A projection being placed: its outline, and where it's cut open.
    var shape: [[CGPoint?]] = []
    var seam: [CGPoint?] = []
    /// Soft selection: its circle, and the points inside with how much each one moves.
    var soft: (CGPoint, CGFloat)?
    var softPoints: [(CGPoint, CGFloat)] = []
    /// What the dragged selection has landed on.
    var snapSpot: CGPoint?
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
            for (i,p) in curveLine.enumerated() {
                guard let p else { continue }
                if i == 0 || curveLine[i-1] == nil { path.move(to:p) } else { path.addLine(to:p) }
            }
            path.lineWidth = 2
            UIColor.cyan.setStroke()
            path.stroke()
            for (i,p) in curvePoints.enumerated() {
                guard let p else { continue }
                let r: CGFloat = i == selectedPoint ? 8 : 6
                let box = CGRect(origin:p,size:.zero).insetBy(dx:-r,dy:-r)
                let dot = linearPoints.contains(i) ? UIBezierPath(rect:box) : UIBezierPath(ovalIn:box)
                (i == selectedPoint ? UIColor.systemOrange : UIColor.white).setFill()
                dot.fill()
                UIColor.black.setStroke()
                dot.stroke()
            }
        }
        if let p = doomedPoint {
            let dot = UIBezierPath(ovalIn:CGRect(origin:p,size:.zero).insetBy(dx:-11,dy:-11))
            UIColor.systemRed.setFill()
            dot.fill()
            UIColor.white.setStroke()
            dot.lineWidth = 2
            dot.stroke()
        }
        for (i,line) in (shape + [seam]).enumerated() where line.count > 1 {
            let path = UIBezierPath()
            for (k,p) in line.enumerated() {
                guard let p else { continue }
                if k == 0 || line[k-1] == nil { path.move(to:p) } else { path.addLine(to:p) }
            }
            path.lineWidth = i == shape.count ? 2.5 : 1.5
            (i == shape.count ? UIColor.systemOrange : UIColor.cyan.withAlphaComponent(0.85)).setStroke()
            path.stroke()
        }
        if let (center, radius) = soft, radius < 20_000 {
            for (p, weight) in softPoints {
                UIColor.systemOrange.withAlphaComponent(0.15 + 0.85 * weight).setFill()
                ctx.fill(CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
            }
            let ring = UIBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            UIColor.black.withAlphaComponent(0.5).setStroke()
            ring.lineWidth = 3
            ring.stroke()
            UIColor.white.setStroke()
            ring.lineWidth = 1.5
            ring.stroke()
        }
        defer {
            if let p = snapSpot {
                let box = CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                for (color, width) in [(UIColor.black, CGFloat(5)), (UIColor.systemYellow, CGFloat(2.5))] {
                    ctx.setStrokeColor(color.cgColor)
                    ctx.setLineWidth(width)
                    ctx.stroke(box)
                }
            }
        }
        guard let g = layoutData else { return }
        let k = CGFloat(TransformGizmo.size)
        func point(_ v: TransformGizmo.V) -> CGPoint { CGPoint(x: CGFloat(v.x), y: CGFloat(v.y)) }
        let colors = [UIColor(red:1,green:0.33,blue:0.32,alpha:1),
                      UIColor(red:0.35,green:1,blue:0.42,alpha:1),
                      UIColor(red:0.42,green:0.55,blue:1,alpha:1),
                      UIColor(red:0.87,green:0.49,blue:0.28,alpha:0.88)]
        ctx.setShadow(offset:CGSize(width:0,height:0.5),blur:1,color:UIColor.black.withAlphaComponent(0.5).cgColor)
        if !g.moveOnly {
            ctx.setStrokeColor(UIColor(white:0.12,alpha:0.8).cgColor)
            ctx.setLineWidth(1.4*k)
            let r = CGFloat(TransformGizmo.inner)
            ctx.strokeEllipse(in:CGRect(origin:point(g.center),size:.zero).insetBy(dx:-r,dy:-r))
        }
        for h in g.handles {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.setAlpha(CGFloat(h.opacity))
            let color = colors[h.axis]
            let end = h.path.last!
            func box(_ radius: CGFloat) -> CGRect {
                CGRect(origin:point(end),size:.zero).insetBy(dx:-radius,dy:-radius)
            }
            color.setFill()
            color.setStroke()
            switch h.kind {
            case .rim:
                ctx.setLineWidth(1.5*k)
                ctx.strokeEllipse(in:box(CGFloat(TransformGizmo.outer)))
            case .arc:
                ctx.setLineWidth(1.55*k)
                ctx.setLineJoin(.round)
                var start = 0
                while start < h.front.count {
                    let alpha = h.front[start]
                    var stop = start+1
                    while stop < h.front.count && h.front[stop] == alpha { stop += 1 }
                    if alpha > 0 {
                        ctx.setAlpha(CGFloat(alpha))
                        ctx.move(to:point(h.path[start]))
                        for n in (start+1)...stop { ctx.addLine(to:point(h.path[n])) }
                        ctx.strokePath()
                    }
                    start = stop
                }
            case .arrow, .planeScale:
                let dir = simd_normalize(end-g.center)
                let side = SIMD2<Float>(-dir.y,dir.x)*(4.6*TransformGizmo.size)
                let base: SIMD2<Float>
                if h.kind == .arrow {
                    base = h.path[1]
                    ctx.setLineWidth(1.35*k)
                    ctx.move(to:point(g.center))
                    ctx.addLine(to:point(base))
                    ctx.strokePath()
                } else {
                    base = end-dir*(5*TransformGizmo.size)
                }
                ctx.move(to:point(h.kind == .arrow ? end : end+dir*(5*TransformGizmo.size)))
                ctx.addLine(to:point(base+side))
                ctx.addLine(to:point(base-side))
                ctx.closePath()
                ctx.fillPath()
            case .scaleDot: ctx.fillEllipse(in:box(4.5*k))
            case .hub:
                color.withAlphaComponent(0.65).setFill()
                ctx.fillEllipse(in:box(6.5*k))
            case .plane:
                ctx.move(to:point(h.path[1]))
                for corner in h.path.dropFirst(2) { ctx.addLine(to:point(corner)) }
                ctx.closePath()
                ctx.fillPath()
            }
        }
    }
}
