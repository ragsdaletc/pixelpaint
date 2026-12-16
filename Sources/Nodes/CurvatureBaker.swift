import simd

/// Curvature from the position map's normals: where neighboring surface points lean away
/// from each other the surface is convex (above 0.5), where they lean together it is
/// concave (below 0.5), flat is 0.5. Neighbors are found in 3D, so it crosses UV seams.
enum CurvatureBaker {
    static func bake(_ pm: PositionMap) -> [Float] {
        let n = pm.width * pm.height
        var out = [Float](repeating: 0.5, count: n)
        let radius = 2.5 * pm.texelWorldSize
        guard radius > 0 else { return out }
        let positions = pm.positions
        let normals = pm.normals
        let covered = pm.covered

        for i in 0..<n where covered[i] {
            let pi = positions[i]
            let ni = normals[i]
            var sum: Float = 0
            var count = 0
            pm.forEachCandidate(near: pi, radius: radius) { j in
                if j == i || !covered[j] { return }
                let d = positions[j] - pi
                let len = simd_length(d)
                if len < 1e-9 || len > radius { return }
                let dir = d / len
                sum += simd_dot(normals[j] - ni, dir)
                count += 1
            }
            if count > 0 {
                let avg = sum / Float(count)
                out[i] = min(max(0.5 + avg, 0), 1)
            }
        }
        return out
    }
}
