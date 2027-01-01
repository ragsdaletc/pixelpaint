import Foundation
import simd

/// How a stamp fades toward its edge on a Smooth material. Lengths are in texels.
struct BrushEdge {
    /// Everything up to `inner` is painted in full, and nothing past `outer`.
    let inner: Float, outer: Float

    /// `hardness` is from 0 to 1. Even the hardest edge is smoothed over one texel.
    init(radius: Float, hardness: Float) {
        inner = max(0, radius - 0.5) * hardness
        outer = radius + 0.5
    }

    @inline(__always) func fade(_ distance: Float) -> Float {
        if distance <= inner { return 1 }
        if distance >= outer { return 0 }
        let t = (distance - inner) / (outer - inner)
        return 1 - t * t * (3 - 2 * t)
    }

    /// How far `p` is from the line between the origin and `back`.
    @inline(__always) static func distance(_ p: SIMD2<Float>, _ back: SIMD2<Float>) -> Float {
        let long = simd_length_squared(back)
        guard long > 0 else { return simd_length(p) }
        return simd_length(p - back * min(1, max(0, simd_dot(p, back) / long)))
    }

    /// The same for a square brush: half the side of the square around that line that just reaches `p`.
    static func side(_ p: SIMD2<Float>, _ back: SIMD2<Float>) -> Float {
        var best = min(simd_reduce_max(simd_abs(p)), simd_reduce_max(simd_abs(p - back)))
        func attempt(_ top: Float, _ bottom: Float) {
            guard bottom != 0 else { return }
            let t = top / bottom
            if t > 0, t < 1 { best = min(best, simd_reduce_max(simd_abs(p - back * t))) }
        }
        guard back != .zero else { return best }
        attempt(p.x, back.x)
        attempt(p.y, back.y)
        attempt(p.x - p.y, back.x - back.y)
        attempt(p.x + p.y, back.x + back.y)
        return best
    }
}

/// A brush tip that's read between its pixels, with smaller versions for small brushes.
final class TipPicture {
    private var levels: [(side: Int, values: [Float])] = []

    init(_ tip: BrushTip) {
        let data = tip.detail ?? tip.pixels
        var side = Int(Double(data.count).squareRoot())
        var values = data.map { Float($0) / 255 }
        guard side > 0, side * side == values.count else { return }
        levels.append((side, values))
        while side > 1 {
            let half = side / 2
            var next = [Float](repeating: 0, count: half * half)
            for y in 0..<half {
                for x in 0..<half {
                    let i = y * 2 * side + x * 2
                    let upper = values[i] + values[i + 1], lower = values[i + side] + values[i + side + 1]
                    next[y * half + x] = (upper + lower) / 4
                }
            }
            (side, values) = (half, next)
            levels.append((side, values))
        }
    }

    /// The version whose pixels are closest in size to the texels of a brush this wide.
    func level(_ size: Float) -> Int {
        guard let first = levels.first else { return 0 }
        let times = log2(max(1, Float(first.side) / max(1, size)))
        return min(levels.count - 1, Int(times.rounded()))
    }

    /// Coordinates are centered and normalized to the brush radius, as in BrushTip.sample.
    func sample(_ p: SIMD2<Float>, _ level: Int) -> Float {
        guard levels.indices.contains(level), abs(p.x) < 2, abs(p.y) < 2 else { return 0 }
        let side = levels[level].side
        let at = (p + 1) * 0.5 * Float(side) - 0.5
        let low = at.rounded(.down), part = at - low
        let x = Int(low.x), y = Int(low.y)
        return levels[level].values.withUnsafeBufferPointer { v in
            func value(_ x: Int, _ y: Int) -> Float { x >= 0 && y >= 0 && x < side && y < side ? v[y * side + x] : 0 }
            let upper = value(x, y) * (1 - part.x) + value(x + 1, y) * part.x
            let lower = value(x, y + 1) * (1 - part.x) + value(x + 1, y + 1) * part.x
            return upper * (1 - part.y) + lower * part.y
        }
    }
}

/// What a stroke remembers about the texels it has been on, block by block.
final class StrokeTiles {
    struct Texel {
        var committed: Float = 0
        var pass: Float = 0
        var lastStamp = -10
        /// The strength it was last painted with; painting that again would change nothing.
        var written: Float = -1
    }

    final class Tile {
        var texels = [Texel](repeating: Texel(), count: side * side)
        /// Each target's pixels from before the stroke. Empty until the stroke paints there.
        var before: [[SIMD4<UInt8>]]
        let x: Int, y: Int

