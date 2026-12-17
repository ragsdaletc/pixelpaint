import Foundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What a parameter control can do: set the value (and whether that is an undo step),
/// record the current graph, or record shortly (for controls with no "end").
struct ParamActions {
    let set: (NodeValue, Bool) -> Void
    let commit: () -> Void
    let commitSoon: () -> Void
}

/// Floating settings card for the selected node: one control per parameter, each with a
/// star that exposes it in the layer's settings. Only this view observes the model; the
/// controls get values and closures, so canvas pans and evaluations don't re-render them.
struct NodeCard: View {
    @ObservedObject var model: NodeWorkspaceModel
    let nodeID: UUID

    var body: some View {
        if let node = model.graph.node(nodeID) {
            let spec = node.kind.spec
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle().fill(SocketStyle.header(spec.category)).frame(width: 10, height: 10)
                    Text(spec.label).font(.headline)
                    Spacer()
                    Button { model.selection = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close")
                }
                ScrollView {
                    rows(node, spec)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 10)
            .environment(\.nodePalettes, NodePaletteSet(palettes: model.palettes, activeID: model.activePaletteID))
        }
    }

    private func rows(_ node: GraphNode, _ spec: NodeSpec) -> some View {
        let params = spec.params.filter { $0.isVisible(in: node) }
        let inputs = Self.editableInputs(node, graph: model.graph)
        return VStack(alignment: .leading, spacing: 12) {
            if params.isEmpty && inputs.isEmpty {
                Text("This node has no settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(params, id: \.name) { p in
                paramRow(node, p)
            }
            if !inputs.isEmpty {
                Text("Inputs")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(inputs, id: \.name) { s in
                    inputRow(node, s)
                }
            }
        }
    }

    private func paramRow(_ node: GraphNode, _ p: ParamSpec) -> some View {
        HStack(alignment: .top, spacing: 4) {
            control(node, p)
                .frame(maxWidth: .infinity, alignment: .leading)
            ExposeStar(on: GraphEditing.isExposed(model.graph, node: node.id, param: p.name)) {
                model.toggleExposed(node.id, p.name)
            }
        }
    }

    private func inputRow(_ node: GraphNode, _ s: SocketSpec) -> some View {
        let key = "in:" + s.name
        return HStack(alignment: .top, spacing: 4) {
            inputControl(node, s)
                .frame(maxWidth: .infinity, alignment: .leading)
            ExposeStar(on: GraphEditing.isExposed(model.graph, node: node.id, param: key)) {
                model.toggleExposed(node.id, key)
            }
        }
    }

    @ViewBuilder
    private func inputControl(_ node: GraphNode, _ s: SocketSpec) -> some View {
        let key = "in:" + s.name
        let value = node.value(key)
        let act = actions(node.id, key)
        let spec = Self.inputSpec(s)
        switch s.type {
        case .value:
            FloatControl(spec: spec, value: Self.float(value), actions: act)
        case .vector:
            VectorControl(spec: spec, value: Self.vector(value), actions: act)
        case .color:
            ColorControl(spec: spec, value: Self.color(value), actions: act)
        }
    }

    /// The unconnected inputs that take a typed-in value, in the order the node shows them
    /// (split pins show their components). Wired inputs and Coords-style inputs are left out.
    static func editableInputs(_ node: GraphNode, graph: NodeGraph) -> [SocketSpec] {
        NodeSockets.visibleInputs(node).filter { s in
            s.editable && graph.link(into: node.id, socket: s.name) == nil
        }
    }

    /// A parameter spec for a typed-in input, so the shared controls can show it:
    /// labelled with the socket name, no range, no clamping.
    static func inputSpec(_ s: SocketSpec) -> ParamSpec {
        let d = s.defaultValue
        let def: NodeValue
        switch s.type {
        case .color: def = .color(d)
        case .vector: def = .vector(SIMD3<Float>(d.x, d.y, d.z))
        case .value: def = .float(d.x)
        }
        return ParamSpec(name: "in:" + s.name, label: s.name, defaultValue: def,
                         range: nil, options: [], clamp: false)
    }

    /// True when the node's float param is whole-number only (Value with Integer on).
    static func isInteger(_ node: GraphNode, param: String) -> Bool {
        node.kind == .value && param == "value" && bool(node.value("integer"))
    }

    private func actions(_ id: UUID, _ name: String) -> ParamActions {
        let m = model
        return ParamActions(set: { m.setParam(id, name, $0, record: $1) },
                            commit: { m.commit() },
                            commitSoon: { m.commitSoon() })
    }

    @ViewBuilder
    private func control(_ node: GraphNode, _ spec: ParamSpec) -> some View {
        let value = node.value(spec.name)
        let act = actions(node.id, spec.name)
        switch spec.defaultValue {
        case .float:
            FloatControl(spec: spec, value: Self.float(value), actions: act,
                         integer: Self.isInteger(node, param: spec.name))
        case .int:
            IntControl(spec: spec, value: Self.int(value), actions: act)
        case .bool:
            BoolControl(spec: spec, value: Self.bool(value), actions: act)
        case .option:
            OptionControl(spec: spec, value: Self.option(value, spec), actions: act)
        case .color:
            ColorControl(spec: spec, value: Self.color(value), actions: act)
        case .vector:
            VectorControl(spec: spec, value: Self.vector(value), actions: act)
        case .ramp:
            RampControl(spec: spec, stops: Self.ramp(value), actions: act)
        case .layer:
            let choices = model.layerChoices
            LayerControl(spec: spec, value: Self.layer(value), rows: choices.rows,
                         readable: choices.readable, actions: act)
        case .palette:
            PaletteControl(spec: spec, value: Self.palette(value), palettes: model.palettes, actions: act)
        case .image:
            let id = Self.image(value)
            let m = model
            let nodeID = node.id
            let name = spec.name
            ImageControl(spec: spec, imageID: id, data: id.flatMap { model.graph.images[$0] },
                         onPick: { m.setImage(nodeID, name, fileData: $0) },
                         onError: { m.flash($0) })
        }
    }

    // MARK: Value unpacking

    static func float(_ v: NodeValue) -> Float {
        if case .float(let f) = v { return f }
        return 0
    }

    static func int(_ v: NodeValue) -> Int {
        if case .int(let i) = v { return i }
        return 0
    }

    static func bool(_ v: NodeValue) -> Bool {
        if case .bool(let b) = v { return b }
        return false
    }

    static func option(_ v: NodeValue, _ spec: ParamSpec) -> String {
        if case .option(let s) = v { return s }
        return spec.options.first ?? ""
    }

    static func color(_ v: NodeValue) -> SIMD4<Float> {
        if case .color(let c) = v { return c }
        return SIMD4<Float>(0.5, 0.5, 0.5, 1)
    }

    static func vector(_ v: NodeValue) -> SIMD3<Float> {
        if case .vector(let x) = v { return x }
        return .zero
    }

    static func ramp(_ v: NodeValue) -> [RampStop] {
        if case .ramp(let s) = v { return s }
        return []
    }

    static func layer(_ v: NodeValue) -> UUID? {
        if case .layer(let id) = v { return id }
        return nil
    }

    static func palette(_ v: NodeValue) -> PaletteCopy? {
        if case .palette(let p) = v { return p }
        return nil
    }

    static func image(_ v: NodeValue) -> UUID? {
        if case .image(let id) = v { return id }
        return nil
    }
}

private struct ExposeStar: View {
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: on ? "star.fill" : "star")
                .foregroundStyle(on ? Color.yellow : Color.secondary)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(on ? "Hide from layer settings" : "Show in layer settings")
    }
}

