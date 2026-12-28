import simd
import Foundation

typealias UVPoint = SIMD2<Float>

struct UVGroups {
    var links: [Int]
    init(_ count: Int) { links = Array(0..<count) }
    mutating func find(_ value: Int) -> Int {
        var v = value
        while links[v] != v {
            links[v] = links[links[v]]
            v = links[v]
        }
        return v
    }
    mutating func join(_ a: Int, _ b: Int) {
        let x = find(a), y = find(b)
        links[max(x,y)] = min(x,y)
    }
}

// A corner is an index-buffer offset. Geometry can stay welded across a UV split.
struct UVChart {
    let mesh: MeshData
    let topo: EditTopology
    let material: Int
    // Editor charts can span several material batches on the same object.
    // Background operations such as UV map swaps still request a single slot.
    let batches:Set<Int>?
    private let included:[Bool]
    let triangles: [Int]
    let corners: [Int]
    let pairs: [[Int]]
    let vertex: [Int]
    let island: [Int]
    let coordinates: [UVPoint]

    init(_ mesh: MeshData, material: Int, topo: EditTopology, seams: Set<Int>? = nil, respectUV: Bool = true, batches:Set<Int>? = nil) {
        self.mesh = mesh
        self.material = material
        self.topo = topo
        self.batches = batches
        let tris = mesh.submeshes.filter { batches?.contains($0.indexStart) ?? ($0.materialIndex == material) }.flatMap {
            Array($0.indexStart/3..<($0.indexStart+$0.indexCount)/3)
        }
        var membership = [Bool](repeating:false,count:topo.faceID.count)
        for t in tris { membership[t] = true }
        included = membership
        triangles = tris
        let ids = tris.flatMap { Array(3*$0..<(3*$0+3)) }
        corners = ids
        let uv = mesh.indices.map { mesh.vertices[Int($0)].uv }
        coordinates = uv
        var nodes = UVGroups(uv.count), charts = UVGroups(topo.faceID.count)
        var uses = [[Int]](repeating: [],count:topo.edges.count)
        for i in ids {
            let edge = topo.sides[i]
            if edge >= 0 { uses[edge].append(i) }
        }
        pairs = uses
        for pair in mesh.quads {
            guard let d = mesh.diagonal(pair) else { continue }
            nodes.join(d.x,EditTopology.next(d.y))
            nodes.join(d.y,EditTopology.next(d.x))
            charts.join(pair.x,pair.y)
        }
        var cuts = seams ?? []
        if seams == nil {
            for item in mesh.objects {
                guard let marks = item.uvMarks, marks.count == item.indices.count else { continue }
                for i in marks.cuts where (0..<marks.count).contains(i) {
                    cuts.insert(topo.sides[item.indices.lowerBound+i])
                }
            }
        }
        for (edge,list) in uses.enumerated() where list.count == 2 && !cuts.contains(edge) {
            let a = list[0], b = list[1], c = EditTopology.next(a), d = EditTopology.next(b)
            guard topo.points[a] == topo.points[d], topo.points[b] == topo.points[c] else { continue }
            // Under a texel even at 8K, and wider than `MeshBuilder.grownUV`'s nudge.
            if respectUV && (simd_distance_squared(uv[a],uv[d]) > 1e-9 || simd_distance_squared(uv[b],uv[c]) > 1e-9) { continue }
            nodes.join(a,d)
            nodes.join(b,c)
            charts.join(a/3,b/3)
        }
        vertex = uv.indices.map { nodes.find($0) }
        island = topo.faceID.indices.map { charts.find($0) }
    }

    func includes(triangle:Int) -> Bool {
        included.indices.contains(triangle) && included[triangle]
    }

    func position(_ i: Int) -> SIMD3<Float> { mesh.vertices[topo.points[i]].position }
    var groups: [Int:[Int]] { Dictionary(grouping:corners) { island[$0/3] } }
}
