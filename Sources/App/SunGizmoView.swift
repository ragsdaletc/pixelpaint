import Combine
import SwiftUI

/// A small disc in the corner of the 3D view; dragging the sun on it moves the light.
/// Double-tap puts the light back. Not an undo step.
struct SunGizmoView: View {
    let doc: PaintDocument
    @State private var sun = CGPoint.zero

    private static let size: CGFloat = 64
    /// How far the sun travels from the center (keeps its dot inside the circle).
    private static let travel: CGFloat = 25

    var body: some View {
        let c = Self.size / 2
        ZStack {
            Circle().fill(Color.black.opacity(0.25))
            Circle().stroke(Color.white.opacity(0.35), lineWidth: 1)
            Image(systemName: "sun.max.fill")
                .font(.system(size: 16))
                .foregroundStyle(Color.yellow)
                .position(x: c + sun.x, y: c + sun.y)
        }
        .frame(width: Self.size, height: Self.size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                let p = CGPoint(x: g.location.x - c, y: g.location.y - c)
                let cam = SunGizmo.cameraDirection(discPoint: p, radius: Self.travel)
                doc.lightDirection = SunGizmo.toWorld(cam, camera: doc.cameraBasis)
            })
        .onTapGesture(count: 2) { doc.lightDirection = SunGizmo.defaultDirection }
        .onAppear { refresh() }
        .onReceive(doc.sunChanged) { refresh() }
        .accessibilityLabel("Light direction. Drag to move the light, double-tap to reset.")
    }

    private func refresh() {
        let cam = SunGizmo.toCamera(doc.lightDirection, camera: doc.cameraBasis)
        sun = SunGizmo.discPoint(cameraDirection: cam, radius: Self.travel)
    }
}
