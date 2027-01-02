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

    /// The same texels row by row. `top` is the first row's offset.
    static func rows(size: Int, rotation: Float, round: Bool) -> (top: Int, rows: [Range<Int>]) {
        guard size > 1 else { return (0, [0..<1]) }
        let half = Float(size) / 2
        if round && size > 2 {
            return (0, (0..<size).map { j in
                let dy = Float(j) + 0.5 - half
                return middle(0..<size) { i in
                    let dx = Float(i) + 0.5 - half
                    return dx * dx + dy * dy <= half * half
                }
            })
        }
        let quarter = Float.pi / 2, turns = (rotation / quarter).rounded()
        let r = abs(rotation - turns * quarter) < 1e-3 ? 0 : rotation
        if r == 0 { return (0, [Range<Int>](repeating: 0..<size, count: size)) }
        let c = cos(r), s = sin(r), reach = Int((half * 1.5).rounded(.up)), eps: Float = 1e-4
        return (-reach, (-reach..<(size + reach)).map { j in
            let dy = Float(j) + 0.5 - half
            return middle(-reach..<(size + reach)) { i in
                let dx = Float(i) + 0.5 - half
                let lx = dx * c + dy * s, ly = -dx * s + dy * c
                return abs(lx) <= half - eps && abs(ly) <= half - eps
            }
        })
    }

    /// The part between the first and last that are inside.
    private static func middle(_ all: Range<Int>, _ inside: (Int) -> Bool) -> Range<Int> {
        guard let first = all.first(where: inside), let last = all.last(where: inside) else { return 0..<0 }
        return first..<last + 1
    }
}
