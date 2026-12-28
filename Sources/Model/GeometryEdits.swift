import simd
import Foundation

extension ModelEdit {
    func performMesh(_ operation: () throws -> MeshResult) {
        guard !busy else { return }
        releaseIdle()
        do {
            let r = try operation()
            guard r.mesh.validScene(), r.mesh.validQuads() else { throw ModelingError.invalid("Invalid mesh.") }
            doc.changeScene { state in
                state.mesh = r.mesh
                while state.mesh.materialNames.count < state.materials.count {
                    state.mesh.materialNames.append(state.materials[state.mesh.materialNames.count].name)
                }
            }
            topology = EditTopology(doc.mesh)
            mode = r.mode
            selection = r.selection
        } catch ModelingError.invalid(let message) { doc.errorMessage = message }
        catch { doc.errorMessage = "Cannot edit this selection." }
    }

    func deleteComponents() throws -> MeshResult {
        var b = MeshBuilder(doc.mesh)
        for f in topology.faceID.indices where topology.faceID[f] == f {
            let remove = mode == .face ? selection.contains(f) : topology.boundary(f).contains {
                selection.contains(mode == .vertex ? topology.points[$0] : topology.sides[$0])
            }
            if remove { b.removed.formUnion(topology.triangleIDs(f)) }
        }
        return try b.build()
    }

    func fillLoop() throws -> MeshResult {
        let mesh = doc.mesh, t = topology, map = t.sideMap()
        let bad = ModelingError.invalid("Select one closed boundary loop on a single object.")
        var next = [Int:Int]()
        var owners = Set<Int>()
        var starts = [Int:Int](), ends = [Int:Int]()
        for e in selection {
            guard map[e].count == 1, let i = map[e].first,
                  let owner = mesh.objects.firstIndex(where: { $0.indices.contains(i) }) else { throw bad }
            let a = t.points[EditTopology.next(i)]
            guard next[a] == nil else { throw bad }
            next[a] = t.points[i]
            starts[t.points[i]] = i
            ends[a] = EditTopology.next(i)
            owners.insert(owner)
        }
        guard owners.count == 1, let owner = owners.first, let first = next.keys.min() else { throw bad }
        var loop = [first]
        while let v = next.removeValue(forKey: loop.last!) { loop.append(v) }
        guard next.isEmpty, loop.removeLast() == first, loop.count >= 3 else { throw bad }
        var b = MeshBuilder(mesh)
        let around = loop.compactMap { starts[$0] }
        let from = b.grownFrom(around)
        // A hole in the middle of an island still has its place in the texture. Anything else
        // continues the color beside it.
        var uvs = around.map(b.uv)
        let whole = loop.allSatisfy { v in
            guard let i = starts[v], let j = ends[v] else { return false }
            return simd_distance(b.uv(i),b.uv(j)) < 3e-5 && b.slot(i) == b.slot(from)
        }
        let area = uvs.indices.dropFirst(2).reduce(Float(0)) { $0+uvCross(uvs[$1-1]-uvs[0],uvs[$1]-uvs[0]) }
        let c = from-from%3
        if !whole || area*uvCross(b.uv(c+1)-b.uv(c),b.uv(c+2)-b.uv(c)) <= 0 {
            uvs = [UVPoint](repeating: b.grownUV(from),count: loop.count)
        }
        let polygon = loop.map { mesh.vertices[$0].position }
        if loop.count == 4 {
            try b.surface(polygon, object: owner, uvs: uvs, from: from)
        } else {
            for tri in try polygonTriangles(polygon) { try b.surface(tri.map { polygon[$0] }, object: owner, uvs: tri.map { uvs[$0] }, from: from) }
        }
        return try b.build(selectWalls: true)
    }
}

