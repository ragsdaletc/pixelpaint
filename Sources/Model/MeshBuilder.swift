import Foundation
import simd

struct MeshResult {
    var mesh: MeshData
    var selection: Set<Int>
    var mode: MeshMode
    var notice: String?
}

enum ModelingError: Error {
    case invalid(String)
}

/// Assemble edits in object order. Preserve original material slots and UV corners,
/// compact orphan vertices, then append generated surfaces. Those take the material of the
/// face they grew from.
struct MeshPatch {
    let ids: [UInt32]
    let slot: Int
    var edge: Int? = nil
    /// A corner of the face it replaces.
    var from: Int? = nil
}

struct MeshWall {
    let corners: [SIMD3<Float>]
    let uvs: [UVPoint]
    /// A corner of the face it grew from.
    let from: Int
}

struct MeshBuilder {
    var insertions: [Int:[MeshPatch]] = [:]
    typealias P = SIMD3<Float>
    let source: MeshData
    var vertices: [Vertex]
    var indices: [UInt32]
    var removed = Set<Int>()
    var selected = Set<Int>()
    var walls: [Int:[MeshWall]] = [:]
    var capLayer = [Int:Int]()
    var rimWalls = [Int:[[Int]]]()
    // Only this operation may create zero-area walls. The two ends remain
    // independent until the user moves or scales the freshly selected end.
    mutating func coincidentWall(_ a:P,_ b:P,object:Int,start:Int,end:Int,layer:Int,uvs:[UVPoint],from:Int) {
        let item = source.objects[object]
        let x = item.rimLayers?[start-item.indices.lowerBound] ?? 0
        let y = item.rimLayers?[end-item.indices.lowerBound] ?? 0
        walls[object,default:[]].append(MeshWall(corners:[a,b,b,a],uvs:uvs,from:from))
        rimWalls[object,default:[]].append([x,y,layer,x,layer,layer])
    }
    init(_ mesh: MeshData) {
        source = mesh
        vertices = mesh.vertices
        indices = mesh.indices
    }
    mutating func vertex(_ v: Vertex) -> UInt32 {
        vertices.append(v)
        return UInt32(vertices.count-1)
    }
    /// The material of the face a corner belongs to.
    func slot(_ corner: Int) -> Int {
        source.submeshes.first { $0.indexStart <= corner && corner < $0.indexStart+$0.indexCount }?.materialIndex ?? Submesh.unassigned
    }
    /// The first of these corners whose face has a material.
    func grownFrom(_ corners: [Int]) -> Int {
        corners.first { slot($0) != Submesh.unassigned } ?? corners[0]
    }
    func uv(_ corner: Int) -> UVPoint { source.vertices[Int(source.indices[corner])].uv }
    /// Where a new face starts: on the edge it grew from, a hair inside that face. Exactly on the
    /// edge it could show the texel next door. The gap is too small to count as a seam.
    func grownUV(_ corner: Int) -> UVPoint {
        let t = corner-corner%3, at = uv(corner)
        let inward = (uv(t)+uv(t+1)+uv(t+2))/3-at
        let length = simd_length(inward)
        return length > 2e-5 ? at+inward*(1e-5/length) : at
    }
    mutating func surface(_ polygon: [P], object: Int, uvs: [UVPoint], from: Int) throws {
        guard (3...4).contains(polygon.count), polygon.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
            throw ModelingError.invalid("Invalid surface")
        }
        for k in 2..<polygon.count {
            let a = polygon[k-1]-polygon[0], b = polygon[k]-polygon[0]
            guard simd_length_squared(simd_cross(a,b)) > 1e-12 * simd_length_squared(a) * simd_length_squared(b) else {
                throw ModelingError.invalid("Choose a direction away from the edge.")
            }
        }
        walls[object,default: []].append(MeshWall(corners:polygon,uvs:uvs,from:from))
    }
    mutating func build(selectWalls: Bool = false, selectOuterEdges: Bool = false) throws -> MeshResult {
        var out = MeshData()
        out.materialNames = source.materialNames
        out.hasUVs = source.hasUVs
        var faces = Set<Int>(), rims = [Int]()
        var remap = [Int:Int]()
        for (object,var item) in source.objects.enumerated() {
            if item.isPath {
                out.appendItem(item, from: source)
                continue
            }
            let v0 = out.vertices.count, t0 = out.indices.count
            var local: [UInt32:UInt32] = [:]
            var grown = [(corners:Range<Int>,from:Int)]()
            func finish(_ start: Int, _ slot: Int) {
                let count = out.indices.count-start
                if start > t0, out.submeshes.last?.materialIndex == slot { out.submeshes[out.submeshes.count-1].indexCount += count }
                else if count > 0 { out.submeshes.append(Submesh(indexStart: start,indexCount: count,materialIndex: slot)) }
            }
            for sub in source.submeshes where item.indices.contains(sub.indexStart) {
                let start = out.indices.count
                for i in stride(from: sub.indexStart,to: sub.indexStart+sub.indexCount,by: 3) where !removed.contains(i/3) {
                    let id = out.indices.count/3
                    remap[i/3] = id
                    if selected.contains(i/3) { faces.insert(id) }
                    for k in i...i+2 {
                        let old = indices[k]
                        if local[old] == nil {
                            local[old] = UInt32(out.vertices.count)
                            out.vertices.append(vertices[Int(old)])
                        }
                        out.indices.append(local[old]!)
                    }
                }
                if out.indices.count > start {
                    out.submeshes.append(Submesh(indexStart: start,indexCount: out.indices.count-start,materialIndex: sub.materialIndex))
                }
            }
            for patch in insertions[object] ?? [] {
                let start = out.indices.count
                let ids = patch.ids.map { old -> UInt32 in
                    if local[old] == nil {
                        local[old] = UInt32(out.vertices.count)
                        out.vertices.append(vertices[Int(old)])
                    }
                    return local[old]!
                }
                out.indices += [ids[0],ids[1],ids[2]]
                if ids.count == 4 {
                    out.indices += [ids[0],ids[2],ids[3]]
                    out.quads.append(SIMD2(start/3,start/3+1))
                }
                if let k = patch.edge { rims.append(start+k) }
                finish(start,patch.slot)
                if let from = patch.from { grown.append((start..<out.indices.count,from)) }
            }
            // One run per material. Keep where each wall went, in the order they were added.
            let list = walls[object] ?? []
            let slots = list.map { slot($0.from) }
            var starts = [Int](repeating: 0,count: list.count)
            for slot in Set(slots).sorted() {
                let start = out.indices.count
                for n in list.indices where slots[n] == slot {
                    let wall = list[n]
                    let first = out.indices.count
                    starts[n] = first
                    if selectWalls { faces.insert(first/3) }
                    let base = UInt32(out.vertices.count)
                    for k in wall.corners.indices {
                        out.vertices.append(Vertex(position: wall.corners[k],normal: .zero,uv: wall.uvs[k]))
                    }
                    out.indices += [base,base+1,base+2]
                    if wall.corners.count == 4 {
                        out.quads.append(SIMD2(first/3,first/3+1))
                        rims.append(out.indices.count+1)
                        out.indices += [base,base+2,base+3]
                    }
                    grown.append((first..<out.indices.count,wall.from))
                }
                finish(start,slot)
            }
            if let marks = item.sharpSides {
                let kept = Set(marks.compactMap { offset -> Int? in
                    let side = item.indices.lowerBound + offset
                    guard item.indices.contains(side), let triangle = remap[side/3] else { return nil }
                    return 3*triangle + side%3 - t0
                })
                item.sharpSides = kept.isEmpty ? nil : kept
            }
            if item.indices.count != out.indices.count-t0 || !removed.isEmpty {
                item.remapCornerData(after:remap,start:t0,mesh:out)
            }
            // New faces join the material slot of the face they grew from.
            if let groups = source.objects[object].vertexGroups {
                for piece in grown {
                    let corner = piece.from-piece.from%3-source.objects[object].indices.lowerBound
                    guard let k = groups.firstIndex(where: { $0.material != nil && $0.covers(corner) }) else { continue }
                    item.vertexGroups?[k].corners.formUnion(piece.corners.map { $0-t0 })
                }
            }
            if let wallTags = rimWalls[object] {
                var tags = item.rimLayers ?? [:]
                for t in item.indices.lowerBound/3..<item.indices.upperBound/3 {
                    if let layer = capLayer[t], let dest = remap[t] {
                        for k in 0..<3 { tags[3*dest+k-t0] = layer }
                    }
                }
                for (n,row) in wallTags.enumerated() {
                    for (k,layer) in row.enumerated() where layer != 0 { tags[starts[n]-t0+k] = layer }
                }
                item.rimLayers = tags
            }
            item.vertices = v0..<out.vertices.count
            item.indices = t0..<out.indices.count
            if !source.objects[object].group && item.group { throw ModelingError.invalid("Keep at least one face per object.") }
            out.objects.append(item)
        }
        for pair in source.quads {
            if let a = remap[pair.x], let b = remap[pair.y] { out.quads.append(SIMD2(a,b)) }
        }
        guard out.validQuads(), out.validScene() else { throw ModelingError.invalid("Invalid topology") }
        out.computeNormalsIfMissing()
        out.computeTangents()
        if selectOuterEdges {
            let topo = EditTopology(out)
            return MeshResult(mesh: out, selection: Set(rims.map { topo.sides[$0] }), mode: .edge)
        }
        return MeshResult(mesh: out, selection: faces, mode: .face)
    }
}

