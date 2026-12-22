import Foundation
import simd

// Local corners survive object reordering and render vertex splits at UV seams.
struct StoredUV: Codable, Equatable {
    var name: String
    var coordinates: [UVPoint]
    var marks: UVMarks?
}

struct PointGroup: Codable, Equatable {
    var name: String
    var corners: Set<Int> = []
}

extension PaintMaterial {
    func independentCopy(_ title: String) -> PaintMaterial {
        let copy = PaintMaterial(name:title,width:width,height:height)
        var ids = [UUID:UUID]()
        func register(_ src:LayerNode, _ dst:inout LayerNode) {
            ids[src.id] = dst.id
            dst.locked = src.locked
            dst.sources = src.sources.mapValues { $0.copy() }
            for i in src.children.indices { register(src.children[i], &dst.children[i]) }
        }
        func relink(_ layer:inout LayerNode) {
            layer.nodeGraph = layer.nodeGraph?.remappingLayers(ids)
            for i in layer.children.indices { relink(&layer.children[i]) }
        }
        copy.layers = layers.map { $0.duplicated(nameSuffix:"") }
        for i in layers.indices { register(layers[i], &copy.layers[i]) }
        for i in layers.indices { relink(&copy.layers[i]) }
        copy.activeLayerID = activeLayerID.flatMap { ids[$0] }
        copy.baseSelected = baseSelected
        copy.fill = fill
        copy.normalStrength = normalStrength
        copy.emissiveStrength = emissiveStrength
        copy.layerCounter = layerCounter
        copy.groupCounter = groupCounter
        copy.editingMask = editingMask
        return copy
    }
}

extension MeshData {
    func slots(_ index:Int) -> [Int] {
        let item = objects[index]
        var result = item.materialSlots ?? []
        for sub in submeshes where item.indices.contains(sub.indexStart) && !result.contains(sub.materialIndex) {
            result.append(sub.materialIndex)
        }
        if let slot = item.curveMaterial, !result.contains(slot) { result.append(slot) }
        return result
    }

    func materialUsers(_ index:Int) -> [Int] {
        objects.indices.filter { slots($0).contains(index) }
    }

    func currentUV(_ i:Int) -> StoredUV {
        let item = objects[i]
        return StoredUV(name:item.uvName ?? "UVMap",coordinates:item.indices.map { vertices[Int(indices[$0])].uv },marks:item.uvMarks)
    }

    mutating func activateUV(_ i:Int, map:Int, discardCurrent:Bool = false) throws {
        let item = objects[i]
        var maps = item.otherUVs ?? []
        guard maps.indices.contains(map), maps[map].coordinates.count == item.indices.count else {
            throw ModelingError.invalid("UV map no longer matches this mesh.")
        }
        let next = maps[map]
        if discardCurrent { maps.remove(at:map) } else { maps[map] = currentUV(i) }
        var values = indices.map { vertices[Int($0)].uv }
        values.replaceSubrange(item.indices, with:next.coordinates)
        // Rebuild all active material ranges using UVChart's seam-safe vertex splitting.
        for slot in Set(submeshes.filter { item.indices.contains($0.indexStart) }.map(\.materialIndex)) {
            let chart = UVChart(self,material:slot,topo:EditTopology(self))
            self = try chart.updating(values,seams:chart.markedEdges,pins:chart.pinned)
        }
        objects[i].otherUVs = maps
        objects[i].uvName = next.name
        objects[i].uvMarks = next.marks
    }
}

extension SceneState {
    mutating func createMaterial(_ title:String, copying:Int? = nil) {
        let base = materials[active]
        let m = copying.map { materials[$0].independentCopy(title) } ??
            PaintMaterial(name:title,width:base.width,height:base.height)
        active = materials.count
        materials.append(m)
        mesh.materialNames = materials.map(\.name)
    }

