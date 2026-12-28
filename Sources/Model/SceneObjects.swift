import Foundation
import simd

struct SceneItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var parent: UUID?
    var hierarchyRank:Int?
    var hidden = false
    var vertices: Range<Int>
    var indices: Range<Int>
    var components: ComponentMemory?
    var uvMarks: UVMarks?
    var uvName: String?
    var otherUVs: [StoredUV]?
    var vertexGroups: [PointGroup]?
    var materialSlots: [Int]?
    var selectionLocked: Bool?
    var excludeFromExport: Bool?
    var axisLocks: [String:Set<Int>]?
    /// Object-local triangle sides, independent of UV cuts and split vertex IDs.
    var sharpSides: Set<Int>?
    // Local corners on a coincident extruded rim need distinct weld identities.
    var rimLayers:[Int:Int]?
    var liveCurve: Bool?
    var curveMaterial: Int?
    var curveRecipe: CurveSurface?
    /// Where separate lines start in a path that modifiers copied or cut, counted from its first vertex.
    var pathBreaks: [Int]?
    var curveSource: CurvePath? { curveRecipe?.path }
    var modifiers: [MeshModifier]?
    var transform: ObjectTransform?
    var origin: SIMD3<Float>?
    var orientation: SIMD4<Float>?
    var rotation: simd_quatf {
        if let q = orientation, simd_length_squared(q) > 0.00001 { return simd_quatf(vector: simd_normalize(q)) }
        return simd_quatf(real: 1, imag: .zero)
    }
    var isPath: Bool { liveCurve == true && curveRecipe?.pathOnly == true }
    var group: Bool { indices.isEmpty && !isPath }
    /// The vertices of each separate line in a path.
    var pathStrips: [Range<Int>] {
        guard vertices.count > 1 else { return [] }
        let starts = [0]+(pathBreaks ?? []).filter { (1..<vertices.count).contains($0) }+[vertices.count]
        return zip(starts,starts.dropFirst()).filter { $1 > $0 }.map { vertices.lowerBound+$0..<vertices.lowerBound+$1 }
    }
}

extension MeshData {
    mutating func ensureScene(_ name: String) {
        if objects.isEmpty && !indices.isEmpty {
            objects = [SceneItem(name: name, vertices: vertices.indices, indices: indices.indices)]
        }
    }

    func owner(_ sub: Submesh) -> Int? {
        objects.firstIndex { $0.indices.contains(sub.indexStart) }
    }

    func ancestors(_ i: Int) -> [Int] {
        var result: [Int] = []
        var parent = objects[i].parent
        while let id = parent, let j = objects.firstIndex(where: { $0.id == id }), !result.contains(j) {
            result.append(j)
            parent = objects[j].parent
        }
        return result
    }

    func branch(_ roots: Set<Int>) -> Set<Int> {
        Set(objects.indices.filter { roots.contains($0) || !roots.isDisjoint(with: ancestors($0)) })
    }

    func validScene() -> Bool {
        guard Set(objects.map { $0.id }).count == objects.count else { return false }
        var v = 0, t = 0
        for i in objects.indices {
            let item = objects[i]
            if let p = item.parent, !objects.contains(where: { $0.id == p }) || ancestors(i).contains(i) { return false }
            guard item.vertices.lowerBound == v, item.indices.lowerBound == t,
                  item.vertices.upperBound <= vertices.count, item.indices.upperBound <= indices.count,
                  item.indices.upperBound % 3 == 0, item.group == item.vertices.isEmpty, !item.isPath || (item.indices.isEmpty && item.vertices.count >= 2),
                  indices[item.indices].allSatisfy({ item.vertices.contains(Int($0)) }) else { return false }
            v = item.vertices.upperBound
            t = item.indices.upperBound
        }
        return v == vertices.count && t == indices.count && submeshes.allSatisfy { sub in
            guard let i = owner(sub) else { return sub.indexCount == 0 }
            return sub.indexStart + sub.indexCount <= objects[i].indices.upperBound
        }
    }

    mutating func appendItem(_ item: SceneItem, from source: MeshData, offset: SIMD3<Float> = .zero, material: Int? = nil) {
        var obj = item
        if let origin = item.origin { obj.origin = origin + offset }
        let v = vertices.count, t = indices.count
        let delta = v - item.vertices.lowerBound
        for var vertex in source.vertices[item.vertices] {
            vertex.position += offset
            vertices.append(vertex)
        }
        for index in source.indices[item.indices] { indices.append(UInt32(Int(index) + delta)) }
        for var sub in source.submeshes where item.indices.contains(sub.indexStart) {
            sub.indexStart += t - item.indices.lowerBound
            if let material { sub.materialIndex = material }
            submeshes.append(sub)
        }
        let shift = (t - item.indices.lowerBound)/3
        for pair in source.quads where item.indices.contains(3*pair.x) {
            quads.append(SIMD2(pair.x+shift,pair.y+shift))
        }
        obj.vertices = v..<vertices.count
        obj.indices = t..<indices.count
        objects.append(obj)
    }
}

struct SceneState {
    var mesh: MeshData
    var materials: [PaintMaterial]
    var active: Int
    var hidden: Set<Int>

