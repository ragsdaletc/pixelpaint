import CoreGraphics
import Foundation
import SwiftUI

/// Where the floating preview sits, as fractions of the workspace canvas (so it follows
/// rotation), and the pure math for placing, moving and resizing it.
struct PreviewPlacement: Equatable {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat

    static let margin: CGFloat = 16
    static let minSize = CGSize(width: 200, height: 150)
    /// Default width as a share of the canvas width, and height / width.
    static let defaultWidth: CGFloat = 0.3
    static let aspect: CGFloat = 0.75

    /// The window's frame in a container: the stored placement, or the default (30 % wide,
    /// bottom-right), kept inside the container.
    static func frame(_ p: PreviewPlacement?, in c: CGSize) -> CGRect {
        guard let p else {
            let w = c.width * defaultWidth
            let h = w * aspect
            return clamped(CGRect(x: c.width - margin - w, y: c.height - margin - h, width: w, height: h), in: c)
        }
        let r = CGRect(x: p.x * c.width, y: p.y * c.height, width: p.width * c.width, height: p.height * c.height)
        return clamped(r, in: c)
    }

    /// At least the minimum size (unless the container is smaller), fully inside the margins.
    static func clamped(_ r: CGRect, in c: CGSize) -> CGRect {
        let maxW = max(1, c.width - 2 * margin)
        let maxH = max(1, c.height - 2 * margin)
        let w = min(max(r.width, minSize.width), maxW)
        let h = min(max(r.height, minSize.height), maxH)
        let x = max(margin, min(r.minX, c.width - margin - w))
        let y = max(margin, min(r.minY, c.height - margin - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// A window move starts only after this much finger travel, so taps don't move it.
    static let moveThreshold: CGFloat = 8

    /// Dragged by the title bar.
    static func moved(_ r: CGRect, by d: CGSize, in c: CGSize) -> CGRect {
        clamped(r.offsetBy(dx: d.width, dy: d.height), in: c)
    }

    /// Resized by the top-left corner handle: the bottom-right corner stays put.
    static func resized(_ r: CGRect, by d: CGSize, in c: CGSize) -> CGRect {
        let right = r.maxX
        let bottom = r.maxY
        let maxW = max(minSize.width, right - margin)
        let maxH = max(minSize.height, bottom - margin)
        let w = min(max(r.width - d.width, minSize.width), maxW)
        let h = min(max(r.height - d.height, minSize.height), maxH)
        return CGRect(x: right - w, y: bottom - h, width: w, height: h)
    }

    /// "x,y,w,h" fractions for `@AppStorage`.
    static func encode(_ r: CGRect, in c: CGSize) -> String {
        let cw = max(1, c.width)
        let ch = max(1, c.height)
        let parts = [r.minX / cw, r.minY / ch, r.width / cw, r.height / ch]
        return parts.map { String(format: "%.5f", Double($0)) }.joined(separator: ",")
    }

    static func decode(_ s: String) -> PreviewPlacement? {
        let parts = s.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4, parts.allSatisfy({ $0.isFinite }), parts[2] > 0, parts[3] > 0 else { return nil }
        return PreviewPlacement(x: CGFloat(parts[0]), y: CGFloat(parts[1]),
                                width: CGFloat(parts[2]), height: CGFloat(parts[3]))
    }
}

/// The floating live preview in the node workspace: a look-only 3D view (or UV view) of
/// the model with the node layer's result, dragged by its title bar and resized by its
/// top-left corner. Shows an inspected node's result instead while one is inspected.
struct NodePreviewWindow: View {
    /// Not observed: the views inside redraw themselves when the document asks.
    let doc: PaintDocument
    let container: CGSize
    var handles: TransformHandles?
    /// The selected Transform node: the UV side shows handles to move, turn and scale its picture.
    var frame: TransformFrame?
    /// The post process only shows on the view.
    var hasUV = true
    @AppStorage("nodes.preview") private var stored = ""
    @AppStorage("nodes.previewMode") private var mode = PreviewMode.model
    /// The frame while a drag or resize is under way (stored when it ends).
    @State private var live: CGRect?

    enum PreviewMode: String {
        case model, uv
    }

    private static let titleHeight: CGFloat = 40

    var body: some View {
        let base = PreviewPlacement.frame(PreviewPlacement.decode(stored), in: container)
        let f = live ?? base
        VStack(spacing: 0) {
            titleBar(base)
            Group {
                if mode == .uv, hasUV {
                    UVRepresentable(doc: doc, preview: true, handles: handles, frame: frame)
                } else {
                    ViewportRepresentable(doc: doc, preview: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: f.width, height: f.height)
        .background(Theme.canvas)
        .clipShape(Stepped(.large))
        .overlay(Stepped(.large).stroke(Theme.line, lineWidth: 1))
        .overlay(alignment: .topLeading) { resizeHandle(base) }
        .shadow(radius: 10)
        .offset(x: f.minX, y: f.minY)
    }

    /// Only the title area moves the window: the Model/UV switch sits beside it, outside the
    /// drag, so a tap on the switch (even with a little finger travel) always switches.
    private func titleBar(_ base: CGRect) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Color.clear.frame(width: 28, height: 1)
                Text("Preview")
                    .font(.section)
                Spacer(minLength: 4)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: PreviewPlacement.moveThreshold, coordinateSpace: .global)
                .onChanged { g in live = PreviewPlacement.moved(base, by: g.translation, in: container) }
                .onEnded { g in finish(PreviewPlacement.moved(base, by: g.translation, in: container)) })
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Preview window. Drag to move.")
            if hasUV {
                Segments("Preview", selection: $mode, [(PreviewMode.model, "Model"), (.uv, "UV")])
                    .frame(width: 128)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.titleHeight)
        .background(Theme.bar)
    }

    private func resizeHandle(_ base: CGRect) -> some View {
        Icon("expand", size: 16)
            .frame(width: 28, height: 28)
            .chipStyle()
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in live = PreviewPlacement.resized(base, by: g.translation, in: container) }
                .onEnded { g in finish(PreviewPlacement.resized(base, by: g.translation, in: container)) })
            .accessibilityLabel("Resize preview")
    }

    private func finish(_ r: CGRect) {
        stored = PreviewPlacement.encode(r, in: container)
        live = nil
    }
}
