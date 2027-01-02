import Foundation
import simd

/// How a target takes paint, apart from its picture.
struct PaintWay {
    var isMask: Bool
    var lockAlpha: Bool
    var correction: Bool
    var inverted: Bool
    var channel: Channel?
}

extension PaintTarget {
    var way: PaintWay {
        PaintWay(isMask: isMask, lockAlpha: lockAlpha, correction: correction, inverted: inverted, channel: channel)
    }
}

/// What a stroke remembers about one 64 × 64 block of a material.
final class StrokeBlock {
    struct Texel {
        var committed: Float = 0
        var pass: Float = 0
        /// The strength it was last painted with; painting that again would change nothing.
        var written: Float = -1
        var lastStamp: Int32 = -10
    }
    let index: Int
    /// Only for strokes that build up.
    fileprivate(set) var texels: UnsafeMutablePointer<Texel>?
    /// Texels this stroke has given their final color. Overlapping stamps of a large brush cover the same texels many
    /// times over; these are left alone.
    fileprivate(set) var settled: UnsafeMutablePointer<Bool>?
    fileprivate var settledCount = 0
    /// Texels the shading brush has stepped, so overlaps and mirrors step each one once.
    fileprivate var shaded: UnsafeMutablePointer<Bool>?
    /// Where each texel is cloned from: one more than the source's key, 0 if it wasn't looked up yet, or -1 without one.
    fileprivate var sources: UnsafeMutablePointer<Int>?
    /// Each target's four 32 × 32 tiles from before the stroke. Undo has the same ones.
    fileprivate(set) var before: [TileBytes?]
    fileprivate let old: UnsafeMutablePointer<UnsafeMutableRawPointer?>
    /// One bit for each of them: whether it's there, whether something was painted on it, and whether undo knows.
    fileprivate(set) var kept: UInt64 = 0
    fileprivate(set) var changed: UInt64 = 0
    var known: UInt64 = 0

    init(index: Int, targets: Int) {
        precondition(targets <= 16)
        self.index = index
        before = [TileBytes?](repeating: nil, count: targets * 4)
        old = .allocate(capacity: max(1, targets * 4))
        old.initialize(repeating: nil, count: max(1, targets * 4))
    }

    deinit {
        texels?.deallocate()
        settled?.deallocate()
        shaded?.deallocate()
        sources?.deallocate()
        old.deallocate()
    }

    fileprivate static func make<T>(_ value: T) -> UnsafeMutablePointer<T> {
        let out = UnsafeMutablePointer<T>.allocate(capacity: BlockStore.pixels)
        out.initialize(repeating: value, count: BlockStore.pixels)
        return out
    }

    /// Everything is as it was before the stroke again.
    func startOver() {
        texels?.update(repeating: Texel(), count: BlockStore.pixels)
        changed = 0
    }

    /// A pixel from before the stroke, if its tile was kept.
    func original(_ t: Int, _ slot: Int) -> SIMD4<UInt16>? {
        before[t * 4 + Self.quarter(slot)]?.getDeep(Self.inner(slot))
    }

    /// Which of the block's four tiles a pixel is in, and where in that.
    @inline(__always) static func quarter(_ slot: Int) -> Int { (slot >> 10 & 2) | (slot >> 5 & 1) }
    @inline(__always) static func inner(_ slot: Int) -> Int { (slot >> 1 & 0x3E0) | (slot & 31) }
}

/// The blocks a stroke has been on in one material.
final class StrokeCanvas {
    let width: Int, height: Int
    let across: Int, down: Int
    private(set) var blocks: [StrokeBlock?]

    init(width: Int, height: Int) {
        (self.width, self.height) = (width, height)
        across = (width + BlockStore.side - 1) / BlockStore.side
        down = (height + BlockStore.side - 1) / BlockStore.side
        blocks = [StrokeBlock?](repeating: nil, count: across * down)
    }

