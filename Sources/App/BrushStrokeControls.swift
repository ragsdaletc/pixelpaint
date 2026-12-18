import SwiftUI
import UniformTypeIdentifiers

struct BrushStrokeControls: View {
    @ObservedObject var doc: PaintDocument
    @State private var importing = false

    var body: some View {
        Section {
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
            }.buttonStyle(.borderless)
            BrushSample(setup: BrushSetup(dynamics: doc.dynamics, size: doc.brushSize,
                round: doc.brushShape == .round, pressure: doc.pressureMode.rawValue, curve: doc.pressureCurve))
                .aspectRatio(8.0 / 3.0, contentMode: .fit)
            control("Spacing", $doc.dynamics.spacing, 250, 5)
            control("Stabilization", $doc.dynamics.stabilization, 95, 5)
            DisclosureGroup("Rotation & variation") {
                control("Tip angle", $doc.dynamics.options.angle, 360, 1, "°")
                Toggle("Follow stroke", isOn: $doc.dynamics.options.follow)
                control("Rotation jitter ±", $doc.dynamics.options.rotation, 180, 5, "°")
                control("Size jitter", $doc.dynamics.options.size, 100, 5)
                control("Opacity jitter", $doc.dynamics.options.opacity, 100, 5)
                control("Scatter", $doc.dynamics.options.scatter, 300, 5)
                Text("Scatter is measured in brush diameters. Increase spacing to see individual marks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Reset stroke settings") { doc.dynamics = BrushDynamics() }
        } header: {
            Text("Brush & eraser")
        } footer: {
            Text("Tips use transparency or brightness from opaque images. Square preserves the whole tip. Spacing is a percentage of brush diameter. At zero, strokes use continuous sampling.")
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

    private func control(_ name: String, _ value: Binding<Int>, _ limit: Int, _ step: Int, _ suffix: String = "%") -> some View {
        VStack {
            HStack {
                Text(name)
                Spacer()
                Text(value.wrappedValue == 0 ? "Off" : "\(value.wrappedValue)\(suffix)").monospacedDigit()
            }
            Slider(value: Binding(get: { Double(value.wrappedValue) },
                                  set: { value.wrappedValue = Int($0.rounded()) }),
                   in: 0...Double(limit), step: Double(step))
                .accessibilityLabel(name)
        }
    }
}
