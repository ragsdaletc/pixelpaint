import Foundation

// Object-local triangle corners survive scene reordering and UV vertex splits.
struct ComponentMemory: Codable, Equatable {
    let mode: String
    let count: Int
    let corners: [Int]
}

struct SelectionSession {
    var objects = [UUID]()
    var scope: Set<UUID>?
    var memory = [UUID:ComponentMemory]()
    var operation = SelectionOp.replace
}

extension ModelEdit {
    func canEdit(_ i:Int) -> Bool {
        guard doc.mesh.objects.indices.contains(i) else { return false }
        guard mode != .object, let scope else { return true }
        return scope.contains(doc.mesh.objects[i].id)
    }

    var editableIDs: Set<UUID> {
        Set(selectionOrder.compactMap { i -> UUID? in
            guard doc.mesh.objects.indices.contains(i), visible(i) else { return nil }
            let item = doc.mesh.objects[i]
            return item.group || item.liveCurve == true || item.selectionLocked == true ? nil : item.id
        })
    }

    func rememberComponents() {
        guard mode != .object, let scope, topology.points.count == doc.mesh.indices.count else { return }
        for item in doc.mesh.objects where scope.contains(item.id) {
            var seen = Set<Int>()
            let corners = item.indices.compactMap { i -> Int? in
                let id = component(i,mode)
                return selection.contains(id) && seen.insert(id).inserted ? i-item.indices.lowerBound : nil
            }
            doc.session.memory[item.id] = ComponentMemory(mode:mode.rawValue,count:item.indices.count,corners:corners)
        }
    }

    /// Triangle corners of what's selected. They mean the same thing in a mesh with the same faces.
    var selectedCorners: [Int] {
        guard mode != .object, !selection.isEmpty, topology.points.count == doc.mesh.indices.count else { return [] }
        return doc.mesh.indices.indices.filter { selection.contains(component($0,mode)) }
    }

    func component(_ i:Int,_ type:MeshMode) -> Int {
        switch type {
        case .vertex: return topology.points[i]
        case .edge: return topology.sides[i]
        case .face: return topology.faceID[i/3]
        case .object: return -1
        }
    }

    func saveWorkspace() {
        doc.session.operation = selectionOp
        if uvEditor == nil {
            doc.session.objects = mode == .object ? objectIDs : objectOrder
            doc.session.scope = mode == .object ? nil : scope
        } else if let uvEditor, let scope, scope != uvEditor.openedWith {
            // Objects picked in the UV view are the selection everywhere else too.
            doc.session.objects = objectOrder
            if doc.session.scope != nil {
                let meshes = scope.filter { id in doc.mesh.objects.contains { $0.id == id && $0.liveCurve != true } }
                doc.session.scope = meshes.isEmpty ? nil : meshes
            }
        }
        rememberComponents()
    }

    private var objectIDs:[UUID] {
        selectionOrder.compactMap { doc.mesh.objects.indices.contains($0) ? doc.mesh.objects[$0].id : nil }
    }

    func loadComponents() {
        let items = doc.mesh.objects
        let active = objectOrder.last { scope?.contains($0) == true }
        let type = active.flatMap { doc.session.memory[$0] }.flatMap { MeshMode(rawValue:$0.mode) } ?? .vertex
        mode = type == .object ? .vertex : type
        var result = Set<Int>()
        for (index,item) in items.enumerated() where scope?.contains(item.id) == true {
            guard visible(index), let saved = doc.session.memory[item.id], saved.count == item.indices.count,
                  let source = MeshMode(rawValue:saved.mode), source != .object else { continue }
            let ids = Set(saved.corners.compactMap { local -> Int? in
                guard (0..<saved.count).contains(local) else { return nil }
                let id = component(item.indices.lowerBound+local,source)
                return id >= 0 ? id : nil
            })
            result.formUnion(converted(ids,from:source,to:mode,corners:item.indices))
        }
        selection = result
        retainVisibleSelection()
    }

    func toggleVisibility(_ index:Int) {
        guard !busy, doc.mesh.objects.indices.contains(index) else { return }
        releaseIdle()
        doc.changeScene { $0.mesh.objects[index].hidden.toggle() }
        let items = doc.mesh.objects
        if mode == .object { selection = selection.filter { visible($0) } }
        else {
            var kept = selection
            for (i,item) in items.enumerated() where !visible(i) && canEdit(i) {
                for corner in item.indices { kept.remove(component(corner,mode)) }
            }
            selection = kept
        }
    }

