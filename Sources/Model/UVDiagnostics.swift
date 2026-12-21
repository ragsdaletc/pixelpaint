import Foundation
import simd

enum UVInspection: String, CaseIterable {
    case layout = "Layout", texture = "Texture", checker = "Checker", stretch = "Stretch", overlap = "Overlap"
}

private struct UVTriangle {
    let id: Int
    let p: [UVPoint]
    let lo, hi: UVPoint
    init(_ t: Int, _ uv: [UVPoint]) {
        id = t
        let i = t*3
        p = [uv[i],uv[i+1],uv[i+2]]
        lo = simd_min(simd_min(p[0],p[1]),p[2])
        hi = simd_max(simd_max(p[0],p[1]),p[2])
    }

    // Zero-area contact along a shared side is valid.
    func separated(from other: UVTriangle) -> Bool {
        for i in 0..<3 {
            let a = p[i], edge = p[(i+1)%3]-a
            let z = uvCross(edge,p[(i+2)%3]-a)
            let x = uvCross(edge,other.p[0]-a)
            let y = uvCross(edge,other.p[1]-a)
            let w = uvCross(edge,other.p[2]-a)
            let tolerance = abs(z)*0.000001
            if min(max(0,z),max(x,y,w))-max(min(0,z),min(x,y,w)) <= tolerance { return true }
        }
        return false
    }
}

extension UVChart {
    func overlaps(_ uv: [UVPoint], visible: [Int]? = nil) -> Set<Int> {
        let sorted = (visible ?? triangles).map { UVTriangle($0,uv) }.sorted { $0.lo.x < $1.lo.x }
        var active = [UVTriangle](), hits = Set<Int>()
        for t in sorted {
            active.removeAll { $0.hi.x <= t.lo.x }
            for other in active where other.hi.y > t.lo.y && other.lo.y < t.hi.y {
                if hits.contains(t.id) && hits.contains(other.id) { continue }
                if !t.separated(from:other) && !other.separated(from:t) {
                    hits.insert(t.id)
                    hits.insert(other.id)
                }
            }
            active.append(t)
        }
        return hits
    }

    // Shape distortion from the two columns of the local texture Jacobian.
    func distortion(_ t: Int, _ uv: [UVPoint]) -> Float {
        let i = 3*t
        let ab = position(i+1)-position(i), ac = position(i+2)-position(i)
        let length = simd_length(ab), area = simd_length(simd_cross(ab,ac))
        guard length > 0, area > 0 else { return 1 }
        let x = (uv[i+1]-uv[i])/length
        let y = (uv[i+2]-uv[i]-x*(simd_dot(ab,ac)/length))*(length/area)
        let sum = simd_length_squared(x)+simd_length_squared(y)
        guard sum > 0 else { return 1 }
        return sqrt(max(0,1-min(1,2*abs(uvCross(x,y))/sum)))
    }
}