// Ear clipping also handles collinear edge splits without emitting slivers.
func polygonTriangles(_ p: [SIMD3<Float>]) throws -> [[Int]] {
    let bad = ModelingError.invalid("The polygon is folded or degenerate.")
    guard p.count >= 3 else { throw bad }
    var normal = SIMD3<Float>.zero
    for i in 2..<p.count { normal += simd_cross(p[i-1]-p[0],p[i]-p[0]) }
    guard simd_length_squared(normal) > 0 else { throw bad }
    func side(_ a: Int, _ b: Int, _ c: Int) -> Float {
        simd_dot(normal,simd_cross(p[b]-p[a],p[c]-p[a]))
    }
    var ring = Array(p.indices), result = [[Int]]()
    while ring.count >= 3 {
        let n = ring.count
        for j in ring.indices {
            let a = ring[(j+n-1)%n], b = ring[j], c = ring[(j+1)%n]
            guard side(a,b,c) > 0 else { continue }
            if ring.contains(where: { i in
                i != a && i != b && i != c && side(a,b,i) >= 0 && side(b,c,i) >= 0 && side(c,a,i) >= 0
            }) { continue }
            result.append([a,b,c])
            ring.remove(at: j)
            break
        }
        guard ring.count < n else { throw bad }
    }
    return result
}

enum MergeTarget: String, CaseIterable {
    case center = "Center", first = "First", last = "Last", distance = "By distance", collapse = "Collapse"
}

extension ModelEdit {
    func mergeSelection() throws -> MeshResult {
        let mesh = doc.mesh
        if mergeTarget != .distance && mergeTarget != .collapse {
            let target = mergeTarget == .center ? nil : (mergeTarget == .first ? selectionOrder.first : selectionOrder.last)
            return try topology.merge(mesh, selected: selection, destination: target)
        }
        // Collapse each connected island separately. Distance welding also includes disconnected seams.
        let ids = selection.sorted()
        var parent = Dictionary(uniqueKeysWithValues: ids.map { ($0,$0) })
        func root(_ i: Int) -> Int {
            var r = i
            while let n = parent[r], n != r { r = n }
            return r
        }
        func join(_ a: Int, _ b: Int) {
            let x = root(a), y = root(b)
            parent[max(x,y)] = min(x,y)
        }
        if mergeTarget == .collapse {
            for edge in topology.edges where selection.contains(edge.x) && selection.contains(edge.y) { join(edge.x,edge.y) }
        } else {
            for obj in mesh.objects {
                let sorted = ids.filter { obj.vertices.contains($0) }.sorted { mesh.vertices[$0].position.x < mesh.vertices[$1].position.x }
                for (j,a) in sorted.enumerated() {
                    let p = mesh.vertices[a].position
                    for b in sorted.dropFirst(j+1) {
                        let q = mesh.vertices[b].position
                        if q.x-p.x > mergeDistance { break }
                        if simd_distance(p,q) <= mergeDistance { join(a,b) }
                    }
                }
            }
        }
        var moved = [Int:SIMD3<Float>]()
        for group in Dictionary(grouping: ids, by: root).values where group.count > 1 {
            let center = group.reduce(SIMD3<Float>.zero) { $0 + mesh.vertices[$1].position } / Float(group.count)
            for v in group { moved[v] = center }
        }
        guard !moved.isEmpty else { throw ModelingError.invalid("No vertices match this merge.") }
        var b = MeshBuilder(mesh)
        for i in mesh.vertices.indices {
            if let p = moved[topology.corner[i]] {
                b.vertices[i].position = p
                b.vertices[i].normal = .zero
            }
        }
        for t in topology.faceID.indices {
            let v = (0..<3).map { b.vertices[Int(mesh.indices[3*t+$0])].position }
            if Set(v).count < 3 { b.removed.insert(t) }
            else if simd_dot(simd_cross(v[1]-v[0],v[2]-v[0]),topology.normal(t,in: mesh)) <= 0 {
                throw ModelingError.invalid("Merge would fold a face.")
            }
        }
        var result = try b.build()
        let out = EditTopology(result.mesh)
        guard !out.sideMap().contains(where: { $0.count > 2 }) else { throw ModelingError.invalid("Non-manifold merge.") }
        result.mode = .vertex
        let locations = Set(moved.values)
        result.selection = Set(out.points.filter { locations.contains(result.mesh.vertices[$0].position) })
        return result
    }
}