        init(x: Int, y: Int, targets: Int) {
            self.x = x
            self.y = y
            before = [[SIMD4<UInt8>]](repeating: [], count: targets)
        }

        func remember(_ t: Int, _ image: PixelImage) {
            var out = [SIMD4<UInt8>](repeating: .zero, count: side * side)
            for j in 0..<min(side, image.height - y) {
                for i in 0..<min(side, image.width - x) { out[j * side + i] = image.get(x + i, y + j) }
            }
            before[t] = out
        }

        func putBack(_ t: Int, _ image: PixelImage) {
            let w = min(side, image.width - x), h = min(side, image.height - y)
            for j in 0..<h { for i in 0..<w { image.set(x + i, y + j, before[t][j * side + i]) } }
            image.markDirtyRect(x, y, x + w - 1, y + h - 1)
        }
    }

    /// The same blocks undo keeps.
    static let side = UndoStack.tileSize
    private let across: Int
    private var tiles: [Tile?]

    init(width: Int, height: Int) {
        across = (width + Self.side - 1) / Self.side
        tiles = [Tile?](repeating: nil, count: across * ((height + Self.side - 1) / Self.side))
    }

    func tile(_ x: Int, _ y: Int, targets: Int) -> Tile {
        let i = (y / Self.side) * across + x / Self.side
        if let known = tiles[i] { return known }
        let made = Tile(x: x / Self.side * Self.side, y: y / Self.side * Self.side, targets: targets)
        tiles[i] = made
        return made
    }

    static func slot(_ x: Int, _ y: Int) -> Int { (y % side) * side + x % side }

    func forEach(_ body: (Tile) -> Void) {
        for tile in tiles { if let tile { body(tile) } }
    }
}

/// How much of each texel a shape covers, on a Smooth material.
struct ShapeCover {
    private(set) var low = SIMD2<Int>.zero
    private(set) var width = 0, height = 0
    /// From 0 to 255.
    private(set) var values: [UInt8] = []

    /// A shape's corners around its middle. Curves get a corner about every two texels.
    static func corners(_ kind: ShapeKind, middle: SIMD2<Float>, half: SIMD2<Float>, sides: Int, corner: Float) -> [SIMD2<Float>] {
        switch kind {
        case .line: return [middle - half, middle + half]
        case .rect:
            let r = min(corner, half.x, half.y)
            let signs: [SIMD2<Float>] = [SIMD2(1, 1), SIMD2(-1, 1), SIMD2(-1, -1), SIMD2(1, -1)]
            guard r > 0 else { return signs.map { middle + half * $0 } }
            let steps = max(2, Int((r * 0.8).rounded(.up)))
            return (0..<4).flatMap { k -> [SIMD2<Float>] in
                let center = middle + (half - r) * signs[k]
                return (0...steps).map { j in
                    let t = (Float(k) + Float(j) / Float(steps)) * .pi / 2
                    return center + r * SIMD2(cos(t), sin(t))
                }
            }
        case .ellipse, .triangle, .polygon:
            let count = kind == .triangle ? 3 : kind == .polygon ? max(3, sides) : max(16, min(4096, Int(max(half.x, half.y) * 3.2)))
            return (0..<count).map { k in
                let t = Float(k) * 2 * .pi / Float(count)
                return middle + half * SIMD2(sin(t), -cos(t))
            }
        }
    }

    /// A line through `path`, as the brush draws it. `clip`: the size of the texture, where nothing else counts.
    init(path: [SIMD2<Float>], closed: Bool, edge: BrushEdge, round: Bool, clip: SIMD2<Int>?) {
        guard setBox(path, edge.outer, clip), let first = path.first else { return }
        let ends = closed ? Array(path.dropFirst()) + [first] : path.count > 1 ? Array(path.dropFirst()) : [first]
        var out = values
        for (a, b) in zip(path, ends) {
            near(a, b, edge.outer) { i, p in
                guard out[i] < 255 else { return }
                let d = round ? BrushEdge.distance(p - a, b - a) : BrushEdge.side(p - a, b - a)
                out[i] = max(out[i], UInt8((edge.fade(d) * 255).rounded()))
            }
        }
        values = out
    }

