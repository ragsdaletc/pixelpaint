import Foundation
import simd

/// Fill by triangle: picks the mesh triangle under a touch and lists the texels its UV footprint covers.
/// Hard pixels: a texel counts when its center is inside the triangle (edges inclusive).
enum TriangleFill {
    private static let eps: Float = 1e-6

    /// Barycentric weights of `p` in the 2D triangle (a, b, c), or nil when `p` is outside (edges
    /// inclusive) or the triangle has no area.
    private static func barycentric(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>,
                                    _ c: SIMD2<Float>) -> SIMD3<Float>? {
        let d = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
        guard abs(d) > 1e-12 else { return nil }
        let w0 = ((b.y - c.y) * (p.x - c.x) + (c.x - b.x) * (p.y - c.y)) / d
        let w1 = ((c.y - a.y) * (p.x - c.x) + (a.x - c.x) * (p.y - c.y)) / d
        let w2 = 1 - w0 - w1
        guard w0 >= -eps, w1 >= -eps, w2 >= -eps else { return nil }
        return SIMD3(w0, w1, w2)
    }

    private static func corners(_ t: Int, in mesh: MeshData) -> (UInt32, UInt32, UInt32)? {
        guard t >= 0, 3 * t + 2 < mesh.indices.count else { return nil }
        let i0 = mesh.indices[3 * t], i1 = mesh.indices[3 * t + 1], i2 = mesh.indices[3 * t + 2]
        let n = UInt32(mesh.vertices.count)
        guard i0 < n, i1 < n, i2 < n else { return nil }
        return (i0, i1, i2)
    }

    /// Closest point to `p` on the 3D triangle (a, b, c) (Ericson, Real-Time Collision Detection).
    private static func closestPoint(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>,
                                     _ c: SIMD3<Float>) -> SIMD3<Float> {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b
        let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 {
            let denom = d1 - d3
            return denom != 0 ? a + ab * (d1 / denom) : a
        }
        let cp = p - c
        let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 {
            let denom = d2 - d6
            return denom != 0 ? a + ac * (d2 / denom) : a
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
            let denom = (d4 - d3) + (d5 - d6)
            return denom != 0 ? b + (c - b) * ((d4 - d3) / denom) : b
        }
        let sum = va + vb + vc
        guard abs(sum) > 1e-20 else { return a }
        return a + ab * (vb / sum) + ac * (vc / sum)
    }

    /// The triangle (index t: vertices `indices[3t...3t+2]`) of the material whose UV triangle contains
    /// `uv`. With overlapping UVs the one whose 3D point is nearest `position` wins.
    /// `preferring` (the triangle filled last during a drag) is tried first and wins if its UV
    /// triangle contains `uv`, skipping the scan. When no UV triangle contains `uv` (a face whose UVs
    /// collapsed to a line or point can't be hit through UV), the material's triangle whose 3D closest
    /// point is nearest `position` is returned. A face that grew from an edge has its UVs collapsed onto
    /// the texels of the face beside it, so one of those at `uv` wins when it's nearer.
    /// UV-only input has no depth to disambiguate overlaps. Take the first hit and
    /// never fall back to the nearest surface outside a UV island.
    static func triangle(in mesh: MeshData, material: Int, uv: SIMD2<Float>, position: SIMD3<Float>? = nil,
                         preferring: Int? = nil, object: Int? = nil) -> Int? {
        if let t = preferring, let (i0, i1, i2) = corners(t, in: mesh),
           materialIndex(ofTriangle: t, in: mesh) == material,
           let w = barycentric(uv, mesh.vertices[Int(i0)].uv, mesh.vertices[Int(i1)].uv, mesh.vertices[Int(i2)].uv) {
            guard let position else { return t }
            let a = mesh.vertices[Int(i0)].position, b = mesh.vertices[Int(i1)].position, c = mesh.vertices[Int(i2)].position
            let size = max(simd_length_squared(b - a), simd_length_squared(c - a))
            if simd_length_squared(a * w.x + b * w.y + c * w.z - position) < size * 1e-6 { return t }
        }
        var best: Int?
        var bestDistance = Float.greatestFiniteMagnitude
        var nearest: Int?
        var nearestDistance = Float.greatestFiniteMagnitude
        var grown: Int?
        var grownDistance = Float.greatestFiniteMagnitude
        for sub in mesh.submeshes where sub.materialIndex == material {
            if let object, mesh.owner(sub) != object { continue }
            let first = sub.indexStart / 3
            let end = (sub.indexStart + sub.indexCount) / 3
            guard first < end else { continue }
            for t in first..<end {
                guard let (i0, i1, i2) = corners(t, in: mesh) else { continue }
                let v0 = mesh.vertices[Int(i0)], v1 = mesh.vertices[Int(i1)], v2 = mesh.vertices[Int(i2)]
                if let w = barycentric(uv, v0.uv, v1.uv, v2.uv) {
                    guard let position else { return t }
                    let point = v0.position * w.x + v1.position * w.y + v2.position * w.z
                    let d = simd_length_squared(point - position)
                    if d < bestDistance {
                        bestDistance = d
                        best = t
                    }
                } else if let position {
                    let onto = collapsed(v0.uv, v1.uv, v2.uv, at: uv)
                    guard onto || best == nil else { continue }
                    let d = simd_length_squared(closestPoint(position, v0.position, v1.position, v2.position) - position)
                    if onto, d < grownDistance {
                        grownDistance = d
                        grown = t
                    }
                    if d < nearestDistance {
                        nearestDistance = d
                        nearest = t
                    }
                }
            }
        }
        if let grown, grownDistance < bestDistance { return grown }
        return best ?? nearest
    }