    func block(_ b: Int, targets: Int) -> StrokeBlock {
        if let known = blocks[b] { return known }
        let made = StrokeBlock(index: b, targets: targets)
        blocks[b] = made
        return made
    }
}

/// The selection a stroke stays inside, where several cores can read it quickly.
final class StrokeLimit {
    private let x: Int, y: Int, width: Int, height: Int
    private let on: UnsafeMutablePointer<Bool>
    private let fade: UnsafeMutablePointer<UInt8>?
    var fades: Bool { fade != nil }

    init(_ area: PixelArea) {
        (x, y, width, height) = (area.x, area.y, area.width, area.height)
        on = .allocate(capacity: max(1, area.on.count))
        on.initialize(from: area.on, count: area.on.count)
        if let from = area.fade {
            let to = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, from.count))
            to.initialize(from: from, count: from.count)
            fade = to
        } else { fade = nil }
    }

    deinit {
        on.deallocate()
        fade?.deallocate()
    }

    @inline(__always) func contains(_ px: Int, _ py: Int) -> Bool {
        let i = px - x, j = py - y
        return i >= 0 && j >= 0 && i < width && j < height && on[j * width + i]
    }

    /// Only for texels it contains.
    @inline(__always) func weight(_ px: Int, _ py: Int) -> Float {
        guard let fade else { return 1 }
        return Float(fade[(py - y) * width + px - x]) / 255
    }
}

/// What's the same for every texel of a stamp.
struct StrokeJob {
    var material = 0
    var tool = Tool.brush
    var dither = DitherPattern.off
    /// The opacity rises with every stamp, or with the pressure, instead of being there at once.
    var buildsUp = false
    var smooth = false
    /// Shapes repaint from scratch on every move.
    var recording = false
    var stampID: Int32 = 0
    var ceiling: Float = 1
    var flow: Float = 1
    var strength: Float = 1
    var limit: StrokeLimit?
    var stencil: ((SIMD3<Float>, Bool) -> SIMD4<UInt8>?)?
    var stencilColors = false
    /// The ways a normal map's right and down point, when the stencil is one.
    var ways: (right: SIMD3<Float>, down: SIMD3<Float>)?
    var greenUp = false
    var map: PositionMap?
    var palette: Palette?
    var ramp: [RGB8] = []
    var direction = ShadeDirection.lighten
    var moved = SIMD3<Float>.zero
    var finder: SpotFinder?
    var clone: CloneReader?
    /// Instead of painting, the texels are only reported.
    var sink: ((Int, Int, Int) -> Void)?
}

/// A texel that smudge or blur works on. A stamp is worked out as a whole, so texels don't pick up each other's result.
struct GatheredTexel {
    var x: Int, y: Int
    var opacity: Float
    /// Where it is on the model and how far the brush moved there, when that decides what is dragged along.
    var place: SIMD3<Float>?
    var move: SIMD3<Float>
}

/// Paints the texels of one block. Several can work at the same time, each on a block of its own.
final class BlockBrush {
    private struct Part {
        let way: PaintWay
        let color: SIMD4<UInt8>
        let deepColor: SIMD4<UInt16>
        let width: Int, height: Int
        let kind: PixelKind
        let blank: SIMD4<UInt8>
        let deepBlank: SIMD4<UInt16>
        var place: UnsafeMutableRawPointer?
    }

    let index: Int
    /// The texels of the material that are in this block.
    let columns: Range<Int>, rows: Range<Int>
    private let job: StrokeJob
    private let tool: Tool
    private let dither: DitherPattern
    private let builds: Bool, smooth: Bool, cloning: Bool, erasing: Bool
    private let limit: StrokeLimit?
    private let sink: ((Int, Int, Int) -> Void)?
    private let width: Int, height: Int
    private let state: StrokeBlock?
    private let stores: [BlockStore]
    private let parts: UnsafeMutablePointer<Part>
    private let count: Int
    private var settled: UnsafeMutablePointer<Bool>?
    private var stampID: Int32
    /// Clones look up all their sources first, before anything is painted.
    var finding = false