struct FloatControl: View {
    let spec: ParamSpec
    let value: Float
    let actions: ParamActions
    var integer: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(spec.label)
                Spacer()
                NumberField(value: Binding(get: { value }, set: { actions.set(.float($0), false) }),
                            range: spec.range, clamp: spec.clamp, integer: integer,
                            onEnd: actions.commit)
            }
            if let range = spec.range {
                Slider(value: Binding(get: { value }, set: { actions.set(.float($0), false) }),
                       in: range,
                       onEditingChanged: { editing in
                           if !editing { actions.commit() }
                       })
            }
        }
    }
}

struct IntControl: View {
    let spec: ParamSpec
    let value: Int
    let actions: ParamActions

    private var bounds: ClosedRange<Int> {
        guard let r = spec.range else { return 0...100 }
        return Int(r.lowerBound)...Int(r.upperBound)
    }

    private var intBinding: Binding<Int> {
        Binding(get: { value }, set: { actions.set(.int($0), true) })
    }

    private var numberBinding: Binding<Float> {
        Binding(get: { Float(value) }, set: { actions.set(.int(Int($0.rounded())), false) })
    }

    var body: some View {
        let b = bounds
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Stepper(spec.label, value: intBinding, in: b)
                NumberField(value: numberBinding, range: spec.range, clamp: spec.clamp, integer: true,
                            onEnd: actions.commit)
            }
            .frame(minHeight: 44)
            if b.upperBound - b.lowerBound > 16 {
                Slider(value: Binding(get: { Double(value) },
                                      set: { actions.set(.int(Int($0.rounded())), false) }),
                       in: Double(b.lowerBound)...Double(b.upperBound), step: 1,
                       onEditingChanged: { editing in
                           if !editing { actions.commit() }
                       })
            }
        }
    }
}

