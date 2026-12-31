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
            let spec = node.spec
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle().fill(SocketStyle.header(spec.category)).frame(width: 10, height: 10)
                    Text(spec.label).font(.panelTitle)
                    Spacer()
                    Button { model.pick { model.selection = nil } } label: {
                        Icon("close")
                            .foregroundStyle(Theme.dim)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch node.kind {
                        case .paint:
                            Text(node.name == "Fill source" ? "Edit the original fill and its textures in layer properties." :
                                 "Paint on the layer thumbnail. Connect these channels through filters to keep the original strokes editable.")
                                .font(.item)
                        case .paintMask:
                            Text("Select the mask thumbnail to paint. White reveals and black hides. Connect a procedural pattern to Base to combine it with your painted mask.")
                                .font(.item)
                        case .frame:
                            FrameControls(model: model, node: node, actions: actions(node.id, "color")).id(node.id)
                        case .group where node.routeRole != nil:
                            RouteControls(model: model, node: node).id(node.id)
                        case .anchorInput:
                            AnchorControls(model: model, node: node).id(node.id)
                        case .group:
                            VStack(alignment: .leading, spacing: 12) {
                                GroupControls(model: model, node: node)
                                    .id(node.id)
                                if !Self.editableInputs(node, graph: model.graph).isEmpty {
                                    rows(node, spec)
                                }
                            }
                        case .hlsl:
                            codeRows(node)
                        case .groupInputs, .groupOutputs:
                            PinList(model: model, node: node)
                                .id(node.id)
                        default:
                            rows(node, spec)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
                    .id(node.id)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            .panelStyle()
            .shadow(radius: 10)
            .environment(\.nodePalettes, NodePaletteSet(palettes: model.palettes, activeID: model.activePaletteID))
        }
    }

    private func rows(_ node: GraphNode, _ spec: NodeSpec) -> some View {
        // A post process has no layers to read, so there's nothing to choose.
        let onlyPicture = model.use == .post && node.kind == .textureRead && node.value("source") == .option("Picture")
        let wired = model.graph.projectsWire(node)
        let params = spec.params.filter { $0.isVisible(in: node) && !(onlyPicture && $0.name == "source") && !model.graph.isIdle($0.name, of: node) }
        let inputs = Self.editableInputs(node, graph: model.graph)
        return VStack(alignment: .leading, spacing: 12) {
            if params.isEmpty && inputs.isEmpty {
                Text("This node has no settings.")
                    .font(.item)
                    .foregroundStyle(Theme.dim)
            }
            if node.kind == .colorLerp || node.kind == .blur || node.kind == .directionalBlur {
                NodeFamilyPicker(model:model,node:node)
            }
            if wired {
                Text("What’s wired into Color is projected instead of a picture.")
                    .font(.note).foregroundStyle(Theme.dim)
            }
            ForEach(params, id: \.name) { p in
                paramRow(node, p)
            }
            if node.kind == .blend, model.use == .material {
                Text("Shaders work in linear light, so this can look a little different than the same blend in a layer.")
                    .font(.note).foregroundStyle(Theme.dim)
            }
            if !inputs.isEmpty {
                Text("Inputs")
                    .font(.section)
                    .foregroundStyle(Theme.dim)
                ForEach(inputs, id: \.name) { s in
                    inputRow(node, s)
                }
            }
        }
    }

    private var starPlace: String {
        switch model.use {
        case .layer: return "layer settings"
        case .material: return "the Material tab"
        case .post: return "the View menu"
        }
    }

    // MARK: HLSL

    private func codeRows(_ node: GraphNode) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.codeNode != node.id {
                Button { model.codeNode = node.id } label: { Label("Edit code", icon: "code").frame(minHeight: 32) }
                    .buttonStyle(.main)
            }
            Text("Inputs").font(.section).foregroundStyle(Theme.dim)
            ForEach(node.codeInputs, id: \.name) { input in
                VStack(alignment: .leading, spacing: 4) {
                    CodeInputRow(input: input,
                                 rename: { model.apply(GraphEditing.renameCodeInput(model.graph, node: node.id, from: input.name, to: $0), changed: []) },
                                 change: { model.apply(GraphEditing.setCodeInput(model.graph, node: node.id, name: input.name, kind: $0), changed: []) },
                                 remove: { model.removeCodeInput(node.id, input.name) })
                    if input.kind == .texture {
                        textureChoice(node, input.name)
                    } else if let s = Self.editableInputs(node, graph: model.graph).first(where: { $0.name == input.name }) {
                        inputRow(node, s, label: "Value")
                    }
                }
            }
            Menu {
                ForEach(GraphNode.CodeInput.Kind.allCases, id: \.self) { kind in
                    Button(kind.rawValue) { model.apply(GraphEditing.addCodeInput(model.graph, node: node.id, kind: kind), changed: []) }
                }
            } label: { Label("Add input", icon: "plus").frame(minHeight: 44) }
            Divider()
            Text("Result").font(.section).foregroundStyle(Theme.dim)
            Segments("Result", selection: Binding(get: { node.codeResult }, set: {
                model.apply(GraphEditing.setCodeResult(model.graph, node: node.id, $0), changed: [])
            }), [(SocketType.value, "Value"), (.vector, "Vector"), (.color, "Color")])
            Text("Names here are the names in the code. Add an input for anything the code needs, including textures. A texture called Tex is read with Texture2DSample(Tex, TexSampler, UV).")
                .font(.note).foregroundStyle(Theme.dim)
            Text("These work without an input: " + ShaderCode.Given.names(in: model.use).joined(separator: ", ") + ".")
                .font(.note).foregroundStyle(Theme.dim)
            if model.use == .post {
                Text("SceneColor(UV), SceneDepth(UV) and SceneNormal(UV) read the picture at any place.")
                    .font(.note).foregroundStyle(Theme.dim)
            }
        }
    }

    @ViewBuilder
    private func textureChoice(_ node: GraphNode, _ name: String) -> some View {
        let key = GraphNode.textureKey(name)
        let value = node.params[key] ?? .image(nil)
        let source: String = { if case .option(let map) = value { return map } else { return "Picture" } }()
        if model.use != .post || source != "Picture" {
            Picker("Read", selection: Binding(get: { source }, set: {
                model.setParam(node.id, key, $0 == "Picture" ? .image(nil) : .option($0), record: true)
            })) {
                ForEach(NodeCatalog.textureSources, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
        }
        if source == "Picture" {
            let id = Self.image(value)
            ImageControl(spec: ParamSpec(name: key, label: "Picture", defaultValue: .image(nil), range: nil, options: []),
                         imageID: id, data: id.flatMap { model.root.images[$0] },
                         onPick: { model.setImage(node.id, key, fileData: $0) }, onError: { model.flash($0) })
        }
    }

    private func paramRow(_ node: GraphNode, _ p: ParamSpec) -> some View {
        HStack(alignment: .top, spacing: 4) {
            control(node, p)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The layer settings don't know the model's parts.
            if node.kind != .partMask {
                ExposeStar(on: GraphEditing.isExposed(model.graph, node: node.id, param: p.name), place: starPlace) {
                    model.toggleExposed(node.id, p.name)
                }
            }
        }
    }

    private func inputRow(_ node: GraphNode, _ s: SocketSpec, label: String? = nil) -> some View {
        let key = "in:" + s.name
        return HStack(alignment: .top, spacing: 4) {
            inputControl(node, s, label: label)
                .frame(maxWidth: .infinity, alignment: .leading)
            ExposeStar(on: GraphEditing.isExposed(model.graph, node: node.id, param: key), place: starPlace) {
                model.toggleExposed(node.id, key)
            }
        }
    }

    @ViewBuilder
    private func inputControl(_ node: GraphNode, _ s: SocketSpec, label: String? = nil) -> some View {
        let key = "in:" + s.name
        let value = node.value(key)
        let act = actions(node.id, key)
        let spec = Self.inputSpec(s, colorFactor: node.kind == .colorLerp && s.name == "Factor" && node.value("clampFactor") == .bool(true),
                                  label: label)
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
        // The parts of an Image node's Color count once one of them is wired.
        if node.kind == .image && !graph.projectsWire(node) && node.split.contains("in:Color") {
            return []
        }
        return NodeSockets.visibleInputs(node).filter { s in
            s.editable && graph.link(into: node.id, socket: s.name) == nil
        }
    }

    /// A parameter spec for a typed-in input, so the shared controls can show it:
    /// labelled with the socket name, no range, no clamping.
    static func inputSpec(_ s: SocketSpec, colorFactor: Bool = false, label: String? = nil) -> ParamSpec {
        let d = s.defaultValue
        let def: NodeValue
        switch s.type {
        case .color: def = .color(d)
        case .vector: def = .vector(SIMD3<Float>(d.x, d.y, d.z))
        case .value: def = .float(d.x)
        }
        return ParamSpec(name: "in:" + s.name, label: label ?? s.name, defaultValue: def,
                         range: colorFactor ? 0...1 : nil, options: [], clamp: colorFactor)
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
        case .option where node.kind == .partMask && spec.name == "part":
            PartControl(label: spec.label, mask: PartMask(node), mesh: model.mesh, actions: act)
        case .option:
            if node.kind == .math && spec.name == "op" && value != .option("lerp") {
                let visible = ParamSpec(name:spec.name,label:spec.label,defaultValue:spec.defaultValue,
                                        range:spec.range,options:spec.options.filter { $0 != "lerp" })
                OptionControl(spec:visible,value:Self.option(value,spec),actions:act)
            } else {
                OptionControl(spec: spec, value: Self.option(value, spec), actions: act)
            }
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
            ImageControl(spec: spec, imageID: id, data: id.flatMap { model.root.images[$0] },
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

/// One input of an HLSL node: its name, its type and a remove button.
private struct CodeInputRow: View {
    let input: GraphNode.CodeInput
    let rename: (String) -> Void
    let change: (GraphNode.CodeInput.Kind) -> Void
    let remove: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("Name", text: Binding(get: { name }, set: { name = ShaderText.letters($0) }))
                .textFieldStyle(.plain).font(.system(.subheadline, design: .monospaced))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(.horizontal, 8).frame(height: 36).wellStyle()
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { commit() }
                .onChange(of: focused) { _, f in if !f { commit() } }
            Menu {
                ForEach(GraphNode.CodeInput.Kind.allCases, id: \.self) { kind in Button(kind.rawValue) { change(kind) } }
            } label: { Text(input.kind.rawValue).font(.item).frame(minWidth: 64, minHeight: 44) }
            Button(role: .destructive, action: remove) { Icon("minus").frame(width: 36, height: 44) }
                .accessibilityLabel("Remove input")
        }
        .onAppear { name = input.name }
    }

    private func commit() {
        let next = name
        name = input.name
        if !next.isEmpty, next != input.name { rename(next) }
    }
}

/// The top of a group's card: its name, and Open, Ungroup and Save as custom node.
private struct GroupControls: View {
    let model: NodeWorkspaceModel
    let node: GraphNode
    @State private var name = ""
    @FocusState private var focused: Bool
    @State private var saving = false
    @State private var saveName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $name)
                .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 36).wellStyle()
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { rename() }
                .onChange(of: focused) { _, f in if !f { rename() } }
            HStack(spacing: 8) {
                Button {
                    rename()
                    model.open(node.id)
                } label: {
                    Label("Open", icon: "expand").frame(minHeight: 32)
                }
                Button {
                    rename()
                    model.ungroup(node.id)
                } label: {
                    Label("Ungroup", icon: "select").frame(minHeight: 32)
                }
            }
            .buttonStyle(.panel)
            Button {
                rename()
                saveName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? node.spec.label : name
                saving = true
            } label: {
                Label("Save as custom node", icon: "import").frame(minHeight: 32)
            }
            .buttonStyle(.panel)
        }
        .onAppear { name = node.spec.label }
        .onChange(of: node.spec.label) { _, label in if !focused { name = label } }
        .alert("Save as custom node", isPresented: $saving) {
            TextField("Name", text: $saveName)
            Button("Save") { model.saveCustomNode(node.id, name: saveName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Custom nodes are kept on this iPad and listed under My nodes.")
        }
    }

    private func rename() {
        model.renameGroup(node.id, name)
    }
}

