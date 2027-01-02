import Foundation
import simd

// Local corners survive object reordering and render vertex splits at UV seams.
struct StoredUV: Codable, Equatable {
    var name: String
    var coordinates: [UVPoint]
    var marks: UVMarks?
    var shared: Bool?
}

struct PointGroup: Codable, Equatable {
    var name: String
    var corners: Set<Int> = []
    var material:Int?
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
        copy.shader = shader
        copy.smooth = smooth
        copy.deep = deep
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
        for group in item.vertexGroups ?? [] {
            if let m = group.material,!result.contains(m) { result.append(m) }
        }
        for sub in submeshes where item.indices.contains(sub.indexStart) && !result.contains(sub.materialIndex) {
            result.append(sub.materialIndex)
        }
        if let slot = item.curveMaterial, !result.contains(slot) { result.append(slot) }
        return result.filter { $0 != Submesh.unassigned }
    }

    func materialUsers(_ index:Int) -> [Int] {
        objects.indices.filter { slots($0).contains(index) }
    }

    func currentUV(_ i:Int) -> StoredUV {
        let item = objects[i]
        return StoredUV(name:item.uvName ?? "UVMap",coordinates:item.indices.map { vertices[Int(indices[$0])].uv },marks:item.uvMarks,shared:item.sharedUV)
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
        objects[i].sharedUV = next.shared
    }
}

extension SceneState {
    mutating func createMaterial(_ title:String, copying:Int? = nil) {
        let base = materials[active]
        let m = copying.map { materials[$0].independentCopy(title) } ??
            PaintMaterial(name:title,width:base.width,height:base.height)
        if copying == nil {
            m.smooth = base.smooth
            m.deep = base.deep
        }
        active = materials.count
        materials.append(m)
        mesh.materialNames = materials.map(\.name)
    }

    mutating func removeMaterial(_ slot:Int, replacingWith replacement:Int) {
        guard materials.indices.contains(slot), materials.indices.contains(replacement), slot != replacement else { return }
        func shifted(_ old:Int) -> Int {
            if old == Submesh.unassigned { return old }
            let value = old == slot ? replacement : old
            return value > slot ? value-1 : value
        }
        for i in mesh.submeshes.indices {
            mesh.submeshes[i].materialIndex = shifted(mesh.submeshes[i].materialIndex)
        }
        for i in mesh.objects.indices {
            let obj = mesh.objects[i]
            mesh.objects[i].curveMaterial = obj.curveMaterial.map(shifted)
            mesh.objects[i].vertexGroups = obj.vertexGroups?.map { group in
                var copy = group
                copy.material = group.material.map(shifted)
                return copy
            }
            if let slots = obj.materialSlots {
                var unique = Set<Int>()
                mesh.objects[i].materialSlots = slots.map(shifted).filter { unique.insert($0).inserted }
            }
        }
        active = shifted(active)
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
        let starts = Set(mesh.objects.map { $0.indices.lowerBound })
        func emit(_ start:Int,_ end:Int,_ slot:Int) {
            if let last = result.last, !starts.contains(start), last.materialIndex == slot,
               last.indexStart+last.indexCount == start {
                let k = result.count-1
                result[k].indexCount += end-start
            } else { result.append(Submesh(indexStart:start,indexCount:end-start,materialIndex:slot)) }
        }
        for sub in mesh.submeshes {
            var start = sub.indexStart
            let end = start+sub.indexCount
            var current = sub.materialIndex
            for corner in stride(from:start,to:end,by:3) {
                let next = faces.contains(topology.faceID[corner/3]) ? slot : sub.materialIndex
                if next != current {
                    if corner > start { emit(start,corner,current) }
                    start = corner
                    current = next
                }
            }
            if end > start { emit(start,end,current) }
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
        guard canEdit(index), visible(index), !busy else { return }
        let item = doc.mesh.objects[index]
        if let uv = uvEditor {
            guard !uv.processing, uv.projection == nil else { return }
            let hits = Set(group.corners.filter { $0 >= 0 && $0 < item.indices.count }.map { uv.chart.vertex[item.indices.lowerBound+$0] })
            let current = uv.mode == .vertex ? uv.selected : []
            uv.choose(remove ? current.subtracting(hits) : current.union(hits),mode:.vertex)
            return
        }
        let vertices = Set(group.corners.compactMap { k -> Int? in
            guard k >= 0, k < item.indices.count else { return nil }
            return topology.points[item.indices.lowerBound+k]
        })
        releaseIdle()
        changingSelection {
            if mode == .object {
                if selection.isEmpty { selection = [index] }
                guard editableIDs.contains(item.id) else { return }
                switchEditing()
            }
            guard canEdit(index) else { return }
            if mode != .vertex { mode = .vertex; selection = [] }
            selection = remove ? selection.subtracting(vertices) : selection.union(vertices)
        }
    }
}

extension SceneItem {
    mutating func remapCornerData(after triangles:[Int:Int],start:Int,mesh:MeshData) {
        guard otherUVs != nil || vertexGroups != nil || uvMarks != nil || rimLayers != nil else { return }
        let count = mesh.indices.count-start
        let base = indices.lowerBound
        func remap(_ k:Int)->Int? {
            guard k >= 0, k < indices.count, let t = triangles[(base+k)/3] else { return nil }
            let dest = 3*t+k%3-start
            return dest >= 0 && dest < count ? dest : nil
        }
        func marks(_ m:UVMarks?) -> UVMarks? {
            guard let m else { return nil }
            return UVMarks(count:count,cuts:Set(m.cuts.compactMap(remap)),pins:Set(m.pins.compactMap(remap)))
        }
        if let tags = rimLayers {
            var kept = [Int:Int]()
            for (k,v) in tags { if let dest = remap(k) { kept[dest] = v } }
            rimLayers = kept.isEmpty ? nil : kept
        }
        uvMarks = marks(uvMarks)
        vertexGroups = vertexGroups?.map { PointGroup(name:$0.name,corners:Set($0.corners.compactMap(remap)),material:$0.material) }
        otherUVs = otherUVs?.map { old in
            var values = mesh.indices[start...].map { mesh.vertices[Int($0)].uv }
            for k in old.coordinates.indices {
                if let dest = remap(k) { values[dest] = old.coordinates[k] }
            }
            return StoredUV(name:old.name,coordinates:values,marks:marks(old.marks),shared:old.shared)
        }
    }

