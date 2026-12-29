import SwiftUI
import UniformTypeIdentifiers

struct BrushStrokeControls: View {
    @ObservedObject var doc: PaintDocument
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let tip = doc.dynamics.tip {
                    Canvas { context, size in
                        let cell = size.width / 64
                        for y in 0..<64 {
                            for x in 0..<64 {
                                let alpha = tip.sample((Float(x) - 31.5) / 32, (Float(y) - 31.5) / 32)
                                let rect = CGRect(x: CGFloat(x)*cell, y: CGFloat(y)*cell, width: cell, height: cell)
                                context.fill(Path(rect), with: .color(.white.opacity(Double(alpha))))
                            }
                        }
                    }.frame(width: 64, height: 64).background(.black)
                }
                Button(doc.dynamics.tip == nil ? "Import brush tip…" : "Replace tip…") { importing = true }
                Spacer()
                if doc.dynamics.tip != nil {
                    Button("Clear") { doc.dynamics.tip = nil }
                }
            }.buttonStyle(.borderless).frame(minHeight: 40)
            Text("Tips use transparency, or brightness from opaque images.")
                .font(.caption).foregroundStyle(.secondary)
            control("Spacing", $doc.dynamics.spacing, 250)
            control("Stabilization", $doc.dynamics.stabilization, 95)
            DisclosureGroup("Rotation & variation") {
                control("Tip angle", $doc.dynamics.options.angle, 360, "°")
                Toggle("Follow stroke", isOn: $doc.dynamics.options.follow).frame(minHeight: 44)
                control("Rotation jitter ±", $doc.dynamics.options.rotation, 180, "°")
                control("Size jitter", $doc.dynamics.options.size, 100)
                control("Opacity jitter", $doc.dynamics.options.opacity, 100)
                control("Scatter", $doc.dynamics.options.scatter, 300)
            }
            Button("Reset stroke settings") { doc.dynamics = BrushDynamics() }.frame(minHeight: 40)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let image = PixelImage.decodeRGBA(try Data(contentsOf: url)) else {
                    doc.flash("Couldn’t read that brush image.")
                    return
                }
                let tip = BrushTip(rgba: image.bytes, width: image.width, height: image.height)
                guard tip.pixels.contains(where: { $0 != 0 }) else {
                    doc.flash("This image has no visible brush marks.")
                    return
                }
                doc.dynamics.tip = tip
                doc.brushShape = .square
            } catch { doc.flash(error.localizedDescription) }
        }
    }

    private func control(_ name: String, _ value: Binding<Int>, _ limit: Int, _ suffix: String = "%") -> some View {
        HStack(spacing: 6) {
            Text(name).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            NumberField(value: Binding(get: { Float(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                        range: 0...Float(limit), clamp: true, integer: true, width: 72)
                .accessibilityLabel(name)
            Text(suffix).foregroundStyle(.secondary).frame(width: 14, alignment: .leading)
        }
    }
}
