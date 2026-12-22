import SwiftUI

struct TextureMappingControls: View {
    @ObservedObject var doc: PaintDocument
    let layer: LayerNode
    var channel: Channel? = nil
    private var current: TextureMapping { channel.flatMap { layer.overrides[$0] } ?? layer.mapping }
    @State private var dragging = false
    @State private var draft = TextureMapping()

    private func choice<T>(_ key: WritableKeyPath<TextureMapping, T>) -> Binding<T> {
        Binding(get: { current[keyPath: key] }, set: { value in
            var next = current
            next[keyPath: key] = value
            doc.setMapping(next, layer: layer.id, channel: channel)
        })
    }
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(spacing: 10) {
                Picker("Projection", selection: choice(\.projection)) {
                    ForEach(TextureMapping.Projection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("UV wrap", selection: choice(\.wrap)) {
                    ForEach(TextureMapping.Wrap.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if draft.projection == .triplanar {
                    control("Blend sharpness", Binding(get: { draft.sharpness ?? 4 },
                                                       set: { draft.sharpness = $0 }), 1...16, 0.1)
                }
                Toggle("Link U and V", isOn: Binding(get: { current.linked == true }, set: { on in
                    var next = current
                    next.linked = on ? true : nil
                    if on { next.tileV = next.tileU }
                    doc.setMapping(next, layer: layer.id, channel: channel)
                }))
                control("Tiling U", Binding(get: { draft.tileU }, set: { v in
                    draft.tileU = v
                    if draft.linked == true { draft.tileV = v }
                }), 0.1...16, 0.1)
                if draft.linked != true { control("Tiling V", $draft.tileV, 0.1...16, 0.1) }
                control("Rotation °", $draft.angle, -180...180, 1)
                control("Offset U", $draft.offsetU, -1...1, 0.01)
                control("Offset V", $draft.offsetV, -1...1, 0.01)
                HStack {
                    Button("Reset") {
                        draft = TextureMapping()
                        doc.setMapping(draft, layer: layer.id, channel: channel)
                    }
                    .buttonStyle(.bordered)
                }
                if layer.requiresFlatten && channel == nil {
                    Text("Paint on a mask or flatten to edit pixels directly. Flattening keeps the current look and clears mapping settings.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Flatten mapping") { doc.setMapping(layer.mapping, layer: layer.id, flatten: true) }
                        .disabled(dragging)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack {
                Text(channel == nil ? "Texture mapping" : "Independent mapping")
                Spacer()
                if layer.canMapTexture {
                    Text(current.projection.rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: current, initial: true) { _, value in
            doc.endMappingPreview(layer: layer.id, commit: false)
            draft = value
        }
        .onDisappear { doc.endMappingPreview(layer: layer.id, commit: false) }
    }

    private func control(_ label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>,
                         _ step: Float) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(label)
                Spacer()
                NumberField(value: Binding(get: { value.wrappedValue }, set: { next in
                    value.wrappedValue = next
                    doc.previewMapping(draft, layer: layer.id, channel: channel)
                }), range: range, clamp: true, onEnd: {
                    doc.endMappingPreview(layer: layer.id, commit: true)
                }).frame(width: 120)
            }.font(.caption)
            Slider(value: Binding(get: { value.wrappedValue }, set: { next in
                value.wrappedValue = next
                doc.previewMapping(draft, layer: layer.id, channel: channel)
                // Accessibility increments may not have a drag lifecycle.
                if !dragging {
                    DispatchQueue.main.async {
                        if !dragging { doc.endMappingPreview(layer: layer.id, commit: true) }
                    }
                }
            }), in: range, step: step, onEditingChanged: { editing in
                dragging = editing
                if !editing { doc.endMappingPreview(layer: layer.id, commit: true) }
            })
            .accessibilityLabel(Text(label))
        }
    }
}