    /// The triangle that sits where `t` lands when reflected, facing the reflected way, or nil if the
    /// surface isn't there. `ranges` are the index ranges that may be painted, with their material.
    static func mirrored(_ t: Int, in mesh: MeshData, _ frame: MirrorFrame, _ axes: [Int],
                         among ranges: [(material: Int, range: Range<Int>)]) -> (material: Int, triangle: Int)? {
        mirrored(t, in: mesh, frame, PaintCopy(mirror: axes), among: ranges)
    }

    static func mirrored(_ t: Int, in mesh: MeshData, _ frame: MirrorFrame, _ axes: PaintCopy,
                         among ranges: [(material: Int, range: Range<Int>)]) -> (material: Int, triangle: Int)? {
        guard let (i0, i1, i2) = corners(t, in: mesh) else { return nil }
        let a = mesh.vertices[Int(i0)].position, b = mesh.vertices[Int(i1)].position, c = mesh.vertices[Int(i2)].position
        let normal = simd_cross(b - a, c - a)
        guard simd_length_squared(normal) > 0 else { return nil }
        let goal = frame.point((a + b + c) / 3, axes)
        let facing = frame.direction(simd_normalize(normal), axes)
        let reach = 0.1 * max(simd_length(b - a), simd_length(c - a), simd_length(c - b))
        var best: (material: Int, triangle: Int)?
        var nearest = reach * reach
        for (material, range) in ranges {
            for first in stride(from: range.lowerBound, to: range.upperBound - 2, by: 3) {
                let p = mesh.vertices[Int(mesh.indices[first])].position
                let q = mesh.vertices[Int(mesh.indices[first + 1])].position
                let r = mesh.vertices[Int(mesh.indices[first + 2])].position
                let cross = simd_cross(q - p, r - p)
                let length = simd_length(cross)
                // Its plane alone rules out most triangles.
                guard length > 0, simd_dot(cross, facing) > 0.5 * length,
                      abs(simd_dot(cross, goal - p)) <= reach * length else { continue }
                let d = simd_length_squared(closestPoint(goal, p, q, r) - goal)
                if d < nearest { nearest = d; best = (material, first / 3) }
            }
        }
        return best
    }

    /// Whether the UVs have no area and `uv` lies on them.
    private static func collapsed(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, at uv: SIMD2<Float>) -> Bool {
        let area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)
        guard abs(area) <= 1e-12 else { return false }
        let lo = simd_min(a, simd_min(b, c)) - 1e-4, hi = simd_max(a, simd_max(b, c)) + 1e-4
        return uv.x >= lo.x && uv.y >= lo.y && uv.x <= hi.x && uv.y <= hi.y
    }

    private static func materialIndex(ofTriangle t: Int, in mesh: MeshData) -> Int? {
        let index = 3 * t
        return mesh.submeshes.first { index >= $0.indexStart && index < $0.indexStart + $0.indexCount }?.materialIndex
    }

    /// Texel indices (`y * width + x`) whose centers lie inside the triangle's UV footprint, edges
    /// inclusive. A triangle that covers no center (tiny or zero area) gives the one texel under its UV
    /// centroid.
    static func texels(ofTriangle t: Int, in mesh: MeshData, width: Int, height: Int) -> [Int] {
        guard width > 0, height > 0, let (i0, i1, i2) = corners(t, in: mesh) else { return [] }
        let a = mesh.vertices[Int(i0)].uv, b = mesh.vertices[Int(i1)].uv, c = mesh.vertices[Int(i2)].uv
        let w = Float(width), h = Float(height)
        let minX = min(a.x, b.x, c.x) * w, maxX = max(a.x, b.x, c.x) * w
        let minY = min(a.y, b.y, c.y) * h, maxY = max(a.y, b.y, c.y) * h
        // Centers are at (x + 0.5): x ranges from minX - 0.5 up to maxX - 0.5.
        let x0 = max(0, Int((minX - 0.5 - 1e-4).rounded(.up)))
        let x1 = min(width - 1, Int((maxX - 0.5 + 1e-4).rounded(.down)))
        let y0 = max(0, Int((minY - 0.5 - 1e-4).rounded(.up)))
        let y1 = min(height - 1, Int((maxY - 0.5 + 1e-4).rounded(.down)))
        var list: [Int] = []
        if x0 <= x1, y0 <= y1 {
            for y in y0...y1 {
                for x in x0...x1 {
                    let p = SIMD2((Float(x) + 0.5) / w, (Float(y) + 0.5) / h)
                    if barycentric(p, a, b, c) != nil { list.append(y * width + x) }
                }
            }
        }
        if list.isEmpty {
            let centroid = (a + b + c) / 3
            let cx = min(width - 1, max(0, Int((centroid.x * w).rounded(.down))))
            let cy = min(height - 1, max(0, Int((centroid.y * h).rounded(.down))))
            list = [cy * width + cx]
        }
        return list
    }
}