/// The card of Group inputs / Group outputs: the open group's pins on that side, each with a
/// rename field and a remove button, then Add pin (a name and a type).
private struct PinList: View {
    let model: NodeWorkspaceModel
    let node: GraphNode
    @State private var adding = false
    @State private var newName = ""
    @State private var newType: SocketType = .value

    private var isInput: Bool { node.kind == .groupInputs }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if node.pins.isEmpty {
                Text(isInput ? "This group has no inputs yet." : "This group has no outputs yet.")
                    .font(.item)
                    .foregroundStyle(Theme.dim)
            }
            ForEach(node.pins, id: \.name) { pin in
                PinRow(pin: pin,
                       rename: { model.renamePin(isInput: isInput, from: pin.name, to: $0) },
                       remove: { model.removePin(isInput: isInput, name: pin.name) })
            }
            if adding {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Pin name", text: $newName)
                        .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 36).wellStyle()
                        .submitLabel(.done)
                        .onSubmit { add() }
                    Segments("Type", selection: $newType,
                             [(SocketType.value, "Value"), (.vector, "Vector"), (.color, "Color")])
                    HStack {
                        Button("Cancel", role: .cancel) { adding = false }
                        Spacer()
                        Button("Add") { add() }
                            .buttonStyle(.main)
                            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(10)
                .background(Theme.line, in: Stepped(.medium))
            } else {
                Button {
                    newName = ""
                    newType = .value
                    adding = true
                } label: {
                    Label("Add pin", icon: "plus").frame(minHeight: 44)
                }
            }
        }
    }

    private func add() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.addPin(isInput: isInput, name: trimmed, type: newType)
        adding = false
    }
}

