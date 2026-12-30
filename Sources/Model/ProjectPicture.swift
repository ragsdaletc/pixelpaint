import UIKit
import simd

/// A small picture of a project, drawn without the GPU so it can be made while nothing is on screen.
enum ProjectPicture {
    /// What one dot of the picture shows.
    struct Spot: Equatable {
        var material: Int
        var uv: SIMD2<Float>
        var light: Float
    }

    static let width = 256
    static let height = 192

    /// Which part of the model each dot shows, seen from the front, a little to the side and above.
    static func trace(_ mesh: MeshData, width: Int = width, height: Int = height) -> [Spot?] {
        var spots = [Spot?](repeating: nil, count: width * height)
        guard !mesh.indices.isEmpty, width > 0, height > 0 else { return spots }
        let forward = simd_normalize(SIMD3<Float>(-0.52, -0.42, -0.74))
        let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))
        let up = simd_cross(right, forward)
        let sun = simd_normalize(up * 0.7 - right * 0.35 - forward * 0.8)

        var hidden = Set(mesh.objects.filter { $0.hidden }.map { $0.id })
        for _ in mesh.objects {
            let more = mesh.objects.filter { item in
                !hidden.contains(item.id) && item.parent.map { hidden.contains($0) } == true
            }
            if more.isEmpty { break }
            hidden.formUnion(more.map { $0.id })
        }
        let skipped = mesh.objects.filter { hidden.contains($0.id) }.map { $0.indices }

        // x and y on the picture, z toward the viewer.
        let seen = mesh.vertices.map { v in
            SIMD3<Float>(simd_dot(v.position, right), simd_dot(v.position, up), -simd_dot(v.position, forward))
        }
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        for sub in mesh.submeshes {
            for k in stride(from: sub.indexStart, to: sub.indexStart + sub.indexCount, by: 1) {
                if skipped.contains(where: { $0.contains(k) }) { continue }
                let p = seen[Int(mesh.indices[k])]
                lo = simd_min(lo, SIMD2(p.x, p.y))
                hi = simd_max(hi, SIMD2(p.x, p.y))
            }
        }
        guard lo.x <= hi.x else { return spots }
        let size = simd_max(hi - lo, SIMD2<Float>(repeating: 1e-6))
        let scale = min(Float(width) * 0.84 / size.x, Float(height) * 0.84 / size.y)
        let middle = (lo + hi) / 2
        let screen = seen.map { p in
            SIMD3<Float>(Float(width) / 2 + (p.x - middle.x) * scale, Float(height) / 2 - (p.y - middle.y) * scale, p.z)
        }

        var depth = [Float](repeating: -.greatestFiniteMagnitude, count: width * height)
        for sub in mesh.submeshes {
            for k in stride(from: sub.indexStart, to: sub.indexStart + sub.indexCount - 2, by: 3) {
                if skipped.contains(where: { $0.contains(k) }) { continue }
                let i = Int(mesh.indices[k]), j = Int(mesh.indices[k + 1]), l = Int(mesh.indices[k + 2])
                let a = screen[i], b = screen[j], c = screen[l]
                let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
                guard abs(area) > 1e-8 else { continue }
                let x0 = max(0, Int(min(a.x, b.x, c.x).rounded(.down))), x1 = min(width - 1, Int(max(a.x, b.x, c.x).rounded(.up)))
                let y0 = max(0, Int(min(a.y, b.y, c.y).rounded(.down))), y1 = min(height - 1, Int(max(a.y, b.y, c.y).rounded(.up)))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 {
                    for x in x0...x1 {
                        let px = Float(x) + 0.5, py = Float(y) + 0.5
                        let v = ((px - a.x) * (c.y - a.y) - (py - a.y) * (c.x - a.x)) / area
                        let w = ((b.x - a.x) * (py - a.y) - (b.y - a.y) * (px - a.x)) / area
                        let u = 1 - v - w
                        guard u >= 0, v >= 0, w >= 0 else { continue }
                        let z = a.z * u + b.z * v + c.z * w
                        let at = y * width + x
                        guard z > depth[at] else { continue }
                        depth[at] = z
                        var n = mesh.vertices[i].normal * u + mesh.vertices[j].normal * v + mesh.vertices[l].normal * w
                        if simd_dot(n, forward) > 0 { n = -n }
                        let length = simd_length(n)
                        let light: Float = length > 1e-6 ? max(0, simd_dot(n / length, sun)) : 0.5
                        spots[at] = Spot(material: sub.materialIndex,
                                         uv: mesh.vertices[i].uv * u + mesh.vertices[j].uv * v + mesh.vertices[l].uv * w,
                                         light: light)
                    }
                }
            }
        }
        return spots
    }

    /// Colors the traced dots with what is painted. Main thread: it reads the layers.
    static func bytes(_ spots: [Spot?], materials: [PaintMaterial]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: spots.count * 4)
        for (i, spot) in spots.enumerated() {
            guard let spot else { continue }
            var color = SIMD3<Float>(repeating: 0.6)
            if materials.indices.contains(spot.material) {
                let m = materials[spot.material]
                let u = spot.uv - spot.uv.rounded(.down)
                guard u.x.isFinite, u.y.isFinite else { continue }
                let c = m.displayValue(.baseColor, min(m.width - 1, Int(u.x * Float(m.width))),
                                       min(m.height - 1, Int(u.y * Float(m.height))))
                color = SIMD3(c.x, c.y, c.z)
            }
            let lit = color * (0.45 + 0.65 * spot.light)
            for k in 0..<3 { out[i * 4 + k] = UInt8(max(0, min(255, (lit[k] * 255).rounded()))) }
            out[i * 4 + 3] = 255
        }
        return out
    }

    static func image(_ bytes: [UInt8], width: Int = width, height: Int = height) -> UIImage? {
        guard bytes.count == width * height * 4, let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
