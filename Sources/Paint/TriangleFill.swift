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

    /// The triangle (index t: vertices `indices[3t...3t+2]`) of the material whose UV triangle contains
    /// `uv`. With overlapping UVs the one whose 3D point is nearest `position` wins.
    static func triangle(in mesh: MeshData, material: Int, uv: SIMD2<Float>, position: SIMD3<Float>) -> Int? {
        var best: Int?
        var bestDistance = Float.greatestFiniteMagnitude
        for sub in mesh.submeshes where sub.materialIndex == material {
            let first = sub.indexStart / 3
            let end = (sub.indexStart + sub.indexCount) / 3
            guard first < end else { continue }
            for t in first..<end {
                guard let (i0, i1, i2) = corners(t, in: mesh) else { continue }
                let v0 = mesh.vertices[Int(i0)], v1 = mesh.vertices[Int(i1)], v2 = mesh.vertices[Int(i2)]
                guard let w = barycentric(uv, v0.uv, v1.uv, v2.uv) else { continue }
                let point = v0.position * w.x + v1.position * w.y + v2.position * w.z
                let d = simd_length_squared(point - position)
                if d < bestDistance {
                    bestDistance = d
                    best = t
                }
            }
        }
        return best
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
