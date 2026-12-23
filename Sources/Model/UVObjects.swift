import Foundation

/// Like Blender, the UV view lays out the objects selected in its hierarchy. Selecting an
/// object shows all its UVs without selecting any of them.
extension UVEditor {
    /// Objects being shown, the most recent last.
    var shownObjects: [Int] {
        let items = doc.mesh.objects
        return model.objectOrder.compactMap { id in
            model.scope?.contains(id) == true ? items.firstIndex { $0.id == id } : nil
        }
    }

    func canShow(_ i: Int) -> Bool {
        guard doc.mesh.objects.indices.contains(i) else { return false }
        let item = doc.mesh.objects[i]
        return !item.group && !item.isPath && item.selectionLocked != true && model.visible(i)
    }

    /// A hierarchy tap. A group stands for everything inside it.
    func tapObject(_ i: Int) {
        guard doc.mesh.objects.indices.contains(i) else { return }
        let hits = Set(doc.mesh.branch([i]).filter(canShow))
        let current = Set(shownObjects)
        guard !hits.isEmpty else { return }
        switch model.selectionOp {
        case .add: show(current.union(hits))
        case .subtract: show(current.subtracting(hits))
        case .toggle: show(hits.isSubset(of:current) ? current.subtracting(hits) : current.union(hits))
        }
    }

    func show(_ next: Set<Int>) {
        guard !processing, projection == nil, next != Set(shownObjects) else { return }
        let mesh = doc.mesh
        model.changingSelection {
            // UVs already selected on objects that stay are kept.
            let kept = selected
            let ids = Set(next.map { mesh.objects[$0].id })
            var order = model.objectOrder.filter(ids.contains)
            order += next.sorted().map { mesh.objects[$0].id }.filter { !order.contains($0) }
            model.scope = ids
            model.objectOrder = order
            let slots = mesh.objects.last { $0.id == order.last }.map { item in
                mesh.submeshes.filter { item.indices.contains($0.indexStart) }.map(\.materialIndex)
            } ?? []
            let slot = slots.contains(chart.material) ? chart.material : (slots.first ?? chart.material)
            if doc.materials.indices.contains(slot), doc.activeMaterial != slot { doc.activeMaterial = slot }
            reload(preferred:slot)
            select(kept)
        }
    }

    func selectUVs(_ i: Int) {
        guard canShow(i), !processing, projection == nil else { return }
        model.changingSelection {
            show(Set(shownObjects).union([i]))
            let range = doc.mesh.objects[i].indices
            choose(Set(visibleTriangles.filter { range.contains(3*$0) }.map { chart.topo.faceID[$0] }),mode:.face)
        }
    }

    /// Change the scene without losing the UV selection.
    func changeObjects(_ body: (inout SceneState) -> Void) {
        guard !processing, projection == nil else { return }
        let kept = selected
        doc.changeScene(body)
        reload()
        select(kept)
    }

    /// The texture behind the layout belongs to the object shown.
    func showOwnMaterial() {
        if doc.materials.indices.contains(chart.material), doc.activeMaterial != chart.material {
            doc.activeMaterial = chart.material
        }
    }

    func usesMaterial(_ slot: Int) -> Bool {
        chart.mesh.submeshes.contains { $0.materialIndex == slot && chart.batches?.contains($0.indexStart) == true }
    }
}

extension MeshData {
    /// Objects in the order a hierarchy lists them, leaving out what's inside collapsed ones.
    func hierarchyOrder(collapsed: Set<UUID>) -> [Int] {
        let ranked = objects.indices.sorted { (objects[$0].hierarchyRank ?? $0) < (objects[$1].hierarchyRank ?? $1) }
        let children = Dictionary(grouping:ranked) { objects[$0].parent }
        var result: [Int] = []
        func visit(_ parent: UUID?) {
            for i in children[parent] ?? [] {
                result.append(i)
                if !collapsed.contains(objects[i].id) { visit(objects[i].id) }
            }
        }
        visit(nil)
        return result
    }
}