    mutating func removeMaterial(_ slot:Int, replacingWith replacement:Int) {
        guard materials.indices.contains(slot), materials.indices.contains(replacement), slot != replacement else { return }
        func shifted(_ old:Int) -> Int {
            let value = old == slot ? replacement : old
            return value > slot ? value-1 : value
        }
        for i in mesh.submeshes.indices {
            mesh.submeshes[i].materialIndex = shifted(mesh.submeshes[i].materialIndex)
        }
        for i in mesh.objects.indices {
            let obj = mesh.objects[i]
            mesh.objects[i].curveMaterial = obj.curveMaterial.map(shifted)
            if let slots = obj.materialSlots {
                var unique = Set<Int>()
                mesh.objects[i].materialSlots = slots.map(shifted).filter { unique.insert($0).inserted }
            }
        }
        active = shifted(active)
        hidden = Set(hidden.subtracting([slot]).map(shifted))
        materials.remove(at:slot)
        mesh.materialNames = materials.map(\.name)
        if mesh.imported.indices.contains(slot) { mesh.imported.remove(at:slot) }
    }

    mutating func detachMaterial(_ index:Int, name:String) {
        let source = active
        var slots = mesh.slots(index)
        guard slots.contains(source) else { return }
        createMaterial(name,copying:source)
        for k in mesh.submeshes.indices where mesh.objects[index].indices.contains(mesh.submeshes[k].indexStart)
                && mesh.submeshes[k].materialIndex == source {
            mesh.submeshes[k].materialIndex = active
        }
        if mesh.objects[index].curveMaterial == source { mesh.objects[index].curveMaterial = active }
        slots = slots.map { $0 == source ? active : $0 }
        mesh.objects[index].materialSlots = slots
    }

    mutating func assignFaces(_ faces:Set<Int>, topology:EditTopology, slot:Int) {
        guard !faces.isEmpty, materials.indices.contains(slot) else { return }
        var result = [Submesh]()
        for sub in mesh.submeshes {
            var start = sub.indexStart
            let end = start+sub.indexCount
            var current = sub.materialIndex
            for corner in stride(from:start,to:end,by:3) {
                let next = faces.contains(topology.faceID[corner/3]) ? slot : sub.materialIndex
                if next != current {
                    if corner > start { result.append(Submesh(indexStart:start,indexCount:corner-start,materialIndex:current)) }
                    start = corner
                    current = next
                }
            }
            if end > start { result.append(Submesh(indexStart:start,indexCount:end-start,materialIndex:current)) }
        }
        mesh.submeshes = result
        active = slot
    }
}

extension ModelEdit {
    var propertyObject:Int? {
        guard let last = selectionOrder.last else { return nil }
        let items = doc.mesh.objects
        if mode == .object { return items.indices.contains(last) ? last : nil }
        switch mode {
        case .face: return items.firstIndex { $0.indices.contains(3*last) }
        case .edge:
            guard topology.edges.indices.contains(last) else { return nil }
            return items.firstIndex { $0.vertices.contains(topology.edges[last].x) }
        default: return items.firstIndex { $0.vertices.contains(last) }
        }
    }

    func selectMaterialFaces(_ slot:Int, remove:Bool) {
        guard mode == .face else { return }
        var faces = Set<Int>()
        visibleTriangles { t, _, m in
            if m == slot { faces.insert(topology.faceID[t]) }
        }
        changingSelection {
            selection = remove ? selection.subtracting(faces) : selection.union(faces)
        }
    }

    func groupSelection(_ index:Int, group:PointGroup, remove:Bool) {
        let item = doc.mesh.objects[index]
        let vertices = Set(group.corners.compactMap { k -> Int? in
            guard k >= 0, k < item.indices.count else { return nil }
            return topology.points[item.indices.lowerBound+k]
        })
        releaseIdle()
        changingSelection {
            if mode != .vertex { mode = .vertex; selection = [] }
            selection = remove ? selection.subtracting(vertices) : selection.union(vertices)
        }
    }
}
