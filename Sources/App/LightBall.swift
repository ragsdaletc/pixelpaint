import SwiftUI
import simd

/// A ball lit from the main light's side, seen from the camera. Drag to move the light;
/// double-tap puts it back. The light stays put when the view turns.
struct LightBall: View {
    let doc: PaintDocument
    let light: SIMD3<Float>
    let camera: CameraBasis
    @State private var last = CGSize.zero

    /// The near side of the ball follows the finger.
    static let radius = CGFloat(1 / SunGizmo.radiansPerPoint)

    var body: some View {
        let d = SunGizmo.toCamera(light, camera: camera)
        let r = Self.radius
        let spot = CGPoint(x: r + CGFloat(d.x) * r, y: r - CGFloat(d.y) * r)
        ZStack {
            Circle().fill(Color(white: 0.1))
            // Behind the ball only its rim is lit.
            Circle().fill(RadialGradient(
                colors: [Color(white: 0.96), Color(white: 0.5), Color(white: 0.1)],
                center: UnitPoint(x: spot.x / (2 * r), y: spot.y / (2 * r)), startRadius: 0,
                endRadius: r * CGFloat(d.z >= 0 ? 1.6 : 1.6 + d.z)))
            Circle().stroke(.white.opacity(0.3), lineWidth: 1)
            Circle().fill(d.z >= 0 ? Color.yellow : .clear)
                .overlay(Circle().stroke(d.z >= 0 ? Color.black.opacity(0.5) : .yellow, lineWidth: 2))
                .frame(width: 14, height: 14).position(spot)
        }
        .frame(width: 2 * r, height: 2 * r)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { g in
                let step = CGSize(width: g.translation.width - last.width, height: g.translation.height - last.height)
                last = g.translation
                doc.lightDirection = SunGizmo.rotated(doc.lightDirection, drag: step, camera: doc.cameraBasis)
            }
            .onEnded { _ in last = .zero })
        .onTapGesture(count: 2) { doc.lightDirection = SunGizmo.defaultDirection }
        .accessibilityLabel("Light direction")
        .accessibilityHint("Drag to move the light. Double-tap to put it back.")
    }
}