    /// Everything inside `corners`, which bulge outward everywhere.
    init(inside corners: [SIMD2<Float>], clip: SIMD2<Int>?) {
        guard corners.count > 2, setBox(corners, 1, clip) else { return }
        var out = values
        for y in 0..<height {
            let row = Float(y + low.y) + 0.5
            var from = Float.infinity, to = -Float.infinity
            for (i, a) in corners.enumerated() {
                let b = corners[(i + 1) % corners.count]
                guard (a.y <= row) != (b.y <= row) else { continue }
                let x = a.x + (row - a.y) / (b.y - a.y) * (b.x - a.x)
                from = min(from, x)
                to = max(to, x)
            }
            guard from < to else { continue }
            let first = max(0, Int((from - 0.5).rounded(.up)) - low.x), last = min(width, Int((to - 0.5).rounded(.up)) - low.x)
            if first < last { for x in first..<last { out[y * width + x] = 255 } }
        }
        // Texels along the sides count for as much as the shape covers of them.
        let middle = corners.reduce(SIMD2<Float>.zero, +) / Float(corners.count)
        for weighing in [false, true] {
            for (k, a) in corners.enumerated() {
                let b = corners[(k + 1) % corners.count], along = b - a, long = simd_length(along)
                guard long > 1e-6 else { continue }
                var inward = SIMD2(-along.y, along.x) / long
                if simd_dot(middle - a, inward) < 0 { inward = -inward }
                near(a, b, 1) { i, p in
                    guard BrushEdge.distance(p - a, along) < 1 else { return }
                    guard weighing else { out[i] = 255; return }
                    let inside = min(1, max(0, 0.5 + simd_dot(p - a, inward)))
                    out[i] = min(out[i], UInt8((inside * 255).rounded()))
                }
            }
        }
        values = out
    }

    private mutating func setBox(_ points: [SIMD2<Float>], _ reach: Float, _ clip: SIMD2<Int>?) -> Bool {
        guard let first = points.first else { return false }
        var lo = first, hi = first
        for p in points { (lo, hi) = (simd_min(lo, p), simd_max(hi, p)) }
        var x0 = Int((lo.x - reach).rounded(.down)), x1 = Int((hi.x + reach).rounded(.up))
        var y0 = Int((lo.y - reach).rounded(.down)), y1 = Int((hi.y + reach).rounded(.up))
        if let clip { (x0, y0, x1, y1) = (max(0, x0), max(0, y0), min(clip.x, x1), min(clip.y, y1)) }
        guard x0 < x1, y0 < y1 else { return false }
        low = SIMD2(x0, y0)
        (width, height) = (x1 - x0, y1 - y0)
        values = [UInt8](repeating: 0, count: width * height)
        return true
    }

    /// Calls `body` for the texels around a line, with where each is in `values` and its middle.
    private func near(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ reach: Float, _ body: (Int, SIMD2<Float>) -> Void) {
        let along = b - a, r = reach + 0.5
        let top = max(0, Int((min(a.y, b.y) - r).rounded(.down)) - low.y)
        let bottom = min(height - 1, Int((max(a.y, b.y) + r).rounded(.down)) - low.y)
        guard top <= bottom else { return }
        for y in top...bottom {
            let row = Float(y + low.y) + 0.5
            // The part of the line that's near this row.
            var from: Float = 0, to: Float = 1
            if abs(along.y) > 1e-6 {
                let s = (row - r - a.y) / along.y, e = (row + r - a.y) / along.y
                (from, to) = (min(1, max(0, min(s, e))), min(1, max(0, max(s, e))))
            }
            let p = a.x + along.x * from, q = a.x + along.x * to
            let left = max(0, Int((min(p, q) - r).rounded(.down)) - low.x)
            let right = min(width - 1, Int((max(p, q) + r).rounded(.down)) - low.x)
            guard left <= right else { continue }
            for x in left...right { body(y * width + x, SIMD2(Float(x + low.x) + 0.5, row)) }
        }
    }

    /// Calls `body` with every texel the shape touches and how much of it is covered.
    func forEach(_ body: (Int, Int, Float) -> Void) {
        for y in 0..<height {
            for x in 0..<width {
                let v = values[y * width + x]
                if v > 0 { body(x + low.x, y + low.y, Float(v) / 255) }
            }
        }
    }