    /// What came of it.
    private(set) var entered = false, keptOut = false
    private(set) var touched: UInt32 = 0
    private(set) var box = PixelBox(x0: .max, y0: .max, x1: -1, y1: -1)
    private(set) var gathered: [GatheredTexel] = []
    /// For whoever finds the texels: that there were some.
    var near = false
    /// The color that was snapped to the palette last, and what it became.
    private var snapped: (from: RGB8, to: RGB8)?

    init(index: Int, canvas: (across: Int, width: Int, height: Int), job: StrokeJob, state: StrokeBlock?,
         targets: [PaintTarget], stores: [BlockStore]) {
        self.index = index
        let side = BlockStore.side, x = index % canvas.across * side, y = index / canvas.across * side
        columns = x..<max(x, min(canvas.width, x + side))
        rows = y..<max(y, min(canvas.height, y + side))
        (width, height) = (canvas.width, canvas.height)
        self.job = job
        tool = job.tool
        dither = job.dither
        smooth = job.smooth
        cloning = job.tool == .clone
        erasing = job.tool == .eraser
        builds = job.smooth || (job.buildsUp && !job.recording)
        limit = job.limit
        sink = job.sink
        stampID = job.stampID
        self.state = state
        self.stores = stores
        settled = state?.settled
        count = stores.count
        parts = .allocate(capacity: max(1, stores.count))
        for (t, store) in stores.enumerated() {
            let target = targets[t]
            (parts + t).initialize(to: Part(way: target.way, color: target.color, deepColor: UInt16.color(target),
                                            width: target.image.width, height: target.image.height, kind: store.kind,
                                            blank: store.blank, deepBlank: store.deepBlank, place: store.block(index)))
        }
    }

    deinit { parts.deallocate() }

    /// What follows counts as a new pass over the same texels.
    func nextPass() { stampID += 2 }

    @inline(__always) private static func slot(_ x: Int, _ y: Int) -> Int { (y & 63) << 6 | (x & 63) }

    /// Painting there again would change nothing.
    @inline(__always) func isSettled(_ x: Int, _ y: Int) -> Bool {
        guard let settled else { return false }
        return settled[Self.slot(x, y)]
    }