extension EditTopology {
    static func next(_ i: Int) -> Int { i%3 == 2 ? i-2 : i+1 }
    func normal(_ face: Int, in mesh: MeshData) -> SIMD3<Float> {
        var n = SIMD3<Float>.zero
        for t in triangleIDs(face) {
            let a = mesh.vertices[points[t*3]].position
            let b = mesh.vertices[points[t*3+1]].position
            let c = mesh.vertices[points[t*3+2]].position
            n += simd_cross(b-a,c-a)
        }
        return n
    }
    func sideMap() -> [[Int]] {
        var map = [[Int]](repeating: [], count: edges.count)
        for i in sides.indices where sides[i] >= 0 { map[sides[i]].append(i) }
        return map
    }
    func regions(_ faces: Set<Int>, individual: Bool, map: [[Int]]) -> [[Int]] {
        if individual { return faces.sorted().map { [$0] } }
        var remaining = faces, result = [[Int]]()
        for f in faces.sorted() where remaining.remove(f) != nil {
            var queue = [f], index = 0
            while index < queue.count {
                for i in boundary(queue[index]) {
                    for j in map[sides[i]] {
                        let other = faceID[j/3]
                        if remaining.remove(other) != nil { queue.append(other) }
                    }
                }
                index += 1
            }
            result.append(queue)
        }
        return result
    }
}