struct BoolControl: View {
    let spec: ParamSpec
    let value: Bool
    let actions: ParamActions

    var body: some View {
        Toggle(spec.label, isOn: Binding(get: { value }, set: { actions.set(.bool($0), true) }))
            .frame(minHeight: 44)
    }
}

struct ColorControl: View {
    let spec: ParamSpec
    let value: SIMD4<Float>
    let actions: ParamActions

    @State private var open = false

    var body: some View {
        HStack {
            Text(spec.label)
            Spacer()
            ColorSwatchButton(color: value, open: $open) {
                NodeColorPicker(color: Binding(
                    get: { value },
                    set: { c in
                        actions.set(.color(c), false)
                        actions.commitSoon()
                    }), onEnd: { actions.commit() })
            }
        }
        .frame(minHeight: 44)
    }
}

/// A color swatch that opens `content` (a color picker) in a popover.
struct ColorSwatchButton<Content: View>: View {
    let color: SIMD4<Float>
    @Binding var open: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button { open = true } label: {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(red: Double(color.x), green: Double(color.y), blue: Double(color.z)))
                .frame(width: 44, height: 30)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.6)))
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open) {
            content().presentationCompactAdaptation(.popover)
        }
    }
}

struct OptionControl: View {
    let spec: ParamSpec
    let value: String
    let actions: ParamActions

    var body: some View {
        Picker(spec.label, selection: Binding(get: { value }, set: { actions.set(.option($0), true) })) {
            ForEach(spec.options, id: \.self) { o in
                Text(Self.title(o)).tag(o)
            }
        }
        .pickerStyle(.menu)
        .frame(minHeight: 44)
    }

    /// "softLight" -> "Soft light".
    static func title(_ option: String) -> String {
        var out = ""
        for ch in option {
            if ch.isUppercase {
                out.append(" ")
                out.append(contentsOf: ch.lowercased())
            } else {
                out.append(ch)
            }
        }
        return out.prefix(1).uppercased() + out.dropFirst()
    }
}

struct VectorControl: View {
    let spec: ParamSpec
    let value: SIMD3<Float>
    let actions: ParamActions

    /// Axis labels shown: typed-in vector inputs ("in:" names) are full 3D values, so they show
    /// Z; vector params are 2D offsets/scales/centers and show X and Y.
    static func axisLabels(for spec: ParamSpec) -> [String] {
        spec.name.hasPrefix("in:") ? ["X", "Y", "Z"] : ["X", "Y"]
    }

    var body: some View {
        let range: ClosedRange<Float> = spec.name == "center" ? 0...1 : -1...1
        VStack(alignment: .leading, spacing: 2) {
            Text(spec.label)
            ForEach(Array(Self.axisLabels(for: spec).enumerated()), id: \.offset) { k, label in
                axis(label, k, range)
            }
        }
    }