    /// `spot` is where the stroke itself was; `place` is where this texel is, on a copy too.
    func apply(_ x: Int, _ y: Int, _ strength: Float, spot: SIMD3<Float>? = nil, place: SIMD3<Float>? = nil) {
        if let sink {
            sink(job.material, x, y)
            return
        }
        guard let state, x >= 0, y >= 0, x < width, y < height else { return }
        if let limit, !limit.contains(x, y) {
            keptOut = true
            return
        }
        entered = true
        let slot = Self.slot(x, y)
        if let settled, settled[slot] { return }

        // Dither decides per texel, in texture space, before anything else.
        guard dither.covers(x, y, amount: strength) else { return }
        var opacity = dither.usesFullOpacity ? 1 : strength, most = job.ceiling
        if let limit, limit.fades {
            let weight = limit.weight(x, y)
            if smooth {
                opacity *= weight
                most *= weight
            } else if weight < 0.5 { return }
        }

        // Stencil: texels outside the image (or on transparent pixels) get nothing.
        var tint: SIMD4<UInt8>?
        if let project = job.stencil {
            guard let spot, let s = project(spot, smooth) else { return }
            tint = s
            opacity *= Float(s.w) / 255
            most *= Float(s.w) / 255
        }

        switch tool {
        case .shade:
            if let tint, tint.w == 0 { return }
            shade(x, y, slot, state)
            return
        case .smudge, .blur:
            gathered.append(GatheredTexel(x: x, y: y, opacity: opacity * job.strength, place: place, move: job.moved))
            return
        default: break
        }
        var from = 0
        if cloning {
            guard let found = source(x, y, slot, spot, state) else { return }
            from = found
            if finding {
                for t in 0..<count { keep(t, StrokeBlock.quarter(slot), state) }
                return
            }
        }

        // Effective opacity for this texel (shared by every channel the brush writes).
        var amount = opacity
        if builds {
            let texels = state.texels ?? StrokeBlock.make(StrokeBlock.Texel())
            state.texels = texels
            var s = texels[slot]
            if job.flow < 1 {
                let weight = min(1, opacity / max(most, 0.001))  // each stamp adds a part of what's missing
                s.committed = max(s.committed, s.committed + job.flow * weight * (most - s.committed))
                amount = s.committed
            } else {
                if s.lastStamp >= stampID - 1 {
                    s.pass = max(s.pass, opacity)                // still on this texel
                } else {
                    s.committed += s.pass * (1 - s.committed)    // came back: new pass
                    s.pass = opacity
                }
                s.lastStamp = stampID
                amount = s.committed + s.pass * (1 - s.committed)
            }
            // A change too small to see waits for more.
            let waits = (smooth || job.flow < 1) && amount < 1 && amount > s.written && amount - s.written < 0.0015
            let same = (s.written == amount || waits) && tint == nil
            if !same { s.written = amount }
            texels[slot] = s
            if same { return }
        }

        let quarter = StrokeBlock.quarter(slot), inner = StrokeBlock.inner(slot)
        for t in 0..<count {
            let part = parts[t], way = part.way
            guard x < part.width, y < part.height else { continue }
            if part.kind.isDeep {
                applyDeep(t, x, y, slot, quarter, inner, amount, from, tint, state)
                continue
            }
            let current = part.place.map { BlockStore.read($0, slot, part.kind) } ?? part.blank
            if way.lockAlpha && (current.w == 0 || erasing) { continue }
            keep(t, quarter, state)
            var base = current
            if builds || cloning {
                base = state.old[t * 4 + quarter].map { BlockStore.read($0, inner, part.kind) } ?? part.blank
            }

            var src = part.color, amount = amount
            if cloning {
                guard let pixel = job.clone?.pixel(from, t) else { continue }
                src = flattened(pixel)
                if !way.isMask { amount *= Float(src.w) / 255 }
                if amount <= 0 { continue }
            } else if let tint, job.stencilColors, way.channel == .baseColor {
                src = SIMD4(tint.x, tint.y, tint.z, 255)
            } else if let tint, way.channel == .normal, let ways = job.ways {
                src = normal(tint, ways, y * width + x)
            }
            let result = Painter.mixed(way, base: base, src: src, amount: amount, erasing: erasing, palette: nil)
            write(t, x, y, slot, way.channel == .baseColor && !erasing ? snap(result) : result, state)
        }
        if amount >= 1, tint == nil, !job.recording { settle(slot, state) }
    }

    /// The same for a target with 16 bits. It has no palette, and no mask is one.
    private func applyDeep(_ t: Int, _ x: Int, _ y: Int, _ slot: Int, _ quarter: Int, _ inner: Int, _ amount: Float,
                           _ from: Int, _ tint: SIMD4<UInt8>?, _ state: StrokeBlock) {
        let part = parts[t], way = part.way
        let current = part.place.map { BlockStore.readDeep($0, slot, part.kind) } ?? part.deepBlank
        if way.lockAlpha && (current.w == 0 || erasing) { return }
        keep(t, quarter, state)
        var base = current
        if builds || cloning {
            base = state.old[t * 4 + quarter].map { BlockStore.readDeep($0, inner, part.kind) } ?? part.deepBlank
        }
        var src = part.deepColor, amount = amount
        if cloning {
            guard let pixel = job.clone?.pixel(from, t) else { return }
            src = pixel
            amount *= Float(pixel.w) / 65535
            if amount <= 0 { return }
        } else if let tint, way.channel == .normal, let ways = job.ways {
            src = deepNormal(tint, ways, y * width + x)
        }
        write(t, x, y, slot, PixelMath.painted(way, base: base, src: src, amount: amount, erasing: erasing), state)
    }

