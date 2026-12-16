import simd

/// Which way the shading brush moves along the palette.
/// The palette is a ramp in listed order: first = dark end, last = light end.
enum ShadeDirection: String {
    case lighten, darken

    var label: String { self == .lighten ? "Lighten" : "Darken" }
    var toggled: ShadeDirection { self == .lighten ? .darken : .lighten }
}

/// One shading step for a pixel along a palette ramp.
enum ShadeStep {
    /// The pixel after one step, or nil when there's nothing to shade (transparent pixel or
    /// a ramp shorter than two colors). A pixel already on the ramp moves one entry (clamped
    /// at the ends; repeated colors count at their first occurrence). A pixel off the ramp
    /// snaps to the nearest ramp color in OKLab and doesn't step further. Alpha is kept.
    static func next(_ current: SIMD4<UInt8>, ramp: [RGB8], direction: ShadeDirection) -> SIMD4<UInt8>? {
        guard current.w > 0, ramp.count >= 2 else { return nil }
        let c = RGB8(current)
        let target: RGB8
        if let i = ramp.firstIndex(of: c) {
            let j = direction == .lighten ? min(ramp.count - 1, i + 1) : max(0, i - 1)
            target = ramp[j]
        } else {
            let labs = ramp.map { OKLab.from($0) }
            target = ramp[nearestIndex(OKLab.from(c), in: labs)]
        }
        return SIMD4(target.r, target.g, target.b, current.w)
    }

    /// Index of the closest entry; ties go to the lower index.
    static func nearestIndex(_ p: SIMD3<Float>, in labs: [SIMD3<Float>]) -> Int {
        var best = 0
        var bestD = Float.greatestFiniteMagnitude
        for (i, q) in labs.enumerated() {
            let d = simd_distance_squared(p, q)
            if d < bestD {
                bestD = d
                best = i
            }
        }
        return best
    }
}