/// One group pin: its type, a name field (renames on submit or focus loss) and a remove button.
private struct PinRow: View {
    let pin: GroupPin
    let rename: (String) -> Void
    let remove: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(SocketStyle.color(pin.type)).frame(width: 10, height: 10)
            TextField("Name", text: $name)
                .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 36).wellStyle()
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { commit() }
                .onChange(of: focused) { _, f in if !f { commit() } }
            Button(role: .destructive, action: remove) {
                Icon("minus").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Remove pin")
        }
        .onAppear { name = pin.name }
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == pin.name {
            name = pin.name
        } else {
            rename(trimmed)
            // A renamed pin gets a new row; a refused name shows the pin's name again.
            name = pin.name
        }
    }
}

private struct ExposeStar: View {
    let on: Bool
    let place: String
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Icon(on ? "starfull" : "star")
                .foregroundStyle(on ? Theme.warning : Theme.dim)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(on ? "Hide from \(place)" : "Show in \(place)")
    }
}

struct FloatControl: View {
    let spec: ParamSpec
    let value: Float
    let actions: ParamActions
    var integer: Bool = false

    var body: some View {
        HStack {
            Text(spec.label)
            Spacer()
            NumberField(value: Binding(get: { value }, set: { actions.set(.float($0), false) }),
                        range: spec.range, clamp: spec.clamp, limits: spec.limits, integer: integer,
                        onEnd: actions.commit)
        }
    }
}

