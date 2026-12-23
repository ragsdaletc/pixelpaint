import simd

/// For one material: the 3D position and normal of every texel, found by drawing the
/// mesh's triangles in UV space. A 3D brush paints every texel whose position falls inside
/// it, which is what lets strokes continue across UV seams.
final class PositionMap {
    let width: Int
    let height: Int
    private(set) var positions: [SIMD3<Float>]
    private(set) var normals: [SIMD3<Float>]
    private(set) var covered: [Bool]
    /// UV island id per texel (-1 = no triangle). Triangles sharing a UV point are one island.
    private(set) var islands: [Int32]
    /// Approximate world-space size of one texel.
    let owners: [Int32]
    let texelWorldSize: Float

    private let cellSize: Float
    private var grid: [SIMD3<Int32>: [Int32]] = [:]
    private var coveredIndices: [Int32] = []

    /// `parts` limits submeshes (by first index) to these index ranges.
    init(mesh: MeshData, materialIndex: Int, width: Int, height: Int, parts: [Int: [Range<Int>]]? = nil) {
        var pieces: [(sub: Submesh, range: Range<Int>)] = []
        for sub in mesh.submeshes where sub.materialIndex == materialIndex {
            let whole = sub.indexStart..<(sub.indexStart + sub.indexCount)
            for range in parts?[sub.indexStart] ?? [whole] { pieces.append((sub, range)) }
        }
        self.width = width
        self.height = height
        let n = width * height
        var owner = [Int32](repeating: -1,count:n)
        var pos = [SIMD3<Float>](repeating: .zero, count: n)
        var nor = [SIMD3<Float>](repeating: .zero, count: n)
        var cov = [Bool](repeating: false, count: n)
        var isl = [Int32](repeating: -1, count: n)

        // Union-find over UV points so every triangle knows its island.
        var parent: [Int] = []
        var keyIndex: [SIMD2<Int32>: Int] = [:]
        func find(_ i: Int) -> Int {
            var r = i
            while parent[r] != r { r = parent[r] }
            var c = i
            while parent[c] != r { let next = parent[c]; parent[c] = r; c = next }
            return r
        }
        func node(_ uv: SIMD2<Float>) -> Int {
            let k = SIMD2<Int32>(Int32(clamping: Int((uv.x * Float(width) * 64).rounded())),
                                 Int32(clamping: Int((uv.y * Float(height) * 64).rounded())))
            if let i = keyIndex[k] { return i }
            parent.append(parent.count)
            keyIndex[k] = parent.count - 1
            return parent.count - 1
        }
        var triRoots: [Int] = []
        for piece in pieces {
            var t = piece.range.lowerBound
            while t + 2 < piece.range.upperBound {
                let a = node(mesh.vertices[Int(mesh.indices[t])].uv)
                let b = node(mesh.vertices[Int(mesh.indices[t + 1])].uv)
                let c = node(mesh.vertices[Int(mesh.indices[t + 2])].uv)
                t += 3
                let ra = find(a), rb = find(b)
                if ra != rb { parent[rb] = ra }
                let ra2 = find(a), rc = find(c)
                if ra2 != rc { parent[rc] = ra2 }
                triRoots.append(a)
            }
        }
        var triIndex = 0
        var area: Double = 0
        var coveredCount = 0
        let W = Float(width), H = Float(height)

        for piece in pieces {
            let object = Int32(mesh.owner(piece.sub) ?? -1)
            var t = piece.range.lowerBound
            let end = piece.range.upperBound
            while t + 2 < end {
                let a = mesh.vertices[Int(mesh.indices[t])]
                let b = mesh.vertices[Int(mesh.indices[t + 1])]
                let c = mesh.vertices[Int(mesh.indices[t + 2])]
                t += 3
                let island = Int32(find(triRoots[triIndex]))
                triIndex += 1
                area += Double(simd_length(simd_cross(b.position - a.position, c.position - a.position)) * 0.5)

                let p0 = SIMD2<Float>(a.uv.x * W, a.uv.y * H)
                let p1 = SIMD2<Float>(b.uv.x * W, b.uv.y * H)
                let p2 = SIMD2<Float>(c.uv.x * W, c.uv.y * H)
                guard p0.x.isFinite, p0.y.isFinite, p1.x.isFinite, p1.y.isFinite,
                      p2.x.isFinite, p2.y.isFinite else { continue }
                let denom = (p1.y - p2.y) * (p0.x - p2.x) + (p2.x - p1.x) * (p0.y - p2.y)
                if abs(denom) < 1e-10 { continue }

                let minX = max(0, Int(max(-1, min(p0.x, p1.x, p2.x).rounded(.down))))
                let maxX = min(width - 1, Int(min(W, max(p0.x, p1.x, p2.x).rounded(.up))))
                let minY = max(0, Int(max(-1, min(p0.y, p1.y, p2.y).rounded(.down))))
                let maxY = min(height - 1, Int(min(H, max(p0.y, p1.y, p2.y).rounded(.up))))
                if minX > maxX || minY > maxY { continue }

                for y in minY...maxY {
                    let py = Float(y) + 0.5
                    for x in minX...maxX {
                        let px = Float(x) + 0.5
                        let w0 = ((p1.y - p2.y) * (px - p2.x) + (p2.x - p1.x) * (py - p2.y)) / denom
                        let w1 = ((p2.y - p0.y) * (px - p2.x) + (p0.x - p2.x) * (py - p2.y)) / denom
                        let w2 = 1 - w0 - w1
                        let eps: Float = -1e-4
                        if w0 < eps || w1 < eps || w2 < eps { continue }
                        let i = y * width + x
                        if !cov[i] { coveredCount += 1 }
                        cov[i] = true
                        owner[i] = object
                        isl[i] = island
                        pos[i] = a.position * w0 + b.position * w1 + c.position * w2
                        let nn = a.normal * w0 + b.normal * w1 + c.normal * w2
                        nor[i] = simd_length_squared(nn) > 1e-20 ? simd_normalize(nn) : .zero
                    }
                }
            }
        }

        // Dilate by one texel: edge texels whose centers miss every triangle are still
        // visible on the model (nearest sampling), so give them a neighbor's position.
        var outPos = pos, outNor = nor, outCov = cov, outIsl = isl
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                if cov[i] { continue }
                search: for dy in -1...1 {
                    for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                        let j = ny * width + nx
                        if cov[j] {
                            outPos[i] = pos[j]
                            outNor[i] = nor[j]
                            outCov[i] = true
                            owner[i] = owner[j]
                            outIsl[i] = isl[j]
                            break search
                        }
                    }
                }
            }
        }

        owners = owner
        positions = outPos
        normals = outNor
        covered = outCov
        islands = outIsl
        let tws = coveredCount > 0 ? Float((area / Double(coveredCount)).squareRoot()) : 0.01
        texelWorldSize = tws > 0 ? tws : 0.01
        cellSize = max(texelWorldSize * 4, 1e-5)

        for i in 0..<n where outCov[i] {
            grid[cellKey(outPos[i]), default: []].append(Int32(i))
            coveredIndices.append(Int32(i))
        }
    }

    private func cellKey(_ p: SIMD3<Float>) -> SIMD3<Int32> {
        let q = (p / cellSize).rounded(.down)
        func clampInt(_ v: Float) -> Int32 {
            guard v.isFinite else { return 0 }
            return Int32(max(-1_000_000, min(1_000_000, v)))
        }
        return SIMD3(clampInt(q.x), clampInt(q.y), clampInt(q.z))
    }

    /// Calls `body` with every texel index that might lie within `radius` of `center`.
    func forEachCandidate(near center: SIMD3<Float>, radius: Float, _ body: (Int) -> Void) {
        let lo = cellKey(center - radius)
        let hi = cellKey(center + radius)
        let span = Int64(hi.x - lo.x + 1) * Int64(hi.y - lo.y + 1) * Int64(hi.z - lo.z + 1)
        if span > Int64(grid.count) {
            for i in coveredIndices { body(Int(i)) }
            return
        }
        for z in lo.z...hi.z {
            for y in lo.y...hi.y {
                for x in lo.x...hi.x {
                    if let list = grid[SIMD3(x, y, z)] {
                        for i in list { body(Int(i)) }
                    }
                }
            }
        }
    }
}
