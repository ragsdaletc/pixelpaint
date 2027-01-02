import Foundation
import simd

/// Quick ambient occlusion: render the whole model as small depth maps from many directions
/// (on the CPU), then for each texel count how many of those directions can see it,
/// weighted by how much they face the surface.
enum AOBaker {
    static func bake(mesh: MeshData, positionMap pm: PositionMap, levels: Int,
                     directions count: Int = 48, resolution res: Int = 192) -> [UInt8] {
        let n = pm.width * pm.height
        var out = [UInt8](repeating: 255, count: n)
        guard !mesh.vertices.isEmpty, mesh.indices.count >= 3 else { return out }

        var visible = [Float](repeating: 0, count: n)
        var total = [Float](repeating: 0, count: n)
        depthViews(mesh:mesh,count:count,res:res) { view,depth in
            let bias = max(view.pixel * 1.5, pm.texelWorldSize * 1.5)
            let d = view.d
            // Visibility of each texel from this direction.
            let width = pm.width
            total.withUnsafeMutableBufferPointer { total in
                visible.withUnsafeMutableBufferPointer { visible in
                    depth.withUnsafeBufferPointer { depth in
                        let all = total.baseAddress!, seen = visible.baseAddress!
                        DispatchQueue.concurrentPerform(iterations: pm.height) { y in
                            for i in y * width..<(y + 1) * width {
                                guard let (place, nrm) = pm.spot(i) else { continue }
                                let w = simd_dot(nrm, d)
                                if w <= 0 { continue }
                                all[i] += w
                                let q = view.project(place + nrm * bias)
                                let px = min(res - 1, max(0, Int(q.x))), py = min(res - 1, max(0, Int(q.y)))
                                let occ = depth[py * res + px]
                                if q.z >= occ - bias { seen[i] += w }
                            }
                        }
                    }
                }
            }
        }

        let steps = Float(max(2, levels) - 1)
        for i in 0..<n where pm.isCovered(i) {
            let ao = total[i] > 0 ? visible[i] / total[i] : 1
            // Lift slightly so open surfaces read as fully white despite depth-map error.
            let v = min(1, max(0, ao * 1.15))
            let q = (v * steps).rounded() / steps
            out[i] = UInt8(q * 255)
        }
        return out
    }

    struct DepthView {
        let center:SIMD3<Float>
        let radius:Float
        let res:Int
        let u,v,d:SIMD3<Float>
        let pixel:Float
        func project(_ p:SIMD3<Float>)->SIMD3<Float> {
            let q = p - center
            return SIMD3((simd_dot(q, u) / radius * 0.5 + 0.5) * Float(res),
                         (simd_dot(q, v) / radius * 0.5 + 0.5) * Float(res),
                         simd_dot(q, d))
        }
    }

    static func depthViews(mesh:MeshData,count:Int,res:Int,visit:(DepthView,[Float])->Void) {
        let b = mesh.bounds()
        let center = (b.min + b.max) * 0.5
        let radius = max(simd_length(b.max - b.min) * 0.5, 1e-4)
        let pixel = 2 * radius / Float(res)

        var depth = [Float](repeating: -.infinity, count: res * res)

        for k in 0..<count {
            // Evenly spread directions (Fibonacci sphere).
            let fy = 1 - (Float(k) + 0.5) / Float(count) * 2
            let r = (1 - fy * fy).squareRoot()
            let phi = Float(k) * 2.39996323
            let d = SIMD3<Float>(cos(phi) * r, fy, sin(phi) * r)
            let helper: SIMD3<Float> = abs(d.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)
            let u = simd_normalize(simd_cross(helper, d))
            let v = simd_cross(d, u)

            let view = DepthView(center:center,radius:radius,res:res,u:u,v:v,d:d,pixel:pixel)
            @inline(__always) func project(_ p: SIMD3<Float>) -> SIMD3<Float> {
                view.project(p)
            }

            // Depth map: for each pixel, the surface nearest the viewer looking down -d.
            for i in depth.indices { depth[i] = -.infinity }
            var t = 0
            while t + 2 < mesh.indices.count {
                let a = project(mesh.vertices[Int(mesh.indices[t])].position)
                let bq = project(mesh.vertices[Int(mesh.indices[t + 1])].position)
                let c = project(mesh.vertices[Int(mesh.indices[t + 2])].position)
                t += 3
                let den = (bq.y - c.y) * (a.x - c.x) + (c.x - bq.x) * (a.y - c.y)
                if abs(den) < 1e-12 { continue }
                let x0 = max(0, Int(min(a.x, bq.x, c.x).rounded(.down)))
                let x1 = min(res - 1, Int(max(a.x, bq.x, c.x).rounded(.up)))
                let y0 = max(0, Int(min(a.y, bq.y, c.y).rounded(.down)))
                let y1 = min(res - 1, Int(max(a.y, bq.y, c.y).rounded(.up)))
                if x0 > x1 || y0 > y1 { continue }
                for py in y0...y1 {
                    let fy = Float(py) + 0.5
                    for px in x0...x1 {
                        let fx = Float(px) + 0.5
                        let w0 = ((bq.y - c.y) * (fx - c.x) + (c.x - bq.x) * (fy - c.y)) / den
                        let w1 = ((c.y - a.y) * (fx - c.x) + (a.x - c.x) * (fy - c.y)) / den
                        let w2 = 1 - w0 - w1
                        if w0 < 0 || w1 < 0 || w2 < 0 { continue }
                        let z = a.z * w0 + bq.z * w1 + c.z * w2
                        let i = py * res + px
                        if z > depth[i] { depth[i] = z }
                    }
                }
            }

            visit(view,depth)
        }
    }
}
