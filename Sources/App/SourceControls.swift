import SwiftUI
import UniformTypeIdentifiers

struct SourceControls: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode
    @State private var importing = false
    @State private var target: Channel?
    @State private var editing: Channel?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Texture sources").font(.headline)
            ForEach(Channel.allCases) { ch in
                if layer.isFill || layer.sources[ch] != nil {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(ch.label)
                            if let image = layer.sources[ch] {
                                Text("\(image.width) × \(image.height)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let source = layer.sources[ch] {
                            if let img = LayerThumbnail.image(source, keyPrefix: "source-\(layer.id)-\(ch.rawValue)") {
                                Image(uiImage: img).interpolation(.none).resizable().frame(width: 32, height: 32)
                            }
                            Menu {
                                Button("Replace image") { target = ch; importing = true }
                                if layer.isFill || layer.sources.count > 1 {
                                    if layer.overrides[ch] == nil {
                                        Button("Use independent mapping") {
                                            doc.setMapping(layer.mapping, layer: layer.id, channel: ch)
                                        }
                                    } else {
                                        Button("Use shared mapping") { doc.linkSource(ch, layer: layer.id) }
                                    }
                                }
                                if layer.isFill {
                                    Button("Remove image", role: .destructive) {
                                        doc.assignSource(nil, channel: ch, layer: layer.id)
                                    }
                                }
                            } label: {
                                Image(systemName: layer.overrides[ch] == nil ? "link" : "slider.horizontal.3")
                                    .frame(width: 38, height: 36)
                            }.accessibilityLabel("Edit \(ch.label) source")
                        } else {
                            Button { editing = ch } label: {
                                if let fill = layer.fillMaterial, fill.channels.contains(ch) {
                                    if ch.isColor {
                                        let c = fill.sourceColor(ch)
                                        Circle().fill(ColorPanel.color(RGB8(c))).frame(width: 26, height: 26)
                                            .overlay(Circle().stroke(.secondary))
                                    } else {
                                        Text(String(format: "%.2f", Double(fill.sourceColor(ch).x) / 255))
                                    }
                                } else { Text("Value") }
                            }
                            .accessibilityLabel("Set \(ch.label) value")
                            Button { target = ch; importing = true } label: {
                                Image(systemName: "photo.badge.plus").frame(width: 38, height: 36)
                            }.accessibilityLabel("Add \(ch.label) image")
                        }
                    }
                    if layer.overrides[ch] != nil {
                        TextureMappingControls(doc: doc, layer: layer, channel: ch)
                    }
                }
            }
        }
        .popover(item: $editing) { ch in
            if let fill = layer.fillMaterial {
                FillValueEditor(channel: ch, fill: fill) { value in
                    doc.setFillConstant(value, channel: ch, layer: layer.id)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            guard let ch = target else { return }
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                guard let decoded = PixelImage.decodeRGBA(data) else {
                    failure = "Choose an image up to 8192 pixels on each side."
                    return
                }
                doc.assignSource(PaintDocument.sourceImage(decoded, channel: ch), channel: ch, layer: layer.id)
            } catch {
                if (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription }
            }
        }
        .alert("Image unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}

private struct FillValueEditor: View {
    let channel: Channel
    let save: (SIMD4<Float>?) -> Void
    @State private var value: SIMD4<Float>
    @Environment(\.dismiss) private var dismiss

    init(channel: Channel, fill: BrushMaterial, save: @escaping (SIMD4<Float>?) -> Void) {
        self.channel = channel
        self.save = save
        _value = State(initialValue: SIMD4<Float>(fill.sourceColor(channel)) / 255)
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(channel.label).font(.headline)
            if channel.isColor {
                ColorPicker("Color", selection: Binding(get: {
                    Color(red: Double(value.x), green: Double(value.y), blue: Double(value.z))
                }, set: { color in
                    let c = color.resolve(in: EnvironmentValues())
                    value = SIMD4(c.red, c.green, c.blue, 1)
                }), supportsOpacity: false)
            } else {
                NumberField(value: $value.x, range: 0...1, clamp: true)
                Slider(value: $value.x, in: 0...1)
            }
            HStack {
                Button("Clear", role: .destructive) { save(nil); dismiss() }
                Spacer()
                Button("Done") { save(value); dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding().frame(width: 260)
    }
}
