import SwiftUI
import simd

struct ModifierPanel: View {
    @ObservedObject var edit: ModelEdit
    @ObservedObject var doc: PaintDocument
    let index: Int
    let subject:SceneItem
    @State private var expanded: UUID?
    private var stack: [MeshModifier] { subject.modifiers ?? [] }

    var body: some View {
        VStack(spacing: 6) {
            Text(subject.name).lineLimit(1).font(.headline)
            Menu("Add modifier", systemImage: "plus") {
                ForEach(MeshModifier.Kind.allCases.filter { !subject.isPath || $0.worksOnPaths }, id: \.self) { kind in
                    Button(kind.rawValue) {
                        var item = MeshModifier(kind: kind)
                        // A curve can be drawn anywhere, so its mirror starts as a whole copy.
                        if subject.liveCurve == true { item.clip = false }
                        let mesh = doc.mesh
                        guard mesh.objects.indices.contains(index), mesh.objects[index].id == subject.id else { return }
                        let range = subject.vertices
                        if let first = range.first {
                            var lo = mesh.vertices[first].position, hi = lo
                            for v in mesh.vertices[range] {
                                lo = simd_min(lo,v.position)
                                hi = simd_max(hi,v.position)
                            }
                            let size = max(0.0001,simd_reduce_max(hi-lo))
                            if kind == .array { item.distance *= size }
                            if kind == .solidify || kind == .bevel { item.distance *= size }
                            if kind == .mirror { item.threshold *= size }
                        }
                        edit.changeModifiers(index) { $0.append(item) }
                        expanded = item.id
                    }
                }
            }.frame(minHeight: 44)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(stack) { item in
                        card(item)
                            .dropDestination(for:String.self) { keys,_ in
                                guard let key = keys.first,let a = stack.firstIndex(where:{$0.id.uuidString == key}),
                                      let b = stack.firstIndex(where:{$0.id == item.id}),a != b else { return false }
                                edit.changeModifiers(index) { list in
                                    let moving = list.remove(at:a)
                                    list.insert(moving,at:b)
                                }
                                return true
                            }
                    }
                }
            }
            Text(subject.liveCurve == true ? "Enabled modifiers preview live and follow the curve’s points. Copies share UVs."
                 : "Enabled modifiers preview live. Edit the original mesh in component modes. Copies share UVs.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func card(_ item: MeshModifier) -> some View {
        if let i = stack.firstIndex(where: { $0.id == item.id }) {
            VStack {
                HStack(spacing:3) {
                    Image(systemName:"line.3.horizontal").foregroundStyle(.secondary)
                        .frame(width:28,height:44).draggable(item.id.uuidString)
                        .accessibilityLabel("Drag to reorder")
                    Button {
                        expanded = expanded == item.id ? nil : item.id
                    } label: {
                        Label(item.kind.rawValue, systemImage: expanded == item.id ? "chevron.down" : "chevron.right")
                    }
                    Spacer()
                    Button { edit.changeModifiers(index) { $0[i].enabled.toggle() } } label: {
                        Image(systemName: item.enabled ? "eye" : "eye.slash").frame(width: 40,height: 44)
                    }.accessibilityLabel(item.enabled ? "Disable" : "Enable")
                    Menu {
                        Toggle("Include in export",isOn:Binding(get:{ item.exportEnabled ?? item.enabled },
                            set:{ on in edit.changeModifiers(index) { $0[i].exportEnabled = on } }))
                        Button("Move up") { edit.changeModifiers(index) { $0.swapAt(i,i-1) } }.disabled(i == 0)
                        Button("Move down") { edit.changeModifiers(index) { $0.swapAt(i,i+1) } }.disabled(i+1 == stack.count)
                        Button("Duplicate") {
                            var copy = item
                            copy.id = UUID()
                            edit.changeModifiers(index) { $0.insert(copy,at:i+1) }
                        }
                        Button((i == 0 ? "Apply" : "Apply through here")+(subject.liveCurve == true ? " and convert to mesh" : "")) {
                            edit.changeModifiers(index,apply:i) { _ in }
                        }.disabled(!item.enabled || subject.isPath)
                        Button("Remove",role:.destructive) { edit.changeModifiers(index) { $0.remove(at:i) } }
                    } label: { Image(systemName:"ellipsis").frame(width:40,height:44) }
                }
                if subject.isPath && !item.kind.worksOnPaths {
                    Text("Needs a bevel. Turn on Bevel in the curve’s settings to use this.").font(.caption).foregroundStyle(.secondary)
                }
                if expanded == item.id {
                    ModifierSettings(item: item, preview: { edit.previewModifier(index, $0) }, editPath:{ edit.beginArrayPath(index,item) }, groups:subject.vertexGroups ?? [], sources:doc.mesh.objects.filter { !$0.group && $0.id != subject.id }) { changed in
                        edit.changeModifiers(index) { list in
                            if let k = list.firstIndex(where: { $0.id == changed.id }) { list[k] = changed }
                        }
                    }
                }
            }.padding(8).background(.thinMaterial,in:RoundedRectangle(cornerRadius:10))
        }
    }
}

