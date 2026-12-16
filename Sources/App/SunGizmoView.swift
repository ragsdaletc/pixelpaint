import Combine
import SwiftUI

/// A small 3D arrow in the corner of the 3D view showing which way the light travels
/// (pointing up-right = light from the bottom-left), seen from the camera, with a ball lit
/// by it. Drag to turn the arrow; double-tap puts the light back. Not an undo step.
struct SunGizmoView: View {
    let doc: PaintDocument
    @State private var arrow = SunGizmo.Arrow(tail: .zero, head: .zero, towardViewer: true, endOn: true)
    @State private var lightOnScreen = CGPoint.zero
    @State private var lastDrag = CGSize.zero

    private static let size: CGFloat = 72
    /// Half the arrow's on-screen length when it lies flat across the view.
    private static let reach: CGFloat = 26
    private static let ball: CGFloat = 9

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            ctx.fill(Path(ellipseIn: CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.28)))
            ctx.stroke(Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)),
                       with: .color(.white.opacity(0.35)), lineWidth: 1)
            if !arrow.towardViewer { drawArrow(&ctx, c, behind: true) }
            drawBall(&ctx, c)
            if arrow.towardViewer { drawArrow(&ctx, c, behind: false) }
        }
        .frame(width: Self.size, height: Self.size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { g in
                let d = CGSize(width: g.translation.width - lastDrag.width,
                               height: g.translation.height - lastDrag.height)
                lastDrag = g.translation
                doc.lightDirection = SunGizmo.rotated(doc.lightDirection, drag: d, camera: doc.cameraBasis)
            }
            .onEnded { _ in lastDrag = .zero })
        .onTapGesture(count: 2) { doc.lightDirection = SunGizmo.defaultDirection }
        .onAppear { refresh() }
        .onReceive(doc.sunChanged) { refresh() }
        .accessibilityLabel("Light direction arrow. Drag to turn it, double-tap to reset.")
    }

    private func refresh() {
        arrow = SunGizmo.arrow(light: doc.lightDirection, camera: doc.cameraBasis, radius: Self.reach)
        // Where the light comes from on screen: the opposite of the arrow's head.
        lightOnScreen = arrow.tail
    }

    /// A ball shaded from the side the light comes from.
    private func drawBall(_ ctx: inout GraphicsContext, _ c: CGPoint) {
        let r = Self.ball
        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        let len = max(1, hypot(lightOnScreen.x, lightOnScreen.y))
        let lit = arrow.endOn && !arrow.towardViewer ? 0.0 : 0.6 // light from behind: mostly dark
        let hi = CGPoint(x: c.x + lightOnScreen.x / len * r * lit, y: c.y + lightOnScreen.y / len * r * lit)
        ctx.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(colors: [Color(white: 0.95), Color(white: 0.45), Color(white: 0.12)]),
            center: hi, startRadius: 0, endRadius: r * 2))
    }

    private func drawArrow(_ ctx: inout GraphicsContext, _ c: CGPoint, behind: Bool) {
        let color = Color.yellow.opacity(behind ? 0.55 : 1)
        if arrow.endOn {
            // Straight at the viewer: a dot in a ring; straight away: a cross in a ring.
            let r: CGFloat = Self.ball + 5
            let ring = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.stroke(Path(ellipseIn: ring), with: .color(color), lineWidth: 2)
            if arrow.towardViewer {
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(color))
            } else {
                var x = Path()
                x.move(to: CGPoint(x: c.x - r * 0.7, y: c.y - r * 0.7))
                x.addLine(to: CGPoint(x: c.x + r * 0.7, y: c.y + r * 0.7))
                x.move(to: CGPoint(x: c.x + r * 0.7, y: c.y - r * 0.7))
                x.addLine(to: CGPoint(x: c.x - r * 0.7, y: c.y + r * 0.7))
                ctx.stroke(x, with: .color(color), lineWidth: 2)
            }
            return
        }
        let tail = CGPoint(x: c.x + arrow.tail.x, y: c.y + arrow.tail.y)
        let head = CGPoint(x: c.x + arrow.head.x, y: c.y + arrow.head.y)
        let dx = head.x - tail.x, dy = head.y - tail.y
        let len = max(0.001, hypot(dx, dy))
        let ux = dx / len, uy = dy / len
        // A bigger head when it is nearer the viewer.
        let hl: CGFloat = arrow.towardViewer ? 11 : 8
        let hw: CGFloat = arrow.towardViewer ? 7 : 5
        let base = CGPoint(x: head.x - ux * hl, y: head.y - uy * hl)
        var shaft = Path()
        shaft.move(to: tail)
        shaft.addLine(to: base)
        ctx.stroke(shaft, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        var tip = Path()
        tip.move(to: head)
        tip.addLine(to: CGPoint(x: base.x - uy * hw, y: base.y + ux * hw))
        tip.addLine(to: CGPoint(x: base.x + uy * hw, y: base.y - ux * hw))
        tip.closeSubpath()
        ctx.fill(tip, with: .color(color))
    }
}