    /// Gives one target's texel this color.
    func put<N: PixelNumber>(_ t: Int, _ x: Int, _ y: Int, _ color: SIMD4<N>) {
        guard let state else { return }
        let slot = Self.slot(x, y)
        keep(t, StrokeBlock.quarter(slot), state)
        write(t, x, y, slot, color, state)
    }

    /// Copies a tile before the stroke first changes it.
    @inline(__always) private func keep(_ t: Int, _ quarter: Int, _ state: StrokeBlock) {
        if state.kept >> UInt64(t * 4 + quarter) & 1 == 0 { keepNow(t, quarter, state) }
    }

    private func keepNow(_ t: Int, _ quarter: Int, _ state: StrokeBlock) {
        let k = t * 4 + quarter, store = stores[t]
        let tile = TileBytes(store, index % store.across * 2 + (quarter & 1), index / store.across * 2 + (quarter >> 1))
        state.before[k] = tile
        state.old[k] = tile.bytes
        state.kept |= 1 << UInt64(k)
    }

    @inline(__always)
    private func write<N: PixelNumber>(_ t: Int, _ x: Int, _ y: Int, _ slot: Int, _ color: SIMD4<N>, _ state: StrokeBlock) {
        let kind = parts[t].kind
        if let place = parts[t].place { N.write(place, slot, kind, color) } else if stores[t].kept(color) != parts[t].deepBlank {
            let place = stores[t].open(index)
            parts[t].place = place
            N.write(place, slot, kind, color)
        }
        state.changed |= 1 << UInt64(t * 4 + StrokeBlock.quarter(slot))
        touched |= 1 << UInt32(t)
        box = PixelBox(x0: min(box.x0, x), y0: min(box.y0, y), x1: max(box.x1, x), y1: max(box.y1, y))
    }

    private func settle(_ slot: Int, _ state: StrokeBlock) {
        if settled == nil {
            settled = StrokeBlock.make(false)
            state.settled = settled
        }
        settled?[slot] = true
        state.settledCount += 1
        if state.settledCount == BlockStore.pixels {
            state.texels?.deallocate()
            state.texels = nil
        }
    }

    private func snap(_ c: SIMD4<UInt8>) -> SIMD4<UInt8> {
        guard job.palette != nil, c.w > 0 else { return c }
        let color = RGB8(c)
        let near: RGB8
        if let snapped, snapped.from == color { near = snapped.to } else {
            near = job.palette?.nearest(to: color) ?? color
            snapped = (color, near)
        }
        return SIMD4(near.r, near.g, near.b, c.w)
    }

    /// The stencil's normal, turned to how the texture lies at a texel.
    private func normal(_ s: SIMD4<UInt8>, _ ways: (right: SIMD3<Float>, down: SIMD3<Float>), _ texel: Int) -> SIMD4<UInt8> {
        guard let frame = job.map?.frame(texel) else { return NormalMath.flat }
        let green = job.greenUp ? NormalMath.flippedGreen(s.y) : s.y
        return NormalMath.pixel(frame.laid(NormalMath.vector(SIMD4(s.x, green, s.z, 255)), right: ways.right, down: ways.down))
    }

    private func deepNormal(_ s: SIMD4<UInt8>, _ ways: (right: SIMD3<Float>, down: SIMD3<Float>), _ texel: Int) -> SIMD4<UInt16> {
        guard let frame = job.map?.frame(texel) else { return deepened(NormalMath.flat) }
        let green = job.greenUp ? NormalMath.flippedGreen(s.y) : s.y
        let n = frame.laid(NormalMath.vector(SIMD4(s.x, green, s.z, 255)), right: ways.right, down: ways.down)
        return UInt16.normal(n, alpha: 65535)
    }

