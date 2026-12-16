import Foundation

/// Which texels a square or round brush stamp covers.
enum Footprint {
    /// Offsets from the stamp's top-left origin (as `Painter.stampSquare` computes it).
    /// With rotation 0 this is the full size × size block; a rotated square keeps texels whose
    /// centers fall inside it. Round brushes ignore rotation.
    static func square(size: Int, rotation: Float, round: Bool) -> [SIMD2<Int>] {
        guard size > 1 else { return [SIMD2(0, 0)] }
        let half = Float(size) / 2
        var out: [SIMD2<Int>] = []
        if round && size > 2 {
            for j in 0..<size {
                for i in 0..<size {
                    let dx = Float(i) + 0.5 - half, dy = Float(j) + 0.5 - half
                    if dx * dx + dy * dy <= half * half { out.append(SIMD2(i, j)) }
                }
            }
            return out
        }
        // Snap near-multiples of 90° to exact so quarter turns give the plain square.
        let quarter = Float.pi / 2
        let turns = (rotation / quarter).rounded()
        let r = abs(rotation - turns * quarter) < 1e-3 ? 0 : rotation
        if r == 0 {
            for j in 0..<size { for i in 0..<size { out.append(SIMD2(i, j)) } }
            return out
        }
        let c = cos(r), s = sin(r)
        let reach = Int((half * 1.5).rounded(.up))
        let eps: Float = 1e-4
        for j in -reach..<(size + reach) {
            for i in -reach..<(size + reach) {
                let dx = Float(i) + 0.5 - half, dy = Float(j) + 0.5 - half
                let lx = dx * c + dy * s, ly = -dx * s + dy * c
                if abs(lx) <= half - eps && abs(ly) <= half - eps { out.append(SIMD2(i, j)) }
            }
        }
        return out
    }
}
