import Foundation
import simd

extension MeshData {
    var hasDetailPreview: Bool {
        objects.contains { $0.modifiers?.contains { $0.detailPreview == true } == true }
    }

    func deliveryMesh(reduced: Bool) throws -> MeshData {
        var copy = self
        for i in objects.indices {
            guard var stack = objects[i].modifiers else { continue }
            for j in stack.indices where stack[j].detailPreview == true {
                stack[j].exportEnabled = reduced
            }
            copy.objects[i].modifiers = stack
        }
        return try copy.evaluated(exporting:true)
    }
}

/// A snapshot of the evaluated export. No UI or mutable document state is read on the worker.
struct AssetReview {
    struct Part: Identifiable {
        let id: UUID
        let name: String
        let depth: Int
        let triangles: Int
        let collider: Bool
    }
    var parts = [Part]()
    var triangles = 0
    var materials = 0
    var degenerate = 0
    var overlaps = 0
    var outside = 0
    var shared = 0
    var missingNormals = 0
    var skipped = false
    var failure: String?

    private static func outOfRange(_ vertex:Vertex) -> Bool {
        let uv: SIMD2<Float> = vertex.uv
        let range: ClosedRange<Float> = 0...1
        return !range.contains(uv.x) || !range.contains(uv.y)
    }

    init(_ source: MeshData, reduced: Bool) {
        do {
            let mesh = try source.deliveryMesh(reduced:reduced)
            var live = Set<Int>()
            var batches = [Int:Set<Int>]()
            var sharedStarts = Set<Int>()
            for sub in mesh.submeshes where sub.indexCount > 0 {
                guard let i = mesh.owner(sub) else { continue }
                let branch = [i] + mesh.ancestors(i)
                if branch.contains(where:{ mesh.objects[$0].excludeFromExport == true }) { continue }
                live.formUnion(branch)
                if mesh.objects[i].sharedUV == true { sharedStarts.insert(sub.indexStart) }
                batches[sub.materialIndex,default:[]].insert(sub.indexStart)
                triangles += sub.indexCount/3
                for k in stride(from:sub.indexStart,to:sub.indexStart+sub.indexCount,by:3) {
                    let a = mesh.vertices[Int(mesh.indices[k])]
                    let b = mesh.vertices[Int(mesh.indices[k+1])]
                    let c = mesh.vertices[Int(mesh.indices[k+2])]
                    if simd_length_squared(simd_cross(b.position-a.position,c.position-a.position)) < 1e-20 { degenerate += 1 }
                    if [a,b,c].contains(where:{ simd_length_squared($0.normal) < 1e-10 }) { missingNormals += 1 }
                    if Self.outOfRange(a) || Self.outOfRange(b) || Self.outOfRange(c) { outside += 1 }
                }
            }
            for i in mesh.hierarchyOrder(collapsed:[]) where live.contains(i) {
                let item = mesh.objects[i]
                parts.append(Part(id:item.id,name:item.name,depth:mesh.ancestors(i).count,
                                  triangles:item.indices.count/3,collider:item.collisionBox == true))
            }
            materials = batches.keys.filter { $0 != Submesh.unassigned }.count
            if triangles == 0 { failure = "Include a mesh in export."; return }
            // Avoid unbounded pairwise tests on dense or completely stacked models.
            if mesh.indices.count > 90000 || batches.count > 48 { skipped = true; return }
            let topo = EditTopology(mesh)
            for (slot,starts) in batches {
                let chart = UVChart(mesh,material:slot,topo:topo,batches:starts)
                let hits = chart.overlaps(chart.coordinates)
                for sub in mesh.submeshes where starts.contains(sub.indexStart) {
                    let first = sub.indexStart/3
                    let count = (first..<(first+sub.indexCount/3)).filter { hits.contains($0) }.count
                    if sharedStarts.contains(sub.indexStart) { shared += count }
                    else { overlaps += count }
                }
            }
        } catch { failure = error.localizedDescription }
    }
}