    /// Steps one texel along the palette ramp, once per stroke. Opacity and lock alpha don't
    /// apply (alpha is always kept); dither and the stencil have already gated coverage.
    private func shade(_ x: Int, _ y: Int, _ slot: Int, _ state: StrokeBlock) {
        let shaded = state.shaded ?? StrokeBlock.make(false)
        state.shaded = shaded
        if shaded[slot] { return }
        shaded[slot] = true
        for t in 0..<count where x < parts[t].width && y < parts[t].height {
            let current = parts[t].place.map { BlockStore.read($0, slot, parts[t].kind) } ?? parts[t].blank
            guard let result = ShadeStep.next(current, ramp: job.ramp, direction: job.direction), result != current else { continue }
            put(t, x, y, result)
        }
    }

    private func source(_ x: Int, _ y: Int, _ slot: Int, _ spot: SIMD3<Float>?, _ state: StrokeBlock) -> Int? {
        let sources = state.sources ?? StrokeBlock.make(0)
        state.sources = sources
        if sources[slot] == 0 { sources[slot] = job.finder?.source(job.material, x, y, spot).map { $0 + 1 } ?? -1 }
        return sources[slot] < 0 ? nil : sources[slot] - 1
    }
}

/// Finds which texel shows a place on the model, for brushes that take their paint from somewhere else.
struct SpotFinder {
    struct Spot { var material: Int, index: Int, position: SIMD3<Float>, normal: SIMD3<Float> }

    /// Nothing for materials the stroke can't paint on.
    var maps: [PositionMap?]
    var sizes: [(width: Int, height: Int)]
    /// How large a texel of the clone's source is.
    var unit: Float = 0
    var start: CloneStart?
    var from: CloneSource?
    var onTexture = false

    static func key(_ m: Int, _ x: Int, _ y: Int) -> Int { (m << 44) | (y << 22) | x }
    static func texel(_ key: Int) -> (m: Int, x: Int, y: Int) { (key >> 44, key & 0x3FFFFF, (key >> 22) & 0x3FFFFF) }

    /// The texel nearest to a place. With `facing`, how far it lies above or below the surface hardly
    /// counts, up to `slack`, so a flat place can stand for a curved one.
    func nearest(to goal: SIMD3<Float>, facing: SIMD3<Float> = .zero, slack: Float = 0, only: Int? = nil) -> Spot? {
        var best: Spot?
        var nearest = Float.greatestFiniteMagnitude
        let flat = simd_length_squared(facing) > 0
        for (mi, map) in maps.enumerated() where only == nil || only == mi {
            guard let pm = map else { continue }
            let reach = 1.5 * pm.texelWorldSize
            pm.forEachPlace(near: goal, radius: reach + slack) { i, p, n in
                guard pm.isDrawn(i) else { return }
                let d = p - goal
                var cost = simd_length_squared(d)
                if flat {
                    let above = simd_dot(d, facing)
                    guard abs(above) <= reach + slack, simd_length_squared(n) == 0 || simd_dot(n, facing) > 0 else { return }
                    cost -= above * above * 0.95
                    guard cost - above * above * 0.05 <= reach * reach else { return }
                } else if cost > reach * reach { return }
                if cost > nearest { return }
                if cost == nearest, let best, best.material != mi || !pm.comes(p, i, before: best.position, best.index) { return }
                nearest = cost
                best = Spot(material: mi, index: i, position: p, normal: n)
            }
        }
        return best
    }

