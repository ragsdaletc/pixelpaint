import Foundation
import simd

/// Triangles sorted into a tree of boxes, to find quickly what a line hits. It never changes once it's made,
/// so any number of threads can use it.
final class RayScene {
    struct Hit {
        var distance: Float
        /// Which of the triangles passed in.
        var triangle: Int
        /// The weights of its second and third corners.
        var second: Float
        var third: Float
        fileprivate var place: Int
    }

    private struct Node {
        var low: SIMD3<Float>
        var high: SIMD3<Float>
        /// A leaf's first triangle, or where the second half starts. The first half is the next node.
        var start: Int32
        /// 0 for a node with two halves.
        var count: Int32
    }

    private struct Triangle {
        var corner: SIMD3<Float>
        var first: SIMD3<Float>
        var second: SIMD3<Float>
        var id: Int32
    }

    private let nodes: UnsafeMutablePointer<Node>
    private let triangles: UnsafeMutablePointer<Triangle>
    private let nodeCount: Int
    let count: Int
    private static let leaf = 4

    /// `corners`: three for each triangle.
    init(_ corners: [SIMD3<Float>]) {
        let total = corners.count / 3
        var list = [Triangle](), centers = [SIMD3<Float>]()
        list.reserveCapacity(total)
        centers.reserveCapacity(total)
        for i in 0..<total {
            let a = corners[i * 3], b = corners[i * 3 + 1], c = corners[i * 3 + 2]
            let sum = a + b + c
            guard sum.x.isFinite, sum.y.isFinite, sum.z.isFinite, simd_length_squared(simd_cross(b - a, c - a)) > 0 else { continue }
            list.append(Triangle(corner: a, first: b - a, second: c - a, id: Int32(i)))
            centers.append(sum / 3)
        }
        count = list.count
        var order = [Int32](0..<Int32(count))
        var made = [Node]()
        made.reserveCapacity(max(1, count))
        if count > 0 { RayScene.split(0..<count, &order, list, centers, &made) }
        nodeCount = made.count
        nodes = .allocate(capacity: max(1, made.count))
        nodes.initialize(from: made, count: made.count)
        triangles = .allocate(capacity: max(1, count))
        for (k, i) in order.enumerated() { (triangles + k).initialize(to: list[Int(i)]) }
    }

    /// Square to the triangle that was hit, on the side `near` is on.
    func flat(_ hit: Hit, near: SIMD3<Float>) -> SIMD3<Float> {
        let t = triangles[hit.place], c = simd_cross(t.first, t.second), size = simd_length(c)
        guard size > 0 else { return near }
        return simd_dot(c, near) < 0 ? -c / size : c / size
    }

    deinit {
        nodes.deallocate()
        triangles.deallocate()
    }

    private static func split(_ range: Range<Int>, _ order: inout [Int32], _ list: [Triangle], _ centers: [SIMD3<Float>],
                              _ made: inout [Node]) {
        var low = SIMD3<Float>(repeating: .infinity), high = -low, from = low, to = -low
        for k in range {
            let i = Int(order[k]), t = list[i]
            let b = t.corner + t.first, c = t.corner + t.second
            low = simd_min(low, simd_min(t.corner, simd_min(b, c)))
            high = simd_max(high, simd_max(t.corner, simd_max(b, c)))
            from = simd_min(from, centers[i])
            to = simd_max(to, centers[i])
        }
        let here = made.count
        made.append(Node(low: low, high: high, start: Int32(range.lowerBound), count: Int32(range.count)))
        if range.count <= leaf { return }
        let size = to - from
        let axis = size.x >= max(size.y, size.z) ? 0 : (size.y >= size.z ? 1 : 2)
        let middle = (from[axis] + to[axis]) / 2
        var mid = range.lowerBound
        for k in range where centers[Int(order[k])][axis] < middle {
            if k != mid { order.swapAt(k, mid) }
            mid += 1
        }
        // Uneven halves make a deep tree. Halfway through the sorted list never does.
        if min(mid - range.lowerBound, range.upperBound - mid) < range.count / 8 || mid == range.lowerBound || mid == range.upperBound {
            order[range].sort { centers[Int($0)][axis] < centers[Int($1)][axis] }
            mid = range.lowerBound + range.count / 2
        }
        split(range.lowerBound..<mid, &order, list, centers, &made)
        made[here].start = Int32(made.count)
        made[here].count = 0
        split(mid..<range.upperBound, &order, list, centers, &made)
    }

    /// The nearest triangle along a line, up to `limit` away. `facing`: only triangles that show their front to where it starts.
    /// `any`: whichever is found first will do.
    func hit(from origin: SIMD3<Float>, along way: SIMD3<Float>, limit: Float, facing: Bool = false, any: Bool = false) -> Hit? {
        guard nodeCount > 0 else { return nil }
        var best = Hit(distance: limit, triangle: -1, second: 0, third: 0, place: 0)
        // Never zero, so nothing below is zero times infinity.
        func safe(_ v: Float) -> Float { abs(v) < 1e-20 ? (v < 0 ? -1e20 : 1e20) : 1 / v }
        let inverse = SIMD3(safe(way.x), safe(way.y), safe(way.z))
        return withUnsafeTemporaryAllocation(of: Int32.self, capacity: 128) { stack -> Hit? in
            var top = 0, at: Int32 = 0
            while true {
                let node = nodes[Int(at)]
                let a = (node.low - origin) * inverse, b = (node.high - origin) * inverse
                let near = simd_reduce_max(simd_min(a, b)), far = simd_reduce_min(simd_max(a, b))
                if max(near, 0) <= min(far * 1.000001, best.distance) {
                    if node.count == 0 {
                        if top < 128 {
                            stack[top] = node.start
                            top += 1
                        }
                        at += 1
                        continue
                    }
                    for k in Int(node.start)..<Int(node.start + node.count) {
                        let t = triangles[k]
                        let p = simd_cross(way, t.second), det = simd_dot(t.first, p)
                        if det == 0 || (facing && det < 0) { continue }
                        let inv = 1 / det, s = origin - t.corner
                        let u = simd_dot(s, p) * inv
                        // A little over the edge, so no line slips between two triangles.
                        if !(u >= -1e-5 && u <= 1.00001) { continue }
                        let q = simd_cross(s, t.first), v = simd_dot(way, q) * inv
                        if !(v >= -1e-5 && u + v <= 1.00001) { continue }
                        let d = simd_dot(t.second, q) * inv
                        if d >= 0 && d < best.distance {
                            best = Hit(distance: d, triangle: Int(t.id), second: u, third: v, place: k)
                            if any { return best }
                        }
                    }
                }
                if top == 0 { break }
                top -= 1
                at = stack[top]
            }
            return best.triangle < 0 ? nil : best
        }
    }
}