private struct ModifierSettings: View {
    let item: MeshModifier
    let preview: (MeshModifier?) -> Void
    let editPath: () -> Void
    let groups:[PointGroup]
    let sources: [SceneItem]
    let commit: (MeshModifier) -> Void

    @ViewBuilder private var deformationControls:some View {
        Toggle("Reverse axis",isOn:field(\.flipSide))
        if item.kind == .curve {
            Picker("Curve Object",selection:field(\.pathObjectID)) {
                Text("Choose a curve").tag(UUID?.none)
                ForEach(sources.filter { $0.liveCurve == true },id:\.id) { source in
                    Text(source.name).tag(Optional(source.id))
                }
            }
            Toggle("Stretch to Fit",isOn:Binding(get:{ item.fitPath != false },set:{ field(\.fitPath).wrappedValue = $0 }))
            number("Offset",\.distance,-1000...1000)
        } else {
            Picker("Mode",selection:Binding(get:{ item.style ?? .bend },set:{ field(\.style).wrappedValue = $0 })) {
                ForEach(DeformStyle.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            if item.style == .taper || item.style == .stretch {
                number("Factor",\.distance,item.style == .stretch ? -0.99...10 : -2...2)
            } else { number("Angle",\.angle,-720...720) }
        }
        if !groups.isEmpty || item.groupName != nil {
            Picker("Vertex Group",selection:field(\.groupName)) {
                Text("All vertices").tag(String?.none)
                ForEach(groups,id:\.name) { Text($0.name).tag(Optional($0.name)) }
            }
        }
        Text("Add loop cuts along the chosen axis for smoother bends.").font(.caption).foregroundStyle(.secondary)
    }

    private var pattern: Binding<Int> {
        Binding(get:{ item.usePath == true ? 2 : (item.radial ? 1 : 0) },set:{ choice in
            var updated = item
            updated.radial = choice == 1
            updated.usePath = choice == 2
            if choice == 2 && updated.arrayPath == nil {
                updated.arrayPath = CurvePath(points:[[-1,0],[0,0.6],[1,0]])
            }
            commit(updated)
        })
    }

    private func number(_ title: String, _ key: WritableKeyPath<MeshModifier, Float>?,
                        _ range: ClosedRange<Float>) -> some View {
        let value: Float
        if let key { value = item[keyPath: key] }
        else { value = item.remainingPercent ?? 50 }
        func changed(_ n: Float) -> MeshModifier {
            var updated = item
            if let key { updated[keyPath: key] = n }
            else { updated.remainingPercent = n }
            return updated
        }
        return ModifierNumber(title: title, value: value, range: range,
                              preview: { preview($0.map(changed)) },
                              commit: { commit(changed($0)) })
    }

    private func field<T>(_ key: WritableKeyPath<MeshModifier,T>) -> Binding<T> {
        Binding(get: { item[keyPath:key] }, set: { value in
            var changed = item
            changed[keyPath:key] = value
            commit(changed)
        })
    }

    var body: some View {
        VStack(spacing: 10) {
            if item.kind == .mirror || item.kind == .array || item.kind == .simple || item.kind == .curve {
            Picker("Axis",selection:field(\.axis)) {
                Text("X").tag(0)
                Text("Y").tag(1)
                Text("Z").tag(2)
            }.pickerStyle(.segmented)
            }
            if item.kind == .curve || item.kind == .simple {
                deformationControls
            }
            switch item.kind {
            case .curve,.simple: EmptyView()
            case .remesh:
                Stepper("Voxels  \(item.resolution ?? 24)",value:Binding(get:{ item.resolution ?? 24 },set:{ field(\.resolution).wrappedValue = $0 }),in:8...64,step:4)
                Stepper("Smooth  \(item.smoothingPasses ?? 1)",value:Binding(get:{ item.smoothingPasses ?? 1 },set:{ field(\.smoothingPasses).wrappedValue = $0 }),in:0...4)
                Text("Closed solids only. Rebuilds UVs and uses the first material. Existing paint may shift.").font(.caption).foregroundStyle(.orange)
            case .decimate:
                number("Keep (%)", nil, 1...100)
                Toggle("Lock open borders",isOn:Binding(get:{ item.lockBorder ?? true },set:{ field(\.lockBorder).wrappedValue = $0 }))
                Text("UV seams and material borders can limit reduction.").font(.caption)
            case .boolean:
                Picker("Operation",selection:Binding(get:{ item.operation ?? .difference },set:{ field(\.operation).wrappedValue = $0 })) {
                    ForEach(SolidOperation.allCases,id:\.self) { op in Text(op.title).tag(op) }
                }
                Picker("Tool",selection:field(\.operandID)) {
                    Text("Choose mesh").tag(nil as UUID?)
                    ForEach(sources) { obj in Text(obj.name).tag(Optional(obj.id)) }
                }
                Toggle("Hide tool in result",isOn:Binding(get:{ item.hideTool ?? true },set:{ field(\.hideTool).wrappedValue = $0 }))
                Text("Uses the tool’s base mesh. Applying keeps the tool as a separate object.").font(.caption)
            case .subdivision:
                Stepper("Viewport  \(item.segments)",value:field(\.segments),in:0...4)
                Stepper("GLB export  \(item.exportLevel)",value:field(\.exportLevel),in:0...4)
            case .solidify:
                number("Thickness", \.distance, 0.00001...1000)
                number("Offset (−1 to 1)", \.profile, -1...1)
                Toggle("Fill rim",isOn:field(\.caps))
            case .bevel:
                number("Width", \.distance, 0.00001...1000)
                number("Angle limit (°)", \.angle, 0...180)
                Stepper("Segments  \(item.segments)",value:field(\.segments),in:1...12)
                if item.segments > 1 { number("Profile", \.profile, 0.05...0.8) }
            case .mirror:
                number("Plane offset", \.distance, -1000...1000)
                Toggle("Clip at plane",isOn:field(\.clip))
                if item.clip { Toggle("Keep negative side",isOn:field(\.flipSide)) }
                Toggle("Weld center",isOn:field(\.weld))
                if item.weld { number("Tolerance", \.threshold, 0...1) }
            case .array:
                Picker("Pattern",selection:pattern) {
                    Text("Linear").tag(0)
                    Text("Radial").tag(1)
                    Text("Path").tag(2)
                }.pickerStyle(.segmented)
                Stepper("Count  \(item.count)",value:field(\.count),in:2...128)
                if item.usePath == true, item.arrayPath != nil {
                    if let source = sources.first(where: { $0.id == item.pathObjectID && $0.liveCurve == true }) {
                        Label(source.name, systemImage: "link")
                        Button("Unlink path") {
                            var changed = item
                            changed.pathObjectID = nil
                            changed.arrayPath = source.curveRecipe?.path
                            changed.arrayControls = source.curveRecipe?.spatial
                            commit(changed)
                        }
                    } else {
                        Button("Edit path in Model",action:editPath).frame(minHeight:44)
                    }
                    if sources.contains(where:{ $0.curveRecipe != nil }) {
                        Menu("Link curve") {
                            ForEach(sources) { source in
                                if let curve = source.curveRecipe {
                                    Button(source.name) {
                                        var changed = item
                                        changed.pathObjectID = source.id
                                        changed.arrayPath = curve.path
                                        changed.arrayControls = curve.spatial
                                        commit(changed)
                                    }
                                }
                            }
                        }
                    }
                    Toggle("Align axis to path",isOn:Binding(get:{ item.alignPath == true },set:{ field(\.alignPath).wrappedValue = $0 }))
                    if !sources.contains(where: { $0.id == item.pathObjectID && $0.liveCurve == true }) { number("Path scale", \.distance, 0.001...1000) }
                } else {
                number(item.radial ? "Radius" : "Spacing", \.distance, -1000...1000)
                if item.radial { number("Arc (°)", \.angle, -360...360) }
                }
            }
        }
    }
}

private struct ModifierNumber: View {
    let title: String
    let value: Float
    let range: ClosedRange<Float>
    let preview: (Float?) -> Void
    let commit: (Float) -> Void
    @State private var draft: Float?
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            NumberField(value: Binding(get: { draft ?? value }, set: { proposed in
                let n = min(range.upperBound, max(range.lowerBound, proposed))
                draft = n
                preview(n)
            }), range: range, clamp: true) {
                preview(nil)
                if let draft, draft != value { commit(draft) }
                draft = nil
            }
            .frame(width: 106)
            .onDisappear {
                if draft != nil { preview(nil); draft = nil }
            }
        }
    }
}