    /// Between texels, for places on the model.
    func value(at p: SIMD2<Float>) -> Float {
        let at = p - SIMD2(Float(low.x), Float(low.y)) - 0.5
        guard at.x > -1, at.y > -1, at.x < Float(width), at.y < Float(height) else { return 0 }
        let floor = at.rounded(.down), part = at - floor
        let x = Int(floor.x), y = Int(floor.y)
        func value(_ x: Int, _ y: Int) -> Float { x >= 0 && y >= 0 && x < width && y < height ? Float(values[y * width + x]) : 0 }
        let upper = value(x, y) * (1 - part.x) + value(x + 1, y) * part.x
        let lower = value(x, y + 1) * (1 - part.x) + value(x + 1, y + 1) * part.x
        return (upper * (1 - part.y) + lower * part.y) / 255
    }
}

/// Soft edges for areas of texels.
enum SoftEdge {
    /// What the menus offer, in pixels.
    static let choices = [0, 1, 2, 4, 8, 16, 32]

    static func smooth(_ t: Float) -> Float {
        let t = min(1, max(0, t))
        return t * t * (3 - 2 * t)
    }

    /// For each texel that's on, how far the nearest one that's off is. Zero for the others.
    static func distances(_ on: [Bool], width w: Int, height h: Int) -> [Float] {
        let far: Float = 1e12
        var out = on.map { $0 ? far : 0 }
        // One side after the other, each in a single pass (Felzenszwalb and Huttenlocher).
        func pass(_ count: Int, _ start: Int, _ step: Int, _ f: inout [Float], _ v: inout [Int], _ z: inout [Float]) {
            for i in 0..<count { f[i] = out[start + i * step] }
            var k = 0
            v[0] = 0
            z[0] = -.infinity
            z[1] = .infinity
            func cross(_ q: Int, _ p: Int) -> Float {
                let a = f[q] + Float(q * q), b = f[p] + Float(p * p)
                return (a - b) / Float(2 * (q - p))
            }
            for q in 1..<max(1, count) {
                var s = cross(q, v[k])
                while k > 0, s <= z[k] {
                    k -= 1
                    s = cross(q, v[k])
                }
                if s <= z[k] { v[k] = q } else {
                    k += 1
                    v[k] = q
                    z[k] = s
                }
                z[k + 1] = .infinity
            }
            k = 0
            for q in 0..<count {
                while z[k + 1] < Float(q) { k += 1 }
                let d = Float(q - v[k])
                out[start + q * step] = min(far, d * d + f[v[k]])
            }
        }
        let longest = max(w, h)
        var f = [Float](repeating: 0, count: longest), v = [Int](repeating: 0, count: longest)
        var z = [Float](repeating: 0, count: longest + 1)
        for x in 0..<w { pass(h, x, w, &f, &v, &z) }
        for y in 0..<h { pass(w, y * w, 1, &f, &v, &z) }
        return out.map { $0.squareRoot() }
    }

    /// The texels of a fill with how strongly to paint each, and the ones around them that it fades into.
    /// `counts`: whether a texel outside can be painted. Next to the others there's no edge, and nothing fades.
    static func spread(_ texels: [Int], width w: Int, height h: Int, soft: Int, counts: (Int) -> Bool) -> [(texel: Int, weight: Float)] {
        guard soft > 0, let first = texels.first else { return texels.map { ($0, 1) } }
        var box = (x0: first % w, y0: first / w, x1: first % w, y1: first / w)
        for i in texels { box = (min(box.x0, i % w), min(box.y0, i / w), max(box.x1, i % w), max(box.y1, i / w)) }
        let pad = soft / 2 + 1
        let x0 = max(0, box.x0 - pad), y0 = max(0, box.y0 - pad), x1 = min(w - 1, box.x1 + pad), y1 = min(h - 1, box.y1 + pad)
        let bw = x1 - x0 + 1, bh = y1 - y0 + 1
        var on = [Bool](repeating: false, count: bw * bh)
        for i in texels { on[(i / w - y0) * bw + i % w - x0] = true }
        func place(_ k: Int) -> Int { (k / bw + y0) * w + k % bw + x0 }
        let solid = on.indices.map { on[$0] || !counts(place($0)) }
        let inside = distances(solid, width: bw, height: bh), outside = distances(on.map { !$0 }, width: bw, height: bh)
        var out: [(texel: Int, weight: Float)] = []
        for k in on.indices {
            let depth = on[k] ? inside[k] - 0.5 : 0.5 - outside[k]
            let weight = smooth(depth / Float(soft) + 0.5)
            if weight > 0.002, on[k] || !solid[k] { out.append((place(k), weight)) }
        }
        return out
    }
}
