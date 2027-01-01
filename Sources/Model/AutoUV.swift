import Foundation
import simd

/// Box-projection UVs for models that have none (or whose UVs you want replaced).
/// Each triangle is projected along the axis its face points most toward; connected
/// triangles facing the same way form a chart; charts are packed into the texture
/// without overlapping, all at the same texel density.
enum AutoUV {
    /// Room between islands, in pixels. A smooth texture's smaller versions need more, or islands run into each other.
    static func gap(_ size: Int, smooth: Bool) -> Int { smooth ? max(4, size / 128) : 2 }

    static func generate(_ mesh: MeshData, textureSize: Int, gap pixels: Int = 2) -> MeshData {
        let triCount = mesh.indices.count / 3
        guard triCount > 0 else { return mesh }

        // 1. Direction per triangle: 0..5 = +X -X +Y -Y +Z -Z.
        var dir = [Int](repeating: 0, count: triCount)
        for t in 0..<triCount {
            let a = mesh.vertices[Int(mesh.indices[t * 3])].position
            let b = mesh.vertices[Int(mesh.indices[t * 3 + 1])].position
            let c = mesh.vertices[Int(mesh.indices[t * 3 + 2])].position
            let n = simd_cross(b - a, c - a)
            let an = simd_abs(n)
            if an.x >= an.y && an.x >= an.z { dir[t] = n.x >= 0 ? 0 : 1 }
            else if an.y >= an.z { dir[t] = n.y >= 0 ? 2 : 3 }
            else { dir[t] = n.z >= 0 ? 4 : 5 }
        }

        // Keep both halves in the same projection chart when generating missing UVs.
        for pair in mesh.quads { dir[pair.y] = dir[pair.x] }

        // 2. Charts: triangles sharing a corner position and the same direction.
        var parent = Array(0..<triCount)
        func find(_ i: Int) -> Int {
            var r = i
            while parent[r] != r { r = parent[r] }
            var c = i
            while parent[c] != r { let n = parent[c]; parent[c] = r; c = n }
            return r
        }
        var owner: [SIMD4<Int32>: Int] = [:] // (quantized position, direction) -> a triangle
        let bounds = mesh.bounds()
        let extent = max(simd_reduce_max(bounds.max - bounds.min), 1e-6)
        let q = Float(1 << 20) / extent
        for t in 0..<triCount {
            for k in 0..<3 {
                let p = (mesh.vertices[Int(mesh.indices[t * 3 + k])].position - bounds.min) * q
                let key = SIMD4<Int32>(Int32(clamping: Int(p.x.rounded())), Int32(clamping: Int(p.y.rounded())),
                                       Int32(clamping: Int(p.z.rounded())), Int32(dir[t]))
                if let o = owner[key] {
                    let ra = find(o), rb = find(t)
                    if ra != rb { parent[rb] = ra }
                } else {
                    owner[key] = t
                }
            }
        }

        // 3. Project each chart and measure it.
        func project(_ p: SIMD3<Float>, _ d: Int) -> SIMD2<Float> {
            // v grows downward in the texture, so "up" in the world is -v on side faces.
            switch d {
            case 0: return SIMD2(-p.z, -p.y)
            case 1: return SIMD2(p.z, -p.y)
            case 2: return SIMD2(p.x, p.z)
            case 3: return SIMD2(p.x, -p.z)
            case 4: return SIMD2(p.x, -p.y)
            default: return SIMD2(-p.x, -p.y)
            }
        }
        var chartOf = [Int](repeating: 0, count: triCount)
        var chartIndex: [Int: Int] = [:]
        var lo: [SIMD2<Float>] = [], hi: [SIMD2<Float>] = []
        for t in 0..<triCount {
            let r = find(t)
            let ci: Int
            if let c = chartIndex[r] { ci = c } else {
                ci = lo.count
                chartIndex[r] = ci
                lo.append(SIMD2(repeating: .greatestFiniteMagnitude))
                hi.append(SIMD2(repeating: -.greatestFiniteMagnitude))
            }
            chartOf[t] = ci
            for k in 0..<3 {
                let uv = project(mesh.vertices[Int(mesh.indices[t * 3 + k])].position, dir[t])
                lo[ci] = simd_min(lo[ci], uv)
                hi[ci] = simd_max(hi[ci], uv)
            }
        }

        // 4. Shelf-pack charts (tallest first) into a square, with a gap of `pixels`.
        let sizes = (0..<lo.count).map { hi[$0] - lo[$0] }
        let totalArea = sizes.reduce(Float(0)) { $0 + max($1.x, 1e-6) * max($1.y, 1e-6) }
        var side = max(totalArea.squareRoot() * 1.15, sizes.map { max($0.x, $0.y) }.max() ?? 1)
        var offsets = [SIMD2<Float>](repeating: .zero, count: lo.count)
        let order = (0..<lo.count).sorted { sizes[$0].y > sizes[$1].y }
        for _ in 0..<8 {
            let gap = side / Float(textureSize) * Float(pixels)
            var x: Float = gap, y: Float = gap, shelf: Float = 0
            var fits = true
            for c in order {
                let s = sizes[c]
                if x + s.x + gap > side {
                    x = gap
                    y += shelf + gap
                    shelf = 0
                }
                offsets[c] = SIMD2(x, y)
                x += s.x + gap
                shelf = max(shelf, s.y)
                if y + s.y + gap > side { fits = false }
            }
            if fits { break }
            side *= 1.15
        }

        // 5. New vertices: one per triangle corner (charts split shared corners), then welded.
        var out = MeshData()
        out.materialNames = mesh.materialNames
        out.hasUVs = true
        var weld: [VertexKey: UInt32] = [:]
        var newIndices = [UInt32](repeating: 0, count: mesh.indices.count)
        for t in 0..<triCount {
            let ci = chartOf[t]
            for k in 0..<3 {
                var v = mesh.vertices[Int(mesh.indices[t * 3 + k])]
                let local = project(v.position, dir[t]) - lo[ci] + offsets[ci]
                v.uv = local / side
                let key = VertexKey(v)
                if let i = weld[key] {
                    newIndices[t * 3 + k] = i
                } else {
                    let i = UInt32(out.vertices.count)
                    out.vertices.append(v)
                    weld[key] = i
                    newIndices[t * 3 + k] = i
                }
            }
        }
        out.indices = newIndices
        out.quads = mesh.quads.filter { out.diagonal($0) != nil }
        out.submeshes = mesh.submeshes
        if !mesh.objects.isEmpty {
            // Preserve local ranges and avoid welding vertices across separate objects.
            let projected = out
            out.vertices.removeAll(keepingCapacity:true)
            for var item in mesh.objects {
                let start = out.vertices.count
                var remap = [UInt32:UInt32]()
                if item.isPath { out.vertices.append(contentsOf:mesh.vertices[item.vertices]) }
                for k in item.indices {
                    let index = projected.indices[k]
                    if let existing = remap[index] { out.indices[k] = existing }
                    else {
                        let fresh = UInt32(out.vertices.count)
                        remap[index] = fresh
                        out.indices[k] = fresh
                        out.vertices.append(projected.vertices[Int(index)])
                    }
                }
                item.vertices = start..<out.vertices.count
                item.uvMarks = nil
                out.objects.append(item)
            }
        }
        return out
    }

    private struct VertexKey: Hashable {
        let p: SIMD3<Float>, n: SIMD3<Float>, uv: SIMD2<Float>
        init(_ v: Vertex) { p = v.position; n = v.normal; uv = v.uv }
    }
}
