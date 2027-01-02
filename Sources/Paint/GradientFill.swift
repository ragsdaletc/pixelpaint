import Foundation
import simd

/// What the gradient tool puts between the two ends of a drag.
struct GradientOptions: Equatable {
    var radial = false
    /// How many colors, with both ends. 0 is a smooth blend.
    var steps = 4
    /// Mixes neighboring colors in a pixel pattern instead of hard bands.
    var dithered = true
    /// Fades out instead of ending in the second color.
    var fades = false
    /// Only the UV island the drag starts on.
    var island = false

    /// How far along the gradient a texel is, 0...1, after stepping and dithering.
    func level(_ t: Float, x: Int, y: Int) -> Float {
        let t = min(1, max(0, t))
        guard steps > 1 else { return t }
        let last = Float(steps - 1)
        guard dithered else { return min(last, (t * Float(steps)).rounded(.down)) / last }
        let at = t * last, low = at.rounded(.down)
        return (at - low > DitherPattern.threshold(x, y) ? low + 1 : low) / last
    }
}

/// A gradient being dragged out. Every move fills the same texels again from what was there before.
final class GradientFill {
    /// The texels to fill in one material, and where each one is on the plane the drag happens in.
    struct Area {
        let material: Int
        var texels: [Int32] = []
        /// Without any, it's the texture itself and they lie at the middle of each texel.
        var points: [SIMD2<Float>] = []
        /// How strongly each one is filled, where the selection has a soft edge. Otherwise empty.
        var weights: [Float] = []
    }
    struct Part {
        let area: Int
        let target: PaintTarget
        /// Like `target`, with the color the gradient ends in.
        let end: PaintTarget
        /// Shares the blocks nothing was painted on.
        let before: PixelImage
        let blocks: [Int]
        let box: (x0: Int, y0: Int, x1: Int, y1: Int)
    }
    let areas: [Area]
    let parts: [Part]
    let options: GradientOptions
    let palette: Palette?

    /// `targets` are each area's pictures with the color the gradient ends in.
    init(areas: [Area], targets: [[(target: PaintTarget, end: PaintTarget)]], options: GradientOptions,
         palette: Palette?, undo: UndoStack) {
        self.areas = areas
        self.options = options
        self.palette = palette
        var parts = [Part]()
        for (k, area) in areas.enumerated() where !area.texels.isEmpty {
            for (target, end) in targets[k] {
                let w = target.image.width, store = target.image.store
                var box = (x0: Int.max, y0: Int.max, x1: 0, y1: 0)
                var touched = [Bool](repeating: false, count: store.count)
                for i in area.texels {
                    let x = Int(i) % w, y = Int(i) / w
                    box = (min(box.x0, x), min(box.y0, y), max(box.x1, x), max(box.y1, y))
                    touched[store.place(x, y).block] = true
                    undo.willModify(image: target.image, x: x, y: y)
                }
                parts.append(Part(area: k, target: target, end: end, before: target.image.copy(),
                                  blocks: touched.indices.filter { touched[$0] }, box: box))
            }
        }
        self.parts = parts
    }

    func update(from a: SIMD2<Float>, to b: SIMD2<Float>) {
        let along = b - a, length = simd_length_squared(along)
        guard length > 0 else { restore(); return }
        for part in parts {
            if part.target.image.deep { update(part, a, along, length, UInt16.self) } else { update(part, a, along, length, UInt8.self) }
        }
    }

    private func update<N: PixelNumber>(_ part: Part, _ a: SIMD2<Float>, _ along: SIMD2<Float>, _ length: Float, _: N.Type) {
        let options = self.options, palette = N.isDeep ? nil : self.palette
        let area = areas[part.area], target = part.target
        let from = SIMD4<Float>(N.color(target)), to = SIMD4<Float>(N.color(part.end)), way = target.way
        fill(part) { (k: Int, x: Int, y: Int, base: SIMD4<N>) -> SIMD4<N> in
            let p = (area.points.isEmpty ? SIMD2(Float(x) + 0.5, Float(y) + 0.5) : area.points[k]) - a
            let t = options.radial ? (simd_length_squared(p) / length).squareRoot() : simd_dot(p, along) / length
            let level = options.level(t, x: x, y: y)
            var amount: Float = options.fades ? 1 - level : 1
            if !area.weights.isEmpty { amount *= area.weights[k] }
            guard amount > 0, !(way.lockAlpha && base.w == 0) else { return base }
            let mix = options.fades ? from : from + (to - from) * level
            let src = SIMD4(N.near(mix.x), N.near(mix.y), N.near(mix.z), N.max)
            if let palette {
                let mixed = Painter.mixed(way, base: N.bytes(base), src: N.bytes(src), amount: amount, erasing: false, palette: palette)
                return N.from(mixed)
            }
            return PixelMath.painted(way, base: base, src: src, amount: amount, erasing: false)
        }
    }