struct IntControl: View {
    let spec: ParamSpec
    let value: Int
    let actions: ParamActions

    private var numberBinding: Binding<Float> {
        Binding(get: { Float(value) }, set: { actions.set(.int(Int($0.rounded())), false) })
    }

    var body: some View {
        HStack {
            Text(spec.label)
            Spacer()
            NumberField(value: numberBinding, range: spec.range, clamp: spec.clamp, limits: spec.limits, integer: true,
                        onEnd: actions.commit)
        }
        .frame(minHeight: 44)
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
            Stepped(.small)
                .fill(Color(red: Double(color.x), green: Double(color.y), blue: Double(color.z)))
                .frame(width: 44, height: 30)
                .overlay(Stepped(.small).stroke(Theme.line))
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open) {
            content().popoverStyle()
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
        let range: ClosedRange<Float> = spec.range ?? (spec.name == "center" ? 0...1 : -1...1)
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
        }), range: typedOnly ? nil : range, clamp: false, onEnd: actions.commit)
        return HStack {
            Text(label).foregroundStyle(Theme.dim).frame(width: 16)
            Spacer()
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
                    .foregroundStyle(currentName == nil ? Theme.warning : Theme.accent)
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
        return Stepped(.small)
            .fill(LinearGradient(gradient: gradient, startPoint: .leading, endPoint: .trailing))
            .overlay(Stepped(.small).stroke(Theme.line))
    }

    private func handle(_ i: Int, _ stop: RampStop, width w: CGFloat) -> some View {
        let x = CGFloat(stop.position) * w
        return Circle()
            .fill(Self.color(stop.color))
            .overlay(Circle().stroke(selected == i ? Theme.accent : Color.white, lineWidth: 3))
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

private struct NodeFamilyPicker: View {
    @ObservedObject var model: NodeWorkspaceModel
    let node: GraphNode
    var body: some View {
        if node.kind == .colorLerp {
            Segments("Mix type", selection: Binding(get:{ node.mixType },set:{ changeMix($0) }),
                     [(SocketType.value, "Float"), (.color, "Color"), (.vector, "Vector")])
            .disabled(!node.split.isEmpty)
            if !node.split.isEmpty { Text("Recombine split pins to change type.").font(.note) }
        } else {
            Segments("Blur type",selection: Binding(get:{ node.kind }, set:{ changeBlur($0) }),
                     [(NodeKind.blur, "Standard"), (.directionalBlur, "Directional")])
        }
    }

    private func changeMix(_ type: SocketType) {
        var g = model.graph
        guard type != node.mixType, node.split.isEmpty,
              let i = g.nodes.firstIndex(where: { $0.id == node.id }) else { return }
        g.nodes[i].params["mixType"] = .option(type.rawValue)
        for key in ["A","B"] where node.inputValues[key] != nil {
            let v = SocketConvert.convert(node.inputDefault(key), from: node.mixType, to: type)
            switch type {
            case .value: g.nodes[i].inputValues[key] = .float(v.x)
            case .vector: g.nodes[i].inputValues[key] = .vector(SIMD3(v.x,v.y,v.z))
            case .color: g.nodes[i].inputValues[key] = .color(v)
            }
        }
        model.apply(g,changed:[node.id])
    }

    private func changeBlur(_ kind: NodeKind) {
        var g = model.graph
        guard kind != node.kind, let i = g.nodes.firstIndex(where: { $0.id == node.id }) else { return }
        var n = node
        n.params[node.kind.rawValue+"Radius"] = node.value("radius")
        let radius = n.params[kind.rawValue+"Radius"]
        if kind == .blur, case .int(let r) = node.value("radius") {
            n.params["radius"] = radius ?? .float(Float(min(64,max(1,r))))
        } else if case .float(let r) = node.value("radius") {
            n.params["radius"] = radius ?? .int(Int(min(128,max(0,r.rounded()))))
        }
        n.kind = kind
        g.nodes[i] = n
        model.apply(g,changed:[node.id])
    }
}
