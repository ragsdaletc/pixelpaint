import SwiftUI

struct MaterialProperties:View {
    @Bindable var doc: PaintDocument
    var edit:ModelEdit? = nil
    var object:Int? = nil
    var paint:(()->Void)? = nil
    /// Only the button that names the material and lists the others, for above the layers.
    var pickerOnly = false
    @State private var setup = false
    @State private var action = ""
    @State private var title = ""
    @State private var selected:String?
    @State private var source = 0
    @State private var picker = false
    @State private var base = false
    @State private var deleting = false
    @State private var replacing:Int?

    private var owner:Int? {
        guard let i = object, doc.mesh.objects.indices.contains(i), !doc.mesh.objects[i].group else { return nil }
        return i
    }
    private var trimmed:String { title.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var slots:[PointGroup] { owner.map { doc.mesh.objectSlots($0) } ?? [] }
    private var current:PointGroup? {
        let list = slots
        return list.first(where:{ $0.name == selected }) ?? list.first
    }
    private var bound:Int? {
        if object == nil && edit == nil { return doc.activeMaterial }
        guard let m = current?.material,doc.materials.indices.contains(m) else { return nil }
        return m
    }

    private var painting:Bool { object == nil && edit == nil }

    var body:some View {
        let _ = doc.changes
        Group {
            if pickerOnly { chooser(bound) } else { settings }
        }
        .onChange(of:bound,initial:true) { _,m in
            if let m, doc.activeMaterial != m { doc.activeMaterial = m }
        }
        .sheet(isPresented:$setup) { TextureSetupSheet(doc:doc) }
        .alert(action,isPresented:Binding(get:{ !action.isEmpty },set:{ if !$0 { action = "" } }),presenting:action) { op in
            TextField("Name",text:$title)
            Button("Cancel",role:.cancel) {}
            Button("Save") { save(op) }.disabled(trimmed.isEmpty)
        }
        .confirmationDialog("Delete slot and return its faces to the default material?",isPresented:$deleting,titleVisibility:.visible) {
            Button("Delete slot",role:.destructive) {
                if let i = owner,let slot = current {
                    change { $0.mesh.deleteSlot(i,slot.name) }
                    selected = nil
                }
            }
            Button("Cancel",role:.cancel) {}
        }
        .confirmationDialog("Replace this material across the project?",isPresented:Binding(get:{replacing != nil},set:{ if !$0 { replacing = nil } }),
                            titleVisibility:.visible,presenting:replacing) { replacement in
            Button("Delete and replace with "+doc.materials[replacement].name,role:.destructive) {
                change { $0.removeMaterial(source,replacingWith:replacement) }
            }
            Button("Cancel",role:.cancel) {}
        }
    }

    private var settings:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:8) {
                if let i = owner {
                    slotList(i,slots)
                } else if edit != nil {
                    Text("Select an object to edit its material slots.").foregroundStyle(Theme.dim)
                }
                if painting {
                    Text(materialName(bound)).font(.section).lineLimit(1)
                    let count = doc.mesh.materialUsers(doc.activeMaterial).count
                    Text(count == 1 ? "Used by 1 object" : "Used by \(count) objects").font(.note).foregroundStyle(Theme.dim)
                    setupButton
                    ShaderSettings(doc:doc,material:doc.activeMaterialObject)
                } else if current != nil {
                    Text("Material").font(.section)
                    chooser(bound)
                    if let m = bound, m == doc.activeMaterial {
                        DisclosureGroup("Base material",isExpanded:$base) { BaseSettings(doc:doc).padding(.top,6) }
                        setupButton
                        ShaderSettings(doc:doc,material:doc.activeMaterialObject)
                        if let paint {
                            Button("Edit in Paint") {
                                if let i = owner { doc.paintObject = doc.mesh.objects[i].id }
                                paint()
                            }.buttonStyle(.main)
                                .disabled(doc.mesh.indices.isEmpty)
                        }
                    }
                }
            }.padding(.bottom,24)
        }
    }

    private var setupButton:some View {
        Button("Texture setup · \(doc.activeMaterialObject.width) × \(doc.activeMaterialObject.height)",icon:"scale") { setup = true }
            .buttonStyle(.panel)
    }

    private func change(_ operation:(inout SceneState)->Void) {
        if let edit { edit.changeData(operation) } else { doc.changeScene(operation) }
    }

    @ViewBuilder private func slotList(_ i:Int,_ list:[PointGroup])->some View {
        let item = doc.mesh.objects[i]
        let mates = doc.mesh.slotPartners(i)
        let slot = list.first(where:{ $0.name == selected }) ?? list.first
        HStack {
            Text(item.name).font(.section).lineLimit(1)
            Text("Slots").font(.note).foregroundStyle(Theme.dim)
            Spacer()
            Button { addSlot(i,list) } label: { Icon("plus").frame(width:44,height:44) }
                .accessibilityLabel("Add material slot")
        }
        if list.isEmpty { Text("No slots. Tap + to create one.").font(.item).foregroundStyle(Theme.dim) }
        ForEach(list,id:\.name) { group in
            let active = group.name == slot?.name
            HStack(spacing:0) {
                Button {
                    selected = group.name
                    if let m = group.material,doc.materials.indices.contains(m) { doc.activeMaterial = m }
                } label: {
                    VStack(alignment:.leading,spacing:2) {
                        Text(group.name).lineLimit(1)
                        let count = group.faceCount(mates)
                        Text(materialName(group.material)+" · \(count) faces").font(.note).foregroundStyle(Theme.dim).lineLimit(1)
                    }.frame(maxWidth:.infinity,minHeight:48,alignment:.leading).padding(.leading,8).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if active {
                    Button { prompt("Rename slot",group.name) } label: { Icon("pencil").frame(width:44,height:44) }
                        .accessibilityLabel("Rename slot")
                }
            }.background(active ? Theme.selected : Color.clear,in:Stepped(.small))
        }
        if let slot {
            if let edit, edit.mode != .object {
                HStack(spacing:5) {
                    Button("Select") { edit.selectSlot(i,slot) }
                    Button("Add") { membership(i,slot,remove:false) }.disabled(edit.selection.isEmpty)
                    Button("Remove") { membership(i,slot,remove:true) }.disabled(edit.selection.isEmpty)
                }.buttonStyle(.panel).controlSize(.small)
            }
            HStack {
                if edit?.mode == .object || edit == nil || edit?.uvEditor != nil {
                    Button("Assign whole object") { membership(i,slot,remove:false,whole:true) }.buttonStyle(.panel)
                } else if let edit {
                    let count = Set(slot.corners.compactMap { c -> Int? in
                        let k = item.indices.lowerBound+c
                        return item.indices.contains(k) && edit.topology.points.indices.contains(k) ? edit.topology.points[k] : nil
                    }).count
                    Text("\(count) vertices").font(.note).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button(role:.destructive) { deleting = true } label: { Icon("trash").frame(width:44,height:44) }
                    .accessibilityLabel("Delete slot")
            }
            Divider()
        }
    }

    private func addSlot(_ i:Int,_ list:[PointGroup]) {
        let item = doc.mesh.objects[i]
        let used = Set(((item.vertexGroups ?? [])+list).map(\.name))
        var n = list.count+1
        while used.contains("Slot \(n)") { n += 1 }
        let corners:Set<Int>
        if let edit,edit.mode != .object { corners = edit.materialCorners(i) }
        else { corners = list.isEmpty ? Set(0..<item.indices.count) : [] }
        let group = PointGroup(name:"Slot \(n)",corners:corners,material:Submesh.unassigned)
        change { $0.mesh.updateSlot(i,group) }
        selected = group.name
    }

    private func membership(_ i:Int,_ group:PointGroup,remove:Bool,whole:Bool = false) {
        let corners = whole ? Set(0..<doc.mesh.objects[i].indices.count) : (edit?.materialCorners(i) ?? [])
        var next = group
        if remove { next.corners.subtract(corners) } else { next.corners.formUnion(corners) }
        guard next != group else { return }
        change { $0.mesh.updateSlot(i,next) }
    }

    private func materialName(_ m:Int?)->String {
        guard let m,doc.materials.indices.contains(m) else { return "Unassigned" }
        return doc.materials[m].name
    }

    private func chooser(_ chosen:Int?)->some View {
        Button { picker = true } label: {
            HStack {
                Icon("ball")
                Text(materialName(chosen)).lineLimit(1)
                Spacer()
                if !painting, let m = chosen {
                    let count = doc.mesh.materialUsers(m).count
                    if count > 1 { Text("\(count) objects").font(.note).foregroundStyle(Theme.dim) }
                }
                Icon("down",size:16).foregroundStyle(Theme.dim)
            }.foregroundStyle(Theme.ink).padding(.horizontal,8).frame(minHeight:44).wellStyle().contentShape(Rectangle())
        }.popover(isPresented:$picker) { library.popoverStyle() }
            .accessibilityLabel("Material").accessibilityValue(materialName(chosen))
    }

    private var library:some View {
        VStack(alignment:.leading,spacing:3) {
            Button("New material",icon:"plus") { prompt("New material","Material \(doc.materials.count+1)") }.frame(height:44)
            if owner != nil { Button("Unassigned") { assign(Submesh.unassigned) }.frame(height:44) }
            Divider()
            Text("Project materials").font(.section)
            ScrollView {
                ForEach(doc.materials.indices,id:\.self) { m in
                    HStack {
                        Button { assign(m) } label: {
                            Text(doc.materials[m].name).lineLimit(1).padding(.leading,8)
                                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Menu {
                            Button("Rename") { prompt("Rename material",materialName(m),m) }
                            Button("Duplicate") { prompt("Duplicate material",materialName(m)+" copy",m) }
                            if bound == m,let i = owner, doc.mesh.materialUsers(m).count > 1 ||
                                slots.filter({ $0.material == m }).count > 1 {
                                Button("Make single user") { prompt("Make single user",materialName(m)+" · "+doc.mesh.objects[i].name,m) }
                            }
                            Menu("Delete & replace…") {
                                ForEach(doc.materials.indices.filter { $0 != m },id:\.self) { replacement in
                                    Button(materialName(replacement),role:.destructive) {
                                        picker = false
                                        source = m
                                        replacing = replacement
                                    }
                                }
                            }.disabled(doc.materials.count < 2)
                        } label: { Icon("more").frame(width:44,height:44) }
                    }.background(bound == m ? Theme.selected : Color.clear,in:Stepped(.small))
                }
            }.frame(height:min(320,CGFloat(doc.materials.count)*54))
        }.font(.item).padding().frame(width:290)
    }

    private func assign(_ m:Int) {
        picker = false
        guard let i = owner,var group = current else {
            if doc.materials.indices.contains(m) {
                if painting { doc.paintObject = nil }
                doc.activeMaterial = m
            }
            return
        }
        group.material = m
        change { state in
            state.mesh.updateSlot(i,group)
            if state.materials.indices.contains(m) { state.active = m }
        }
    }

    private func prompt(_ op:String,_ initial:String,_ m:Int = 0) {
        picker = false
        source = m
        title = initial
        action = op
    }

    private func save(_ op:String) {
        let name = trimmed
        guard !name.isEmpty else { return }
        if op == "Rename slot",let i = owner,var group = current {
            let old = group.name
            guard old != name else { return }
            if ((doc.mesh.objects[i].vertexGroups ?? [])+slots).contains(where:{ $0.name == name }) {
                doc.errorMessage = "That group name is already in use."
                return
            }
            group.name = name
            change { $0.mesh.updateSlot(i,group,replacing:old) }
            selected = name
            return
        }
        if doc.materials.indices.contains(where:{ ($0 != source || op != "Rename material") &&
            doc.materials[$0].name.caseInsensitiveCompare(name) == .orderedSame }) {
            doc.errorMessage = "That material name is already in use."
            return
        }
        let slot = current
        change { state in
            if op == "Rename material" {
                state.mesh.materialNames = state.materials.map(\.name)
                state.mesh.materialNames[source] = name
            } else {
                state.createMaterial(name,copying:op == "New material" ? nil : source)
                if let i = owner,var group = slot {
                    group.material = state.active
                    state.mesh.updateSlot(i,group)
                }
            }
        }
    }
}