    private func axis(_ label: String, _ k: Int, _ range: ClosedRange<Float>) -> some View {
        let v = value
        let typedOnly = spec.name.hasPrefix("in:")
        let number = NumberField(value: Binding(get: { v[k] }, set: { x in
            var nv = v
            nv[k] = x
            actions.set(.vector(nv), false)
        }), range: typedOnly ? nil : range, clamp: spec.clamp && !typedOnly, onEnd: actions.commit)
        return HStack {
            Text(label).foregroundStyle(.secondary).frame(width: 16)
            if !typedOnly {
                Slider(value: Binding(get: { v[k] }, set: { x in
                    var nv = v
                    nv[k] = x
                    actions.set(.vector(nv), false)
                }), in: range, onEditingChanged: { editing in
                    if !editing { actions.commit() }
                })
            } else {
                Spacer()
            }
            number
        }
    }
}

struct LayerControl: View {
    let spec: ParamSpec
    let value: UUID?
    let rows: [LayerRowItem]
    let readable: Set<UUID>
    let actions: ParamActions

    var body: some View {
        let currentName = value.flatMap { id in rows.first { $0.id == id }?.node.name }
        HStack {
            Text(spec.label)
            Spacer()
            Menu {
                Button("None") { actions.set(.layer(nil), true) }
                ForEach(rows) { row in
                    Button(String(repeating: "    ", count: row.depth) + row.node.name) {
                        actions.set(.layer(row.id), true)
                    }
                    .disabled(!readable.contains(row.id))
                }
            } label: {
                Text(currentName ?? (value == nil ? "Choose a layer" : "Missing layer"))
                    .foregroundStyle(currentName == nil ? Color.orange : Color.accentColor)
                    .frame(minHeight: 44)
            }
        }
    }
}

struct PaletteControl: View {
    let spec: ParamSpec
    let value: PaletteCopy?
    let palettes: [Palette]
    let actions: ParamActions

    var body: some View {
        HStack {
            Text(spec.label)
            Spacer()
            Menu {
                Button("Active palette") { actions.set(.palette(nil), true) }
                ForEach(palettes) { pal in
                    Button(pal.name) { actions.set(.palette(Self.copy(pal)), true) }
                }
            } label: {
                Text(value?.name ?? "Active palette").frame(minHeight: 44)
            }
        }
    }

    /// The palette's colors copied into the node, so presets look the same on any device.
    static func copy(_ p: Palette) -> PaletteCopy {
        let colors = p.colors.map { c -> SIMD4<Float> in
            let r = Float(c.r) / 255
            let g = Float(c.g) / 255
            let b = Float(c.b) / 255
            return SIMD4<Float>(r, g, b, 1)
        }
        return PaletteCopy(name: p.name, colors: colors)
    }
}

private struct ImageControl: View {
    let spec: ParamSpec
    let imageID: UUID?
    let data: Data?
    let onPick: (Data) -> Void
    let onError: (String) -> Void
    @State private var picking = false

    var body: some View {
        HStack {
            Text(spec.label)
            Spacer()
            if let imageID, let data, let img = NodeImageImport.preview(id: imageID, data: data) {
                Image(uiImage: img)
                    .resizable()
                    .interpolation(.none)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 36, height: 36)
            }
            Button(data == nil ? "Choose image" : "Replace") { picking = true }
                .frame(minHeight: 44)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let raw = try? Data(contentsOf: url) else {
                onError("That image couldn't be read.")
                return
            }
            onPick(raw)
        }
    }
}

/// Image node pictures: imported upright and size-limited, previewed from a small cache.
enum NodeImageImport {
    private static let previews = NSCache<NSString, UIImage>()

