import SwiftUI
import simd

/// Paint's Projection tab: how the active layer's pictures are laid on the model. The same settings
/// have handles in the UV view (UV) or around the model (the others) while the tab is open.
struct ProjectionTab: View {
    @ObservedObject var doc: PaintDocument
    @State private var draft = TextureMapping()

    private var layer: LayerNode? {
        let m = doc.activeMaterialObject
        return m.baseSelected ? nil : m.activeLayer
    }

    var body: some View {
        ScrollView {
            if let layer {
                let choices = doc.projectionChoices(layer)
                if let target = doc.projectionTarget {
                    let locked = doc.activeMaterialObject.layers.isLocked(layer.id)
                    VStack(alignment: .leading, spacing: 10) {
                        if locked {
                            Label("This layer is locked.", systemImage: "lock.fill").font(.subheadline)
                        }
                        controls(layer, target, choices).disabled(locked)
                    }
                    .padding(.bottom, 12)
                } else {
                    Text(nothing(layer)).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("Select a layer to project its images.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .onAppear { doc.projectionOpen = true; sync() }
        .onDisappear {
            doc.endProjection(commit: true)
            doc.projectionOpen = false
        }
        .onReceive(doc.projectionChanged) { sync() }
        .onReceive(doc.objectWillChange) { DispatchQueue.main.async { sync() } }
    }

    private func sync() {
        guard let target = doc.projectionTarget, let now = doc.projection(of: target), now != draft else { return }
        draft = now
    }

    private func nothing(_ layer: LayerNode) -> String {
        if layer.isGroup { return "A group has nothing to project. Select a layer inside it." }
        if layer.isAdjustment { return "An adjustment has nothing to project." }
        if layer.isFill { return "A plain color looks the same from everywhere. Add an image to this fill to project it." }
        return "Nothing to project here. Add an Image node to this layer's graph."
    }

    // MARK: Controls

    @ViewBuilder
    private func controls(_ layer: LayerNode, _ target: ProjectionTarget,
                          _ choices: [(target: ProjectionTarget, name: String)]) -> some View {
        if choices.count > 1 {
            Picker("Image", selection: Binding(get: { whole(target) }, set: { doc.pickedProjection = $0; sync() })) {
                ForEach(choices, id: \.target) { Text($0.name).tag($0.target) }
            }.pickerStyle(.menu)
        }
        if target.node == nil, layer.sources.count > 1 || target.channel != nil { channels(layer, target) }

        title("PROJECTION")
        grid([("UV", "square.grid.2x2", draft.projection == .uv, { choose(.uv) }),
              ("Planar", "square.on.square.dashed", draft.projection.isPlanar, { if !draft.projection.isPlanar { choose(.front) } }),
              ("Box", "cube", draft.projection == .box, { choose(.box) }),
              ("Triplanar", "move.3d", draft.projection == .triplanar, { choose(.triplanar) }),
              ("Cylinder", "cylinder", draft.projection == .cylinder, { choose(.cylinder) }),
              ("Sphere", "globe", draft.projection == .sphere, { choose(.sphere) })])
        if draft.projection.isPlanar {
            Picker("Look from", selection: Binding(get: { draft.projection }, set: { choose($0) })) {
                Text("From X").tag(TextureMapping.Projection.side)
                Text("From Y").tag(TextureMapping.Projection.front)
                Text("From Z").tag(TextureMapping.Projection.top)
            }.pickerStyle(.segmented)
        }

        title("WRAP")
        grid([("Repeat", "square.grid.3x3", draft.wrap == .tile, { wrap(.tile) }),
              ("Mirror", "arrow.left.and.right.righttriangle.left.righttriangle.right", draft.wrap == .mirror, { wrap(.mirror) }),
              ("Clamp", "arrow.left.and.line.vertical.and.arrow.right", draft.wrap == .clamp, { wrap(.clamp) }),
              ("Clip", "scissors", draft.wrap == .clip, { wrap(.clip) })])

        title("TILING")
        Toggle("Link U and V", isOn: Binding(get: { draft.linked == true }, set: { on in
            set { s in
                s.linked = on ? true : nil
                if on { s.tileV = s.tileU }
            }
        }))
        field("U", 0.01...16, limits: 0.01...1000, { $0.tileU }) { s, v in
            s.tileU = v
            if s.linked == true { s.tileV = v }
        }
        if draft.linked != true { field("V", 0.01...16, limits: 0.01...1000, { $0.tileV }) { $0.tileV = $1 } }
        field("Rotation °", -180...180, { $0.angle }) { $0.angle = $1 }
        field("Offset U", -1...1, limits: -100...100, { $0.offsetU }) { $0.offsetU = $1 }
        field("Offset V", -1...1, limits: -100...100, { $0.offsetV }) { $0.offsetV = $1 }
        if draft.projection == .triplanar {
            field("Blend sharpness", 1...16, { $0.sharpness ?? 4 }) { $0.sharpness = $1 }
        }

        if draft.projection != .uv {
            title("POSITION")
            axes(-1...1, limits: -100...100, \.position, .zero)
            title("ANGLE °")
            axes(-180...180, \.turn, .zero)
            title("SIZE")
            axes(0.01...2, limits: 0.001...100, \.size, SIMD3(repeating: 1))
        }
        Text(draft.projection == .uv ? "Drag the frame in the UV view to move, scale or turn it."
             : "Drag the handles around the model to move, scale or turn the projection.")
            .font(.caption).foregroundStyle(.secondary)

        Button("Reset", systemImage: "arrow.counterclockwise") {
            var fresh = TextureMapping()
            fresh.linked = draft.linked
            fresh.projection = draft.projection
            draft = fresh == draft ? TextureMapping() : fresh
            doc.setProjection(draft)
        }.buttonStyle(.bordered)

        if layer.requiresFlatten, target.node == nil {
            Text("Paint on a mask, or flatten to paint on the pixels themselves. Flattening keeps the look and clears these settings.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Flatten projection") { doc.setMapping(layer.mapping, layer: layer.id, flatten: true) }.buttonStyle(.bordered)
        }
    }

    private func whole(_ target: ProjectionTarget) -> ProjectionTarget {
        var t = target
        t.channel = nil
        return t
    }

    @ViewBuilder
    private func channels(_ layer: LayerNode, _ target: ProjectionTarget) -> some View {
        Picker("Applies to", selection: Binding(get: { target.channel }, set: { ch in
            doc.pickedProjection = ProjectionTarget(layer: layer.id, channel: ch)
            sync()
        })) {
            Text("All channels").tag(Channel?.none)
            ForEach(Channel.allCases.filter { layer.sources[$0] != nil }) { ch in
                Text(layer.overrides[ch] == nil ? ch.label : ch.label + " (own)").tag(Channel?.some(ch))
            }
        }.pickerStyle(.menu)
        if let ch = target.channel {
            if layer.overrides[ch] == nil {
                Text("Follows All channels until you change something here.").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Follow All channels again") { doc.linkSource(ch, layer: layer.id) }.buttonStyle(.bordered)
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.caption.bold()).foregroundStyle(.secondary)
    }

    private func grid(_ items: [(name: String, symbol: String, on: Bool, action: () -> Void)]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 6)], spacing: 6) {
            ForEach(items, id: \.name) { item in
                Button(action: item.action) {
                    VStack(spacing: 4) {
                        Image(systemName: item.symbol).font(.title3).frame(height: 24)
                        Text(item.name).font(.caption)
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(item.on ? Color.accentColor : Color.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(item.on ? .isSelected : [])
            }
        }
    }

    private func axes(_ range: ClosedRange<Float>, limits: ClosedRange<Float>? = nil,
                      _ key: WritableKeyPath<TextureMapping, SIMD3<Float>?>, _ base: SIMD3<Float>) -> some View {
        ForEach(0..<3, id: \.self) { i in
            field(TextureMapping.axisNames[i], range, limits: limits, { ($0[keyPath: key] ?? base)[i] }) { s, v in
                var all = s[keyPath: key] ?? base
                all[i] = v
                s[keyPath: key] = all
            }
        }
    }

    private func field(_ label: String, _ range: ClosedRange<Float>, limits: ClosedRange<Float>? = nil,
                       _ get: @escaping (TextureMapping) -> Float,
                       _ put: @escaping (inout TextureMapping, Float) -> Void) -> some View {
        HStack {
            Text(label)
            Spacer()
            NumberField(value: Binding(get: { get(draft) }, set: { v in
                put(&draft, v)
                doc.previewProjection(draft)
            }), range: range, clamp: true, limits: limits, onEnd: { doc.endProjection(commit: true) })
        }.font(.callout)
    }

    private func set(_ change: (inout TextureMapping) -> Void) {
        change(&draft)
        doc.setProjection(draft)
    }

    private func choose(_ p: TextureMapping.Projection) { set { $0.projection = p } }
    private func wrap(_ w: TextureMapping.Wrap) { set { $0.wrap = w } }
}
