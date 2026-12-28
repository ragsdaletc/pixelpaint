import SwiftUI
import simd

struct UVProperties:View {
    @ObservedObject var doc:PaintDocument
    @ObservedObject var edit:UVEditor
    @Binding var open:Bool
    let paint:()->Void
    let model:()->Void
    @State private var collapsed = Set<UUID>()
    @State private var rename:UUID?
    @State private var title = ""
    private var object:Int? { edit.model.propertyObject ?? edit.shownObjects.last }
    var body:some View {
        PropertyDock("uv",tabs:[.uv,.data,.material]) {
            hierarchy.padding(.horizontal,10)
        } lower: { tab in
            switch tab {
            case .data:
                ObjectDataPanel(doc:doc,edit:edit.model,index:object,editCurve:{ i in
                    doc.curveToEdit = doc.mesh.objects[i].id
                    model()
                }).disabled(edit.processing || edit.projection != nil)
            case .material:
                MaterialProperties(doc:doc,edit:edit.model,object:object,paint:paint)
                    .disabled(edit.processing || edit.projection != nil)
            default:
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        Text("\(edit.chart.groups.count) islands · \(edit.chart.pinned.count) pinned corners").font(.caption)
                        Picker("Display",selection:$edit.inspection) {
                            ForEach(UVInspection.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }
                        Button("Select overlaps") {
                            let hits = edit.chart.overlaps(edit.uv,visible:edit.visibleTriangles)
                            edit.choose(Set(hits.map { edit.chart.topo.faceID[$0] }),mode:.face)
                        }
                        Stepper("Margin · \(edit.margin) px",value:$edit.margin,in:0...128)
                        Toggle("Equalize texel density",isOn:$edit.equalDensity)
                        HStack {
                            Button("Unwrap") { edit.layout(unwrap:true) }
                            Button("Smart unwrap") { edit.smartUnwrap() }
                            Button("Pack islands") { edit.layout(unwrap:false) }
                        }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .alert("Rename",isPresented:Binding(get:{ rename != nil },set:{ if !$0 { rename = nil } })) {
            TextField("Name",text:$title)
            Button("Cancel",role:.cancel) {}
            Button("Save") {
                let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
                if let i = doc.mesh.objects.firstIndex(where:{ $0.id == rename }), !name.isEmpty {
                    edit.changeObjects { $0.mesh.objects[i].name = name }
                }
            }
        }
    }

    private var hierarchy:some View {
        VStack(spacing:6) {
            HStack {
                Text("Objects").font(.headline)
                Spacer()
                Button("Close",systemImage:"xmark") { open = false }
                    .labelStyle(.iconOnly).frame(width:36,height:40)
            }.frame(minHeight:44)
            if doc.isolated != nil {
                Button("Exit isolation") { doc.isolated = nil }.disabled(edit.processing || edit.projection != nil)
            }
            ScrollView {
                LazyVStack(spacing:2) {
                    ForEach(doc.mesh.hierarchyOrder(collapsed:collapsed).map { doc.mesh.objects[$0] }) { item in
                        if let i = doc.mesh.objects.firstIndex(where:{ $0.id == item.id }) { row(i,item) }
                    }
                }
            }
        }
    }

    private func row(_ i:Int,_ item:SceneItem)->some View {
        let shown = edit.shownObjects
        let inside = doc.mesh.branch([i]).filter(edit.canShow)
        return HierarchyRow(item:item,depth:doc.mesh.ancestors(i).count,
                            hasChildren:doc.mesh.objects.contains { $0.parent == item.id },collapsed:collapsed.contains(item.id),
                            selected:shown.contains(i),active:shown.last == i,visible:edit.model.visible(i),
                            canSelect:!inside.isEmpty && edit.model.visible(i),canHide:doc.isolated == nil,showsActions:true,
                            collapse:{ if !collapsed.insert(item.id).inserted { collapsed.remove(item.id) } },
                            select:{ edit.tapObject(i) },focus:{ edit.model.focusObject(i) },
                            hide:{ edit.changeObjects { $0.mesh.objects[i].hidden.toggle() } }) {
            Button("Select UVs",systemImage:"checkmark.square") { edit.selectUVs(i) }.disabled(!edit.canShow(i))
            Button("Rename",systemImage:"pencil") { title = item.name; rename = item.id }
        }
    }
}

struct ObjectDataPanel:View {
    @ObservedObject var doc:PaintDocument
    @ObservedObject var edit:ModelEdit
    let index:Int?
    /// Editing a curve's points happens in the Model view.
    var editCurve:((Int)->Void)? = nil
    var body:some View {
        if let i = index, edit.canEdit(i), !doc.mesh.objects[i].group {
            ScrollView {
                let item = doc.mesh.objects[i]
                VStack(alignment:.leading,spacing:12) {
                    Text(item.name).font(.subheadline.bold())
                    if item.liveCurve == true {
                        if let curve = item.curveRecipe {
                            Text("\(curve.path.points.count) points · \(curve.path.closed ? "Cyclic" : "Open")")
                            Text(curve.lathe ? "Lathe · \(Int(curve.degrees))°" : (curve.pathOnly ? "Path" : "Bevel · \(curve.sides) sides"))
                        }
                        Button("Edit points and profile") { if let editCurve { editCurve(i) } else { edit.beginCurve(index:i) } }
                        Button(item.isPath ? "Sweep to mesh" : "Convert to mesh") { edit.convertCurve(i) }
                    } else {
                        MeshProperties(doc:doc,edit:edit,index:i,item:item).id(item.id)
                    }
                }.padding(.bottom,24)
            }.disabled(edit.busy || edit.drawing != nil)
        } else { Text("Select an object to edit its data.").foregroundStyle(.secondary) }
    }
}

private struct MeshProperties:View {
    @ObservedObject var doc:PaintDocument
    @ObservedObject var edit:ModelEdit
    let index:Int
    @State private var mapsOpen = true
    @State private var groupsOpen = true
    @State private var operation = ""
    @State private var name = ""
    @State private var row:Int?
    @State private var deleting:String?
    let item:SceneItem
    private var maps:[StoredUV] { item.otherUVs ?? [] }
    private var groups:[PointGroup] { item.vertexGroups ?? [] }
    private var trimmed:String { name.trimmingCharacters(in:.whitespacesAndNewlines) }

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            DisclosureGroup("Geometry") { statistics }
            DisclosureGroup("UV maps",isExpanded:$mapsOpen) { mapList }
            DisclosureGroup("Vertex groups",isExpanded:$groupsOpen) { groupList }
            DisclosureGroup("Normals") {
                ForEach(NormalEdit.allCases.filter { ($0 == .sharp || $0 == .soften) == (edit.mode == .edge) },id:\.self) { op in
                    Button(op.rawValue) { edit.changeNormals(op) }.frame(minHeight:38)
                }
                if edit.mode == .edge {
                    Button("Select sharp edges") { edit.selectSharpEdges() }
                }
            }.disabled(edit.mode == .vertex)
        }
        .alert(operation,isPresented:Binding(get:{!operation.isEmpty},set:{if !$0 { operation = "" }}),presenting:operation) { op in
            TextField("Name",text:$name)
            Button("Cancel",role:.cancel) {}
            Button("Save") { save(op) }.disabled(trimmed.isEmpty)
        }
        .confirmationDialog("Delete "+(deleting ?? "")+"?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }}),
                            titleVisibility:.visible,presenting:deleting) { kind in
            Button("Delete",role:.destructive) {
                if kind == "vertex group",let k = row,groups.indices.contains(k) {
                    let deleted = groups[k].name
                    update { object in
                        object.vertexGroups?.remove(at:k)
                        if var stack = object.modifiers {
                            for i in stack.indices where stack[i].groupName == deleted {
                                stack[i].enabled = false
                                stack[i].exportEnabled = false
                                stack[i].groupName = nil
                            }
                            object.modifiers = stack
                        }
                    }
                } else if let k = row,maps.indices.contains(k) {
                    update { $0.otherUVs?.remove(at:k) }
                } else if row == nil && !maps.isEmpty { activate(0,discard:true) }
            }
        }
    }

    private var statistics:some View {
        let ids = item.indices
        let topology = edit.topology
        let faces = Set(ids.compactMap { topology.faceID.indices.contains($0/3) ? topology.faceID[$0/3] : nil })
        let verts = Set(ids.compactMap { topology.points.indices.contains($0) ? topology.points[$0] : nil })
        let edges = Set(ids.compactMap { topology.sides.indices.contains($0) ? topology.sides[$0] : nil }).subtracting([-1])
        let result = doc.paintMesh.objects.first { $0.id == item.id }?.indices.count ?? ids.count
        return VStack(alignment:.leading,spacing:5) {
            Text("\(verts.count) vertices · \(edges.count) edges")
            Text("\(faces.count) faces · \(ids.count/3) triangles")
            Text("\(result/3) evaluated triangles")
            Text("\(edit.selection.count) selected · \(edit.mode.rawValue)")
        }.font(.caption).frame(maxWidth:.infinity,alignment:.leading)
    }

    private func prompt(_ op:String,_ title:String,_ k:Int? = nil) {
        name = title
        row = k
        operation = op
    }
    private func update(_ block:(inout SceneItem)->Void) {
        edit.releaseIdle()
        guard let i = doc.mesh.objects.firstIndex(where:{ $0.id == item.id }) else { return }
        edit.changeData { block(&$0.mesh.objects[i]) }
    }
    private func save(_ op:String) {
        let title = trimmed
        guard !title.isEmpty else { return }
        if op.contains("group") {
            var list = groups
            if list.contains(where: { $0.name == title }) { doc.errorMessage = "Choose a different group name."; return }
            if let k = row, list.indices.contains(k) { list[k].name = title }
            else { list.append(PointGroup(name:title)) }
            let previous = row.flatMap { groups.indices.contains($0) ? groups[$0].name : nil }
            update { object in
                object.vertexGroups = list
                if let previous, var stack = object.modifiers {
                    for i in stack.indices where stack[i].groupName == previous { stack[i].groupName = title }
                    object.modifiers = stack
                }
            }
        } else {
            var list = maps
            if title == (item.uvName ?? "UVMap") || list.contains(where: { $0.name == title }) {
                doc.errorMessage = "Choose a different UV map name."; return
            }
            if op == "Rename UV map" {
                if let k = row,list.indices.contains(k) { list[k].name = title; update { $0.otherUVs = list } }
                else { update { $0.uvName = title } }
            } else {
                var next = doc.mesh.currentUV(index)
                next.name = title
                if op == "New UV map" { next.marks = nil }
                list.append(next)
                update { $0.otherUVs = list }
            }
        }
    }

    private func activate(_ k:Int,discard:Bool = false) {
        do {
            edit.releaseIdle()
            var mesh = doc.mesh
            try mesh.activateUV(index,map:k,discardCurrent:discard)
            doc.changeScene { $0.mesh = mesh }
            if let uv = edit.uvEditor { uv.reload() }
            else {
                edit.topology = EditTopology(mesh)
                if edit.mode != .object { edit.selection = [] }
                edit.retargetIfModeling()
            }
        } catch { doc.errorMessage = "Could not switch UVs. Check the mesh and its seams." }
    }

    private var mapList:some View {
        VStack(alignment:.leading) {
            mapRow(item.uvName ?? "UVMap",nil)
            ForEach(maps.indices,id:\.self) { k in mapRow(maps[k].name,k) }
            Menu("Add UV map",systemImage:"plus") {
                Button("New from coordinates") { prompt("New UV map","UVMap \(maps.count+2)") }
                Button("Duplicate active with pins and seams") { prompt("Duplicate UV map",(item.uvName ?? "UVMap")+" copy") }
            }.frame(minHeight:40)
            Text("Tap a map to use it for painting and preview.").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func mapRow(_ title:String,_ k:Int?)->some View {
        HStack {
            Button { if let k { activate(k) } } label: {
                Label(title,systemImage:k == nil ? "checkmark.circle.fill" : "circle")
                    .frame(maxWidth:.infinity,minHeight:42,alignment:.leading)
            }
            Menu {
                Button("Rename") { prompt("Rename UV map",title,k) }
                Button("Delete",role:.destructive) { row = k; deleting = "UV map" }.disabled(maps.isEmpty)
            } label: { Image(systemName:"ellipsis").frame(width:44,height:44) }
        }
    }

    private var groupList:some View {
        VStack(alignment:.leading) {
            ForEach(groups.indices,id:\.self) { k in
                HStack {
                    Text(groups[k].name).lineLimit(1)
                    Spacer()
                    Menu {
                        Button("Assign vertices") { changeGroup(k,remove:false) }.disabled(edit.mode != .vertex || edit.selection.isEmpty)
                        Button("Remove vertices") { changeGroup(k,remove:true) }.disabled(edit.mode != .vertex || edit.selection.isEmpty)
                        Button("Select") { edit.groupSelection(index,group:groups[k],remove:false) }
                        Button("Deselect") { edit.groupSelection(index,group:groups[k],remove:true) }
                        Button("Rename") { prompt("Rename vertex group",groups[k].name,k) }
                        if groups[k].material == nil {
                            Button("Delete",role:.destructive) { row = k; deleting = "vertex group" }
                        } else {
                            Text("Delete this slot in Materials")
                        }
                    } label: { Image(systemName:"ellipsis").frame(width:44,height:44) }
                }
            }
            Button("New vertex group",systemImage:"plus") { prompt("New vertex group","Group \(groups.count+1)") }
                .frame(minHeight:40)
        }
    }
    private func changeGroup(_ k:Int,remove:Bool) {
        let hits = Set(item.indices.filter { edit.selection.contains(edit.topology.points[$0]) }.map { $0-item.indices.lowerBound })
        var list = groups
        if remove { list[k].corners.subtract(hits) } else { list[k].corners.formUnion(hits) }
        if list[k].material != nil {
            edit.changeData { $0.mesh.updateSlot(index,list[k]) }
        } else { update { $0.vertexGroups = list } }
    }
}

extension ModelEdit {
    func retargetIfModeling() { if uvEditor == nil { retarget() } }

    /// Changes that leave the faces alone keep what's selected, in the Model and UV views.
    func changeData(_ body:(inout SceneState)->Void) {
        if let uvEditor { uvEditor.changeObjects(body); return }
        releaseIdle()
        doc.changeScene(body)
        topology = EditTopology(doc.mesh)
        retargetIfModeling()
    }

    func changeNormals(_ operation:NormalEdit) {
        guard let uv = uvEditor else { performMesh { try shade(operation) }; return }
        guard !uv.processing, uv.projection == nil else { return }
        let kept = uv.selected
        performMesh { try shade(operation) }
        uv.reload()
        uv.select(kept)
    }

    func selectSharpEdges() {
        guard let uv = uvEditor else { selectUsing(.sharp); return }
        var marked = Set<Int>()
        for item in doc.mesh.objects {
            for i in item.sharpSides ?? [] where i >= 0 && i < item.indices.count {
                marked.insert(topology.sides[item.indices.lowerBound+i])
            }
        }
        uv.choose(marked.subtracting([-1]),mode:.edge)
    }
}

struct ObjectDimensions:View {
    @ObservedObject var edit:ModelEdit
    @ObservedObject var doc:PaintDocument
    let index:Int
    @State private var linked = false
    @State private var unit:Float = 1
    @State private var pending:[Int:Float] = [:]

    let objectID:UUID
    private var dimensions:SIMD3<Float> {
        guard doc.mesh.objects.indices.contains(index), doc.mesh.objects[index].id == objectID else { return .zero }
        let item = doc.mesh.objects[index]
        let rotation = item.rotation.inverse
        var lo = SIMD3<Float>(repeating:.infinity), hi = -lo
        for vertex in doc.mesh.vertices[item.vertices] {
            let p = rotation.act(vertex.position)
            lo = simd_min(lo,p)
            hi = simd_max(hi,p)
        }
        let size = hi-lo
        return SIMD3(size.x,size.z,size.y)*unit
    }
    var body:some View {
        DisclosureGroup("Dimensions") {
            let d = dimensions
            Picker("Units",selection:$unit) {
                Text("m").tag(Float(1))
                Text("cm").tag(Float(100))
                Text("mm").tag(Float(1000))
            }.pickerStyle(.segmented)
            Toggle("Link proportions",isOn:$linked)
            ForEach(0..<3,id:\.self) { axis in
                HStack {
                    Text(["Width","Depth","Height"][axis])
                    Spacer()
                    NumberField(value:Binding(get:{ pending[axis] ?? d[axis] },set:{ pending[axis] = $0 }),
                                range:0.00001...1000000,clamp:true) {
                        guard doc.mesh.objects.indices.contains(index), doc.mesh.objects[index].id == objectID, let value = pending.removeValue(forKey:axis), d[axis] > 0 else { return }
                        let scale = edit.objectDetails(index).scale[axis]*value/d[axis]
                        edit.setDetail(doc.mesh.objects[index].id,.scale,axis:axis,value:scale,uniform:linked)
                    }.frame(width:132).disabled(d[axis] <= 0)
                }
            }
        }
    }
}
