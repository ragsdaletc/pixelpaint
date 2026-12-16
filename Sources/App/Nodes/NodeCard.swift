import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Floating settings card for the selected node: one control per parameter, each with a
/// star that exposes it in the layer's settings.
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
                ViewThatFits(in: .vertical) {
                    rows(node, spec)
                    ScrollView { rows(node, spec) }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 10)
        }
    }

    private func rows(_ node: GraphNode, _ spec: NodeSpec) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if spec.params.isEmpty {
                Text("This node has no settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(spec.params, id: \.name) { p in
                HStack(alignment: .top, spacing: 4) {
                    ParamControl(model: model, node: node, spec: p)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ExposeStar(model: model, node: node.id, param: p.name)
                }
            }
        }
    }
}

private struct ExposeStar: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: UUID
    let param: String

    var body: some View {
        let on = GraphEditing.isExposed(model.graph, node: node, param: param)
        Button { model.toggleExposed(node, param) } label: {
            Image(systemName: on ? "star.fill" : "star")
                .foregroundStyle(on ? Color.yellow : Color.secondary)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(on ? "Hide from layer settings" : "Show in layer settings")
    }
}

/// The control for one parameter, chosen by the kind of its default value.
private struct ParamControl: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    let spec: ParamSpec

    var body: some View {
        switch spec.defaultValue {
        case .float:
            FloatControl(model: model, node: node.id, spec: spec, value: floatValue)
        case .int:
            IntControl(model: model, node: node.id, spec: spec, value: intValue)
        case .bool:
            Toggle(spec.label, isOn: Binding(
                get: { if case .bool(let b) = node.value(spec.name) { return b } else { return false } },
                set: { model.setParam(node.id, spec.name, .bool($0), record: true) }))
                .frame(minHeight: 44)
        case .option:
            OptionControl(model: model, node: node, spec: spec)
        case .color:
            ColorPicker(spec.label, selection: colorBinding, supportsOpacity: false)
                .frame(minHeight: 44)
        case .vector:
            VectorControl(model: model, node: node, spec: spec)
        case .ramp:
            RampControl(model: model, node: node, spec: spec)
        case .layer:
            LayerControl(model: model, node: node, spec: spec)
        case .palette:
            PaletteControl(model: model, node: node, spec: spec)
        case .image:
            ImageControl(model: model, node: node, spec: spec)
        }
    }

    private var floatValue: Float {
        if case .float(let f) = node.value(spec.name) { return f }
        return 0
    }

    private var intValue: Int {
        if case .int(let i) = node.value(spec.name) { return i }
        return 0
    }

    private var colorBinding: Binding<Color> {
        let id = node.id
        let name = spec.name
        let current = node.value(name)
        return Binding(
            get: {
                guard case .color(let c) = current else { return .gray }
                return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
            },
            set: { newColor in
                let f = PaintDocument.rgbaFloat(from: newColor)
                model.setParam(id, name, .color(f), record: false)
                model.commitSoon()
            })
    }
}

private struct FloatControl: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: UUID
    let spec: ParamSpec
    let value: Float

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(spec.label)
                Spacer()
                if spec.range != nil {
                    Text(value, format: .number.precision(.fractionLength(0...3)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            if let range = spec.range {
                Slider(value: Binding(get: { value },
                                      set: { model.setParam(node, spec.name, .float($0), record: false) }),
                       in: range,
                       onEditingChanged: { editing in
                           if !editing { model.commit() }
                       })
            } else {
                TextField(spec.label, value: Binding(
                    get: { Double(value) },
                    set: { model.setParam(node, spec.name, .float(Float($0)), record: true) }),
                          format: .number)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    .frame(minHeight: 44)
            }
        }
    }
}