    init(_ doc: PaintDocument) {
        mesh = doc.mesh
        materials = doc.materials
        active = doc.activeMaterial
        hidden = doc.hiddenMaterials
    }

    mutating func newMaterial(_ name: String) -> Int {
        if mesh.indices.isEmpty && materials.count == 1 {
            active = 0
            hidden.remove(0)
            return 0
        }
        let source = materials[active]
        let slot = materials.count
        while mesh.materialNames.count < slot { mesh.materialNames.append(materials[mesh.materialNames.count].name) }
        let label = "\(name) \(slot + 1)"
        materials.append(PaintMaterial(name: label, width: source.width, height: source.height))
        mesh.materialNames.append(label)
        active = slot
        return slot
    }

    mutating func add(_ shape: PrimitiveShape, size: Float, segments: Int, options: ShapeOptions = ShapeOptions()) {
        let slot = Submesh.unassigned
        appendPrimitive(shape, size: size, segments: segments, options: options, slot: slot)
    }

    mutating func appendPrimitive(_ shape: PrimitiveShape, size: Float, segments: Int, options: ShapeOptions, slot: Int) {
        var part = shape.mesh(size: size, segments: segments, options: options)
        part.computeTangents()
        part.ensureScene(shape.rawValue)
        part.objects[0].origin = .zero
        mesh.appendItem(part.objects[0], from: part, material: slot)
    }

    mutating func duplicate(_ i: Int) {
        let source = mesh
        let ids = source.branch([i]).sorted()
        let fresh = Dictionary(uniqueKeysWithValues: ids.map { (source.objects[$0].id, UUID()) })
        for j in ids {
            var item = source.objects[j]
            if var stack = item.modifiers {
                for k in stack.indices {
                    if let linked = stack[k].operandID, let copy = fresh[linked] { stack[k].operandID = copy }
                    if let linked = stack[k].pathObjectID, let copy = fresh[linked] { stack[k].pathObjectID = copy }
                }
                item.modifiers = stack
            }
            item.id = fresh[item.id]!
            if let parent = item.parent { item.parent = fresh[parent] ?? parent }
            if j == i { item.name += " copy"; item.hidden = false }
            mesh.appendItem(item, from: source)
        }
    }

    mutating func remove(_ i: Int) {
        let source = mesh
        guard source.objects.indices.contains(i) else { return }
        mesh.vertices = []
        mesh.indices = []
        mesh.objects = []
        mesh.quads = []
        mesh.submeshes = []
        for var item in source.objects where item.id != source.objects[i].id {
            if var stack = item.modifiers {
                for k in stack.indices {
                    if stack[k].operandID == source.objects[i].id { stack[k].operandID = nil }
                    if stack[k].pathObjectID == source.objects[i].id {
                        stack[k].pathObjectID = nil
                        stack[k].enabled = false
                        stack[k].exportEnabled = false
                    }
                }
                item.modifiers = stack
            }
            if item.parent == source.objects[i].id { item.parent = source.objects[i].parent }
            mesh.appendItem(item, from: source)
        }
    }

    mutating func group(_ selection: Set<Int>) {
        let id = UUID()
        for i in selection where selection.isDisjoint(with: mesh.ancestors(i)) { mesh.objects[i].parent = id }
        let v = mesh.vertices.count, t = mesh.indices.count
        mesh.objects.append(SceneItem(id: id, name: "Group", vertices: v..<v, indices: t..<t))
    }

    mutating func parent(_ i: Int, to j: Int?) {
        if let j, mesh.branch([i]).contains(j) { return }
        mesh.objects[i].parent = j.map { mesh.objects[$0].id }
    }

    mutating func assign(_ i: Int, slot: Int) {
        guard materials.indices.contains(slot) else { return }
        let range = mesh.objects[i].indices
        for k in mesh.submeshes.indices where range.contains(mesh.submeshes[k].indexStart) {
            mesh.submeshes[k].materialIndex = slot
        }
        if mesh.objects[i].liveCurve == true { mesh.objects[i].curveMaterial = slot }
        active = slot
    }
}

extension MeshData {
    // Keep geometry indices stable for UVs, undo and topology caches.
    mutating func placeObjects(_ moving:Set<Int>,by target:Int,zone:Int) {
        guard objects.indices.contains(target),!moving.isEmpty,moving.allSatisfy(objects.indices.contains),
              !branch(moving).contains(target) else { return }
        let roots = moving.filter { moving.isDisjoint(with:ancestors($0)) }
        let parent = zone == 0 ? objects[target].id : objects[target].parent
        let order = objects.indices.sorted { (objects[$0].hierarchyRank ?? $0) < (objects[$1].hierarchyRank ?? $1) }
        var next = order.filter { !roots.contains($0) }
        guard let index = next.firstIndex(of:target) else { return }
        next.insert(contentsOf:order.filter(roots.contains),at:zone == 0 ? next.count : index+(zone > 0 ? 1 : 0))
        for i in roots { objects[i].parent = parent }
        for (rank,i) in next.enumerated() { objects[i].hierarchyRank = rank }
    }
}