    /// The texel a clone takes its paint from.
    func source(_ m: Int, _ x: Int, _ y: Int, _ place: SIMD3<Float>?) -> Int? {
        guard let start, let from, sizes.indices.contains(from.material) else { return nil }
        if !onTexture, let surface = start.surface {
            guard let place else { return nil }
            let away = surface.turn.act(place - surface.here)
            guard let spot = nearest(to: surface.source + away, facing: surface.facing,
                                     slack: min(0.35 * simd_length(away), 12 * unit)) else { return nil }
            let w = sizes[spot.material].width
            return Self.key(spot.material, spot.index % w, spot.index / w)
        }
        var at = SIMD2(x, y)
        if let place {
            // A mirrored copy takes what the stroke itself takes there.
            guard let spot = nearest(to: place, only: start.material) else { return nil }
            let w = sizes[spot.material].width
            at = SIMD2(spot.index % w, spot.index / w)
        } else if m != start.material { return nil }
        let q = at &- start.texel &+ from.texel
        let size = sizes[from.material]
        guard q.x >= 0, q.y >= 0, q.x < size.width, q.y < size.height else { return nil }
        return Self.key(from.material, q.x, q.y)
    }
}

/// Reads the pixels a clone takes, as they were before the stroke.
struct CloneReader {
    private struct Picture { let store: BlockStore, width: Int, height: Int, target: Int }
    /// For each material, what each target takes from it.
    private let pictures: [[Picture?]]
    private let canvases: [StrokeCanvas]

    init(targets: [[PaintTarget]], canvases: [StrokeCanvas], for m: Int) {
        self.canvases = canvases
        pictures = targets.map { from in
            targets[m].map { target in
                guard let t = from.firstIndex(where: { $0.channel == target.channel && $0.isMask == target.isMask }) else { return nil }
                return Picture(store: from[t].image.store, width: from[t].image.width, height: from[t].image.height, target: t)
            }
        }
    }

    func pixel(_ source: Int, _ t: Int) -> SIMD4<UInt16>? {
        let (m, x, y) = SpotFinder.texel(source)
        guard pictures.indices.contains(m), let from = pictures[m][t], x < from.width, y < from.height else { return nil }
        let (b, slot) = from.store.place(x, y)
        return canvases[m].blocks[b]?.original(from.target, slot) ?? from.store.getDeep(x, y)
    }
}

/// Texels in rows, each of a few ranges.
struct TexelRows {
    let lines: Range<Int>, columns: Range<Int>
    private var ranges: [[Range<Int>]]
    private(set) var count = 0

    /// Nothing outside of `lines` and `columns` is taken.
    init(lines: Range<Int>, columns: Range<Int>) {
        self.lines = lines
        self.columns = columns
        ranges = [[Range<Int>]](repeating: [], count: lines.count)
    }

    mutating func add(_ y: Int, _ row: Range<Int>) {
        let row = row.clamped(to: columns)
        guard lines.contains(y), !row.isEmpty else { return }
        let k = y - lines.lowerBound
        count += row.count
        if let last = ranges[k].last, last.lowerBound <= row.upperBound, row.lowerBound <= last.upperBound {
            count -= last.count + row.count
            let both = min(last.lowerBound, row.lowerBound)..<max(last.upperBound, row.upperBound)
            count += both.count
            ranges[k][ranges[k].count - 1] = both
        } else { ranges[k].append(row) }
    }

    subscript(y: Int) -> [Range<Int>] { lines.contains(y) ? ranges[y - lines.lowerBound] : [] }

    func contains(_ x: Int, _ y: Int) -> Bool {
        guard lines.contains(y) else { return false }
        return ranges[y - lines.lowerBound].contains { $0.contains(x) }
    }

    /// The 64 × 64 blocks that have some of them, in a texture with this many next to each other.
    func blocks(across: Int) -> [Int] {
        var out: [Int] = []
        var y = lines.lowerBound
        while y < lines.upperBound {
            let end = min(lines.upperBound, (y >> 6 + 1) << 6)
            var seen = [Bool](repeating: false, count: across)
            for line in y..<end {
                for r in ranges[line - lines.lowerBound] where !r.isEmpty {
                    for bx in r.lowerBound >> 6...(r.upperBound - 1) >> 6 { seen[bx] = true }
                }
            }
            for bx in 0..<across where seen[bx] { out.append((y >> 6) * across + bx) }
            y = end
        }
        return out
    }
}