    func switchEditing() {
        guard !busy, drawing == nil else { return }
        changingSelection {
            releaseIdle()
            armed = false
            knife = false
            if mode == .object {
                let ids = editableIDs
                guard !ids.isEmpty else { return }
                objectOrder = objectIDs
                scope = ids
                selection = []
                loadComponents()
            } else {
                rememberComponents()
                mode = .object
                scope = nil
                restoreObjects(objectOrder)
                objectOrder = []
            }
        }
    }

    private func converted(_ ids:Set<Int>,from:MeshMode,to:MeshMode,corners:Range<Int>) -> Set<Int> {
        guard from != to, !ids.isEmpty else { return ids }
        return topology.convert(ids,from:from,to:to,corners:corners,vertices:topology.points)
    }

    func changeComponents(_ type:MeshMode) {
        guard type != .object, mode != .object, type != mode, !busy else { return }
        changingSelection {
            releaseIdle()
            knife = false
            let next = converted(selection,from:mode,to:type,corners:doc.mesh.indices.indices)
            mode = type
            selection = next
        }
    }
}

extension MeshData {
    /// Whether the faces are the same ones in the same places, however their vertices are stored.
    func sameFaces(as other: MeshData) -> Bool {
        guard indices.count == other.indices.count, quads == other.quads,
              objects.map(\.id) == other.objects.map(\.id) else { return false }
        if indices == other.indices { return true }
        return indices.indices.allSatisfy {
            vertices[Int(indices[$0])].position == other.vertices[Int(other.indices[$0])].position
        }
    }
}

extension EditTopology {
    func convert<C:Sequence>(_ ids:Set<Int>,from:MeshMode,to:MeshMode,corners:C,vertices:[Int]) -> Set<Int> where C.Element == Int {
        var result = Set<Int>()
        for i in corners {
            let f = faceID[i/3], edge = sides[i], a = vertices[i], b = vertices[Self.next(i)]
            if to == .face {
                if i != 3*f { continue }
                if boundary(f).allSatisfy({ ids.contains(from == .edge ? sides[$0] : vertices[$0]) }) { result.insert(f) }
            } else if to == .edge, edge >= 0 {
                if from == .face ? ids.contains(f) : (ids.contains(a) && ids.contains(b)) { result.insert(edge) }
            } else if to == .vertex {
                if from == .face && ids.contains(f) { result.insert(a) }
                if from == .edge && ids.contains(edge) { result.insert(a); result.insert(b) }
            }
        }
        return result
    }
}

extension UVEditor {
    func changeComponents(_ type:UVSelection) {
        guard type != mode else { return }
        let target:MeshMode = type == .vertex ? .vertex : type == .edge ? .edge : .face
        let source = mode == .island ? model.selection : selected
        var next = model.mode == target ? source : chart.topo.convert(source,from:model.mode,to:target,corners:visibleCorners,vertices:chart.vertex)
        if type == .island {
            next = Set(visibleTriangles.compactMap { next.contains(chart.topo.faceID[$0]) ? chart.island[$0] : nil })
        }
        choose(next,mode:type)
    }
}

extension ModelEdit {
    /// Undo or redo, the way whatever is open needs it: a curve being drawn has its own steps, a
    /// surface tool stays open, and a placed UV projection is cancelled first.
    func history(redo: Bool) {
        if drawing != nil { curveHistory(redo); return }
        if surfaceTool != nil { surfaceHistory(redo: redo); return }
        if let uvEditor {
            guard !uvEditor.processing, uvEditor.projection != nil || (redo ? doc.canRedo : doc.canUndo) else { return }
            uvEditor.history(redo)
            return
        }
        modelHistory(redo)
    }
}

extension PaintDocument {
    func history(redo: Bool, in workspace: WorkspaceMode) {
        guard !isLoading, !strokeInProgress, editingNodeLayer == nil else { return }
        if workspace != .paint, let editor = currentEditor { editor.history(redo: redo) }
        else if redo { performRedo() } else { performUndo() }
    }
}