private struct IntControl: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: UUID
    let spec: ParamSpec
    let value: Int

    private var bounds: ClosedRange<Int> {
        guard let r = spec.range else { return 0...100 }
        return Int(r.lowerBound)...Int(r.upperBound)
    }

    var body: some View {
        let b = bounds
        VStack(alignment: .leading, spacing: 2) {
            Stepper(value: Binding(get: { value },
                                   set: { model.setParam(node, spec.name, .int($0), record: true) }),
                    in: b) {
                HStack {
                    Text(spec.label)
                    Spacer()
                    Text("\(value)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
            if b.upperBound - b.lowerBound > 16 {
                Slider(value: Binding(
                    get: { Double(value) },
                    set: { model.setParam(node, spec.name, .int(Int($0.rounded())), record: false) }),
                       in: Double(b.lowerBound)...Double(b.upperBound), step: 1,
                       onEditingChanged: { editing in
                           if !editing { model.commit() }
                       })
            }
        }
    }
}

private struct OptionControl: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    let spec: ParamSpec

    var body: some View {
        let current: String = {
            if case .option(let s) = node.value(spec.name) { return s }
            return spec.options.first ?? ""
        }()
        Picker(spec.label, selection: Binding(
            get: { current },
            set: { model.setParam(node.id, spec.name, .option($0), record: true) })) {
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

private struct VectorControl: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    let spec: ParamSpec

    var body: some View {
        let v: SIMD3<Float> = {
            if case .vector(let x) = node.value(spec.name) { return x }
            return .zero
        }()
        let range: ClosedRange<Float> = spec.name == "center" ? 0...1 : -1...1
        VStack(alignment: .leading, spacing: 2) {
            Text(spec.label)
            axis("X", v, 0, range)
            axis("Y", v, 1, range)
        }
    }

    private func axis(_ label: String, _ v: SIMD3<Float>, _ k: Int, _ range: ClosedRange<Float>) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary).frame(width: 16)
            Slider(value: Binding(get: { v[k] }, set: { x in
                var nv = v
                nv[k] = x
                model.setParam(node.id, spec.name, .vector(nv), record: false)
            }), in: range, onEditingChanged: { editing in
                if !editing { model.commit() }
            })
            Text(v[k], format: .number.precision(.fractionLength(2)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

private struct LayerControl: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    let spec: ParamSpec

    var body: some View {
        let choices = model.layerChoices
        let current: UUID? = {
            if case .layer(let id) = node.value(spec.name) { return id }
            return nil
        }()
        let currentName = current.flatMap { id in choices.rows.first { $0.id == id }?.node.name }
        HStack {
            Text(spec.label)
            Spacer()
            Menu {
                Button("None") { model.setParam(node.id, spec.name, .layer(nil), record: true) }
                ForEach(choices.rows) { row in
                    Button(String(repeating: "    ", count: row.depth) + row.node.name) {
                        model.setParam(node.id, spec.name, .layer(row.id), record: true)
                    }
                    .disabled(!choices.readable.contains(row.id))
                }
            } label: {
                Text(currentName ?? (current == nil ? "Choose a layer" : "Missing layer"))
                    .foregroundStyle(currentName == nil ? Color.orange : Color.accentColor)
                    .frame(minHeight: 44)
            }
        }
    }
}

private struct PaletteControl: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    let spec: ParamSpec

    var body: some View {
        let current: PaletteCopy? = {
            if case .palette(let p) = node.value(spec.name) { return p }
            return nil
        }()
        HStack {
            Text(spec.label)
            Spacer()
            Menu {
                Button("Active palette") { model.setParam(node.id, spec.name, .palette(nil), record: true) }
                ForEach(model.palettes) { pal in
                    Button(pal.name) {
                        model.setParam(node.id, spec.name, .palette(Self.copy(pal)), record: true)
                    }
                }
            } label: {
                Text(current?.name ?? "Active palette").frame(minHeight: 44)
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
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    let spec: ParamSpec
    @State private var picking = false

    var body: some View {
        let id: UUID? = {
            if case .image(let i) = node.value(spec.name) { return i }
            return nil
        }()
        let data = id.flatMap { model.graph.images[$0] }
        HStack {
            Text(spec.label)
            Spacer()
            if let data, let img = UIImage(data: data) {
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
            guard let raw = try? Data(contentsOf: url), let png = UIImage(data: raw)?.pngData() else {
                model.flash("That image couldn't be read.")
                return
            }
            model.setImage(node.id, spec.name, png: png)
        }
    }
}

// MARK: - Ramp

private struct RampControl: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    let spec: ParamSpec

    var body: some View {
        let stops: [RampStop] = {
            if case .ramp(let s) = node.value(spec.name) { return s }
            return []
        }()
        VStack(alignment: .leading, spacing: 4) {
            Text(spec.label)
            RampEditor(stops: stops) { newStops, final in
                model.setParam(node.id, spec.name, .ramp(newStops), record: false)
                if final { model.commit() } else { model.commitSoon() }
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
                ColorPicker("Stop color", selection: stopColor(i), supportsOpacity: false)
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

    private func stopColor(_ i: Int) -> Binding<Color> {
        Binding(
            get: { Self.color(stops[i].color) },
            set: { c in
                guard stops.indices.contains(i) else { return }
                var s = stops
                s[i].color = PaintDocument.rgbaFloat(from: c)
                onChange(s, false)
            })
    }

    static func color(_ c: SIMD4<Float>) -> Color {
        Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}