    mutating func flipCornerData(_ faces:Set<Int>) {
        let base = indices.lowerBound/3
        func shifted(_ k:Int)->Int {
            guard faces.contains(base+k/3), k%3 != 0 else { return k }
            return k%3 == 1 ? k+1 : k-1
        }
        func marks(_ original:UVMarks?) -> UVMarks? {
            guard let m = original else { return nil }
            let cuts = m.cuts.map { k in faces.contains(base+k/3) ? k-k%3+2-k%3 : k }
            return UVMarks(count:m.count,cuts:Set(cuts),pins:Set(m.pins.map(shifted)))
        }
        if let tags = rimLayers {
            var kept = [Int:Int]()
            for (k,v) in tags { kept[shifted(k)] = v }
            rimLayers = kept
        }
        uvMarks = marks(uvMarks)
        vertexGroups = vertexGroups?.map { PointGroup(name:$0.name,corners:Set($0.corners.map(shifted)),material:$0.material) }
        otherUVs = otherUVs?.map { m in
            var copy = m
            copy.marks = marks(m.marks)
            for k in m.coordinates.indices where k%3 == 1 && k+1 < m.coordinates.count && shifted(k) != k {
                copy.coordinates.swapAt(k,k+1)
            }
            return copy
        }
    }

    mutating func combineCornerData(_ parts:[SceneItem],mesh:MeshData) {
        var groups = [String:Set<Int>]()
        var bindings = [String:Int]()
        var offset = 0
        var tags = [Int:Int]()
        var sharp = Set<Int>()
        let count = parts.reduce(0) { $0+$1.indices.count }
        var active = UVMarks(count:count)
        var names = [String]()
        for part in parts {
            for (k,v) in part.rimLayers ?? [:] { tags[k+offset] = v }
            for group in part.vertexGroups ?? [] {
                var label = group.name, n = 2
                while groups[label] != nil && bindings[label] != group.material {
                    label = group.name+" \(n)"
                    n += 1
                }
                bindings[label] = group.material
                groups[label,default:[]].formUnion(group.corners.map { $0+offset })
            }
            for map in part.otherUVs ?? [] where !names.contains(map.name) { names.append(map.name) }
            sharp.formUnion((part.sharpSides ?? []).map { $0+offset })
            active.pins.formUnion((part.uvMarks?.pins ?? []).map { $0+offset })
            active.cuts.formUnion((part.uvMarks?.cuts ?? []).map { $0+offset })
            offset += part.indices.count
        }
        rimLayers = tags.isEmpty ? nil : tags
        sharpSides = sharp.isEmpty ? nil : sharp
        uvMarks = active.pins.isEmpty && active.cuts.isEmpty ? nil : active
        vertexGroups = groups.isEmpty ? nil : groups.keys.sorted().map { PointGroup(name:$0,corners:groups[$0] ?? [],material:bindings[$0]) }
        otherUVs = names.isEmpty ? nil : names.map { name in
            var coords = [UVPoint]()
            var marks = UVMarks(count:count)
            for part in parts {
                if let map = part.otherUVs?.first(where:{ $0.name == name }), map.coordinates.count == part.indices.count {
                    let start = coords.count
                    marks.pins.formUnion((map.marks?.pins ?? []).map { $0+start })
                    marks.cuts.formUnion((map.marks?.cuts ?? []).map { $0+start })
                    coords += map.coordinates
                } else {
                    coords += mesh.indices[part.indices].map { mesh.vertices[Int($0)].uv }
                }
            }
            return StoredUV(name:name,coordinates:coords,marks:marks)
        }
    }
}