    /// Gives every texel of a part the color `color` makes of the one from before.
    private func fill<N: PixelNumber>(_ part: Part, _ color: (Int, Int, Int, SIMD4<N>) -> SIMD4<N>) {
        let image = part.target.image, w = image.width, texels = areas[part.area].texels
        image.own()
        let store = image.store, old = part.before.store
        store.reserve(part.blocks.reduce(0) { store.block($1) == nil ? $0 + 1 : $0 })
        for b in part.blocks { _ = store.open(b) }
        let count = texels.count, chunk = max(4096, count / 32 + 1)
        texels.withUnsafeBufferPointer { texels in
            // Each texel is in the list once, so the pieces never write the same one.
            DispatchQueue.concurrentPerform(iterations: (count + chunk - 1) / chunk) { piece in
                for k in piece * chunk..<min(count, (piece + 1) * chunk) {
                    let x = Int(texels[k]) % w, y = Int(texels[k]) / w, (b, slot) = store.place(x, y)
                    let base = old.block(b).map { N.read($0, slot, old.kind) } ?? N.blank(old)
                    if let place = store.block(b) { N.write(place, slot, store.kind, color(k, x, y, base)) }
                }
            }
        }
        for b in part.blocks { image.changed(b % store.across * 64, b / store.across * 64, b % store.across * 64 + 63, b / store.across * 64 + 63, in: store) }
    }

    func restore() {
        for part in parts { fill(part) { (_: Int, _: Int, _: Int, base: SIMD4<UInt16>) in base } }
        finish()
    }

    /// Gives back the memory of blocks that turned out empty.
    func finish() {
        for part in parts { part.target.image.dropBlank(Set(part.blocks)) }
    }
}

extension Painter {
    /// Starts a gradient on the texture. It fills the picked pixels, or everything.
    func beginGradient(material m: Int, at start: SIMD2<Int>) -> Bool {
        guard let mat = doc.materials[safe: m] else { return false }
        let w = mat.width, h = mat.height, limit = doc.paintLimit.flatMap { $0.material == m ? $0.area : nil }
        var map: PositionMap?, island: Int32 = -1
        if doc.gradient.island {
            let pm = doc.positionMap(for: m)
            guard start.x >= 0, start.y >= 0, start.x < w, start.y < h else { return false }
            island = pm.island(start.y * w + start.x)
            guard island >= 0 else { return false }
            map = pm
        }
        var area = GradientFill.Area(material: m)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if let map, map.island(i) != island { continue }
                if let limit, !limit.contains(x, y) { continue }
                area.texels.append(Int32(i))
                if mat.smooth, let limit, limit.fade != nil { area.weights.append(limit.weight(x, y)) }
            }
        }
        return beginGradient([area])
    }

    /// Starts a gradient on the model. It covers the whole object that was touched, the far side
    /// too, and runs along the drag as the camera sees it. Places are measured by `plane`.
    func beginGradient(on hit: PickHit, plane: (SIMD3<Float>) -> SIMD2<Float>) -> Bool {
        let limit = doc.paintLimit
        var areas = [GradientFill.Area]()
        for mi in doc.materials.indices where limit == nil || limit?.material == mi {
            let pm = doc.paintMap(for: mi)
            var island: Int32?
            if doc.gradient.island {
                guard mi == hit.material else { continue }
                let x = min(pm.width - 1, max(0, Int(hit.uv.x * Float(pm.width))))
                let y = min(pm.height - 1, max(0, Int(hit.uv.y * Float(pm.height))))
                island = pm.island(y * pm.width + x)
            }
            var area = GradientFill.Area(material: mi)
            var seen = [Bool](repeating: false, count: pm.width * pm.height)
            let touched = hit.objectIndex
            let found: [(texel: Int32, point: SIMD2<Float>)] = pm.collect { i, position, _, owner, out in
                guard owner == touched else { return }
                if let island, pm.island(i) != island { return }
                if let limit, !limit.area.contains(i % pm.width, i / pm.width) { return }
                out.append((Int32(i), plane(position)))
            }
            let soft = doc.materials[mi].smooth && limit?.area.fade != nil
            for (texel, point) in found where !seen[Int(texel)] {
                seen[Int(texel)] = true
                area.texels.append(texel)
                area.points.append(point)
                if soft, let limit { area.weights.append(limit.area.weight(Int(texel) % pm.width, Int(texel) / pm.width)) }
            }
            areas.append(area)
        }
        return beginGradient(areas)
    }

    private func beginGradient(_ areas: [GradientFill.Area]) -> Bool {
        guard areas.contains(where: { !$0.texels.isEmpty }) else { return false }
        beginStroke()
        var last = doc.gradientEnd
        last.channels = doc.brush.channels
        let targets = areas.map { area -> [(target: PaintTarget, end: PaintTarget)] in
            let from = strokeTargets[area.material]
            let to = area.texels.isEmpty || from.isEmpty ? []
                : Self.targets(for: doc.materials[area.material], brush: last, erasing: false)
            return zip(from, to).map { ($0, $1) }
        }
        gradient = GradientFill(areas: areas, targets: targets, options: doc.gradient,
                                palette: doc.restrictToPalette ? doc.activePalette : nil, undo: doc.undo)
        return true
    }

    func updateGradient(from a: SIMD2<Float>, to b: SIMD2<Float>) {
        guard let gradient else { return }
        gradient.update(from: a, to: b)
        for part in gradient.parts { markChanged(gradient.areas[part.area].material, part.target) }
    }

    /// `keep` is false for a tap, which leaves everything as it was.
    func endGradient(keep: Bool) {
        guard let gradient else { return }
        if !keep {
            gradient.restore()
            for part in gradient.parts { markChanged(gradient.areas[part.area].material, part.target) }
            doc.undo.drop()
        } else { gradient.finish() }
        self.gradient = nil
        endStroke()
    }
}