    /// The picture as PNG: EXIF orientation applied, longest side at most `maxSide`
    /// (nearest sampling, so pixel art stays crisp). Nil if it can't be decoded.
    static func png(from data: Data, maxSide: Int) -> Data? {
        guard let img = UIImage(data: data), img.size.width > 0, img.size.height > 0 else { return nil }
        let w = img.size.width * img.scale
        let h = img.size.height * img.scale
        let longest = max(w, h)
        let k = min(1, CGFloat(max(1, maxSide)) / longest)
        let size = CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let out = renderer.image { ctx in
            ctx.cgContext.interpolationQuality = .none
            img.draw(in: CGRect(origin: .zero, size: size))
        }
        return out.pngData()
    }

    /// A small (96 px) preview, decoded once per image id.
    static func preview(id: UUID, data: Data) -> UIImage? {
        let key = id.uuidString as NSString
        if let cached = previews.object(forKey: key) { return cached }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = UIImage(cgImage: cg)
        previews.setObject(img, forKey: key)
        return img
    }
}

// MARK: - Ramp

struct RampControl: View {
    let spec: ParamSpec
    let stops: [RampStop]
    let actions: ParamActions

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(spec.label)
            RampEditor(stops: stops) { newStops, final in
                actions.set(.ramp(newStops), false)
                if final { actions.commit() } else { actions.commitSoon() }
            }
        }
    }
}

/// Gradient bar (tap to add a stop) over draggable stop handles (long-press deletes);
/// the selected stop gets a color well.
struct RampEditor: View {
    let stops: [RampStop]
    /// New stops, and whether the edit is finished (an undo step).
    let onChange: ([RampStop], Bool) -> Void
    @State private var selected: Int?
    @State private var pickerOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                VStack(spacing: 0) {
                    bar
                        .frame(height: 28)
                        .onTapGesture(coordinateSpace: .local) { p in
                            if let r = RampEditing.insert(at: Float(p.x / w), into: stops) {
                                selected = r.index
                                onChange(r.stops, true)
                            }
                        }
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(stops.enumerated()), id: \.offset) { i, stop in
                            handle(i, stop, width: w)
                        }
                    }
                    .frame(height: 44)
                    .coordinateSpace(name: "ramp")
                }
            }
            .frame(height: 72)
            if let i = selected, stops.indices.contains(i) {
                HStack {
                    Text("Stop color")
                    Spacer()
                    ColorSwatchButton(color: stops[i].color, open: $pickerOpen) {
                        NodeColorPicker(color: stopColor(i), onEnd: { onChange(stops, true) })
                    }
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var bar: some View {
        let sorted = RampEditing.sorted(stops)
        let gradient = Gradient(stops: sorted.map { s in
            Gradient.Stop(color: Self.color(s.color), location: CGFloat(s.position))
        })
        return RoundedRectangle(cornerRadius: 6)
            .fill(LinearGradient(gradient: gradient, startPoint: .leading, endPoint: .trailing))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
    }

    private func handle(_ i: Int, _ stop: RampStop, width w: CGFloat) -> some View {
        let x = CGFloat(stop.position) * w
        return Circle()
            .fill(Self.color(stop.color))
            .overlay(Circle().stroke(selected == i ? Color.accentColor : Color.white, lineWidth: 3))
            .frame(width: 22, height: 22)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(x: x, y: 22)
            .onTapGesture { selected = i }
            .onLongPressGesture(minimumDuration: 0.5) {
                guard stops.count > 1 else { return }
                selected = nil
                onChange(RampEditing.remove(i, from: stops), true)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("ramp"))
                    .onChanged { g in
                        selected = i
                        onChange(RampEditing.move(i, to: Float(g.location.x / w), in: stops), false)
                    }
                    .onEnded { g in
                        onChange(RampEditing.move(i, to: Float(g.location.x / w), in: stops), true)
                    }
            )
    }

    private func stopColor(_ i: Int) -> Binding<SIMD4<Float>> {
        Binding(
            get: { stops.indices.contains(i) ? stops[i].color : SIMD4(0, 0, 0, 1) },
            set: { c in
                guard stops.indices.contains(i) else { return }
                var s = stops
                s[i].color = c
                onChange(s, false)
            })
    }

    static func color(_ c: SIMD4<Float>) -> Color {
        Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}
