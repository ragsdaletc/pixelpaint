import SwiftUI

struct MaterialProperties:View {
    @ObservedObject var doc:PaintDocument
    var edit:ModelEdit? = nil
    var object:Int? = nil
    var paint:(()->Void)? = nil
    @State private var setup = false
    @State private var action = ""
    @State private var title = ""
    @State private var target:UUID?
    @State private var replacing:Int?
    @State private var expanded = true
    @State private var visibility = false
    @State private var base = false

    private var slot:Int { doc.activeMaterial }
    private var users:[Int] { doc.mesh.materialUsers(slot) }
    private var owner:Int? {
        guard let i = object, doc.mesh.objects.indices.contains(i), !doc.mesh.objects[i].group else { return nil }
        return i
    }

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                MaterialSelector(doc:doc).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
                HStack {
                    Text("\(users.count) objects").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu("Manage",systemImage:"ellipsis.circle") { management }
                }.frame(minHeight:36)
                if let i = owner {
                    DisclosureGroup("Slots · "+doc.mesh.objects[i].name,isExpanded:$expanded) { slots(i) }
                }
                if let edit, edit.mode == .face {
                    faceActions(edit)
                }
                Divider()
                DisclosureGroup("Visibility",isExpanded:$visibility) {
                    ForEach(doc.materials.indices,id:\.self) { i in
                        Toggle(doc.materials[i].name,isOn:Binding(get:{ !doc.hiddenMaterials.contains(i) },
                             set:{ doc.setMaterialHidden(i,!$0) }))
                    }
                    HStack {
                        Button("Isolate current") { doc.isolateActiveMaterial() }
                        Spacer()
                        Button("Show all") { doc.showAllMaterials() }
                    }.frame(minHeight:44)
                }
                DisclosureGroup("Base material",isExpanded:$base) { BaseSettings(doc:doc).padding(.top,6) }
                Button { setup = true } label: {
                    let m = doc.activeMaterialObject
                    Label("Texture setup · \(m.width) × \(m.height)",systemImage:"square.resize")
                }.frame(minHeight:44)
                if let paint {
                    Button("Edit in Paint",action:paint).buttonStyle(.borderedProminent)
                        .disabled(doc.mesh.indices.isEmpty)
                }
            }.padding(.bottom,24)
        }
        .sheet(isPresented:$setup) { TextureSetupSheet(doc:doc) }
        .alert(action,isPresented:Binding(get:{ !action.isEmpty },set:{ if !$0 { action = "" } }),presenting:action) { operation in
            TextField("Material name",text:$title)
            Button("Cancel",role:.cancel) {}
            Button("Save") { save(operation) }.disabled(trimmed.isEmpty)
        }
        .confirmationDialog("Delete this material?",isPresented:Binding(get:{replacing != nil},set:{ if !$0 { replacing = nil } }),
                            titleVisibility:.visible,presenting:replacing) { replacement in
            Button("Delete and replace with "+doc.materials[replacement].name,role:.destructive) {
                let old = slot
                change { $0.removeMaterial(old,replacingWith:replacement) }
            }
            Button("Cancel",role:.cancel) {}
        } message: { _ in Text("All faces using this material will switch to the replacement. Undo restores the original material and layers.") }
    }

    private var trimmed:String { title.trimmingCharacters(in:.whitespacesAndNewlines) }
    private func prompt(_ operation:String, _ initial:String, owner:Int? = nil) {
        target = owner.flatMap { doc.mesh.objects.indices.contains($0) ? doc.mesh.objects[$0].id : nil }
        title = initial
        action = operation
    }

    @ViewBuilder private var management:some View {
        Button("New Material") { prompt("New Material","Material \(doc.materials.count+1)") }
        Button("Rename Material") { prompt("Rename Material",doc.activeMaterialObject.name) }
        Button("Duplicate Material") { prompt("Duplicate Material",doc.activeMaterialObject.name+" copy") }
        Menu("Make Single User") {
            ForEach(users.map { doc.mesh.objects[$0] }) { item in
                Button(item.name) {
                    if let i = doc.mesh.objects.firstIndex(where:{ $0.id == item.id }) {
                        prompt("Make Single User",doc.activeMaterialObject.name+" · "+item.name,owner:i)
                    }
                }
            }
        }.disabled(users.count < 2)
        Menu("Delete Material · replace with") {
            ForEach(doc.materials.indices.filter { $0 != slot },id:\.self) { i in
                Button(doc.materials[i].name,role:.destructive) { replacing = i }
            }
        }.disabled(doc.materials.count < 2)
    }

    private func change(_ operation:(inout SceneState)->Void) {
        edit?.releaseIdle()
        doc.changeScene(operation)
        if let edit {
            edit.topology = EditTopology(doc.mesh)
            edit.retargetIfModeling()
            edit.uvEditor?.reload()
        }
    }

    private func save(_ operation:String) {
        let old = slot, name = trimmed
        guard !name.isEmpty else { return }
        if doc.materials.indices.contains(where:{ ($0 != old || operation != "Rename Material") &&
            doc.materials[$0].name.caseInsensitiveCompare(name) == .orderedSame }) {
            doc.errorMessage = "That material name is already in use."
            return
        }
        change { state in
            switch operation {
            case "Rename Material":
                state.mesh.materialNames = state.materials.map(\.name)
                state.mesh.materialNames[old] = name
            case "Make Single User":
                if let i = state.mesh.objects.firstIndex(where:{ $0.id == target }) { state.detachMaterial(i,name:name) }
            default:
                state.createMaterial(name,copying:operation == "Duplicate Material" ? old : nil)
                if let i = owner {
                    let attached = state.mesh.slots(i)+[state.active]
                    state.mesh.objects[i].materialSlots = attached
                }
            }
        }
    }

    @ViewBuilder private func slots(_ i:Int) -> some View {
        let item = doc.mesh.objects[i]
        let slots = doc.mesh.slots(i).filter { doc.materials.indices.contains($0) }
        VStack(alignment:.leading,spacing:2) {
            if doc.mesh.submeshes.contains(where: { item.indices.contains($0.indexStart) && $0.materialIndex == Submesh.unassigned }) {
                Label(slots.isEmpty ? "No material assigned" : "Unassigned faces",systemImage:"cube").foregroundStyle(.secondary)
            }
            ForEach(slots,id:\.self) { s in
                HStack {
                    Button { doc.activeMaterial = s } label: {
                        Label(doc.materials[s].name,systemImage:s == slot ? "checkmark.circle.fill" : "circle")
                            .lineLimit(1).frame(maxWidth:.infinity,minHeight:40,alignment:.leading)
                    }
                    Menu {
                        Button("Move up") { move(i,slots,s,-1) }.disabled(slots.first == s)
                        Button("Move down") { move(i,slots,s,1) }.disabled(slots.last == s)
                        Button("Remove unused slot") {
                            change { $0.mesh.objects[i].materialSlots = slots.filter { $0 != s } }
                        }.disabled(doc.mesh.submeshes.contains { item.indices.contains($0.indexStart) && $0.materialIndex == s } || item.curveMaterial == s)
                    } label: { Image(systemName:"ellipsis").frame(width:44,height:44) }
                }
            }
            if !slots.contains(slot) {
                Button("Add active material slot",systemImage:"plus") {
                    change { $0.mesh.objects[i].materialSlots = slots+[slot] }
                }.frame(minHeight:40)
            }
            if edit?.mode == .object || edit == nil {
                Button("Assign to whole object") {
                    change { state in
                        state.assign(i,slot:slot)
                        if state.mesh.objects[i].liveCurve == true { state.mesh.objects[i].curveMaterial = slot }
                    }
                }.buttonStyle(.bordered)
            }
        }
    }

    private func move(_ index:Int,_ slots:[Int],_ value:Int,_ offset:Int) {
        guard let k = slots.firstIndex(of:value), slots.indices.contains(k+offset) else { return }
        var list = slots
        list.swapAt(k,k+offset)
        change { $0.mesh.objects[index].materialSlots = list }
    }

    private func faceActions(_ edit:ModelEdit)->some View {
        HStack {
            Button("Assign") {
                let faces = edit.selection
                change { $0.assignFaces(faces,topology:edit.topology,slot:slot) }
            }.disabled(edit.selection.isEmpty)
            Button("Select") { edit.selectMaterialFaces(slot,remove:false) }
            Button("Deselect") { edit.selectMaterialFaces(slot,remove:true) }
        }.buttonStyle(.bordered).controlSize(.small)
    }
}
