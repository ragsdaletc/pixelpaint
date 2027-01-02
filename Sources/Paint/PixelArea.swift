import Foundation
import simd

enum PixelTurn {
    case flipAcross, flipDown, clockwise

    func normal(_ p: SIMD4<UInt8>) -> SIMD4<UInt8> { flattened(normal(deepened(p))) }

    /// A normal map's pixel turned along with its place.
    func normal(_ p: SIMD4<UInt16>) -> SIMD4<UInt16> {
        switch self {
        case .flipAcross: return SIMD4(NormalMath.flippedGreen(p.x), p.y, p.z, p.w)
        case .flipDown: return SIMD4(p.x, NormalMath.flippedGreen(p.y), p.z, p.w)
        case .clockwise: return SIMD4(NormalMath.flippedGreen(p.y), p.x, p.z, p.w)
        }
    }
}

/// Some pixels of a texture: a box, and which pixels in it count. After a move it can hang over
/// the edge of the texture.
struct PixelArea: Equatable {
    private(set) var x: Int
    private(set) var y: Int
    private(set) var width: Int
    private(set) var height: Int
    private(set) var on: [Bool]
    /// How strongly each pixel counts, from 0 to 255, where the area has a soft edge.
    private(set) var fade: [UInt8]?

    @inline(__always) func contains(_ px: Int, _ py: Int) -> Bool {
        let i = px - x, j = py - y
        return i >= 0 && j >= 0 && i < width && j < height && on[j * width + i]
    }

    @inline(__always) func weight(_ px: Int, _ py: Int) -> Float {
        guard contains(px, py) else { return 0 }
        guard let fade else { return 1 }
        return Float(fade[(py - y) * width + px - x]) / 255
    }

    /// The same pixels, fading toward the edge over this many. The edge of the texture doesn't count as one.
    func softened(_ soft: Int, width w: Int, height h: Int) -> PixelArea {
        var area = self
        area.fade = nil
        guard soft > 0 else { return area }
        // One more pixel on each side, so the box itself has an edge.
        let bw = width + 2, bh = height + 2
        var all = [Bool](repeating: false, count: bw * bh)
        for j in 0..<bh {
            for i in 0..<bw {
                let px = x + i - 1, py = y + j - 1
                all[j * bw + i] = px < 0 || py < 0 || px >= w || py >= h || contains(px, py)
            }
        }
        let depth = SoftEdge.distances(all, width: bw, height: bh)
        area.fade = on.indices.map { k in
            guard on[k] else { return 0 }
            let d = depth[(k / width + 1) * bw + k % width + 1]
            return UInt8((SoftEdge.smooth(d / Float(soft + 1)) * 255).rounded())
        }
        return area
    }

    /// The pixels that are on in a whole `w` by `h` texture; nil if there are none.
    init?(width w: Int, height h: Int, _ all: [Bool]) {
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for j in 0..<h {
            for i in 0..<w where all[j * w + i] {
                x0 = min(x0, i); x1 = max(x1, i)
                y0 = min(y0, j); y1 = max(y1, j)
            }
        }
        guard x1 >= x0 else { return nil }
        (x, y, width, height) = (x0, y0, x1 - x0 + 1, y1 - y0 + 1)
        on = []
        on.reserveCapacity(width * height)
        for j in y0...y1 { on.append(contentsOf: all[(j * w + x0)...(j * w + x1)]) }
    }

    init?(width w: Int, height h: Int, pixels: [Int]) {
        var all = [Bool](repeating: false, count: w * h)
        for i in pixels where all.indices.contains(i) { all[i] = true }
        self.init(width: w, height: h, all)
    }

    /// The box with these two pixels in opposite corners.
    static func box(_ a: SIMD2<Int>, _ b: SIMD2<Int>, width w: Int, height h: Int) -> PixelArea? {
        let x0 = max(0, min(a.x, b.x)), x1 = min(w - 1, max(a.x, b.x))
        let y0 = max(0, min(a.y, b.y)), y1 = min(h - 1, max(a.y, b.y))
        guard x0 <= x1, y0 <= y1 else { return nil }
        var all = [Bool](repeating: false, count: w * h)
        for j in y0...y1 { for i in x0...x1 { all[j * w + i] = true } }
        return PixelArea(width: w, height: h, all)
    }

    /// The pixels whose middle is inside a drawn outline.
    static func inside(_ outline: [SIMD2<Float>], width w: Int, height h: Int) -> PixelArea? {
        guard outline.count > 2 else { return nil }
        var all = [Bool](repeating: false, count: w * h)
        for j in 0..<h {
            let row = Float(j) + 0.5
            var cuts = [Float]()
            for i in outline.indices {
                let a = outline[i], b = outline[(i + 1) % outline.count]
                if (a.y <= row) != (b.y <= row) { cuts.append(a.x + (row - a.y) / (b.y - a.y) * (b.x - a.x)) }
            }
            cuts.sort()
            for k in stride(from: 0, to: cuts.count - 1, by: 2) {
                let from = max(0, Int((cuts[k] - 0.5).rounded(.up))), to = min(w, Int((cuts[k + 1] - 0.5).rounded(.up)))
                if from < to { for i in from..<to { all[j * w + i] = true } }
            }
        }
        return PixelArea(width: w, height: h, all)
    }

    /// Every pixel of a `w` by `h` texture, on or off.
    func spread(width w: Int, height h: Int) -> [Bool] {
        var all = [Bool](repeating: false, count: w * h)
        for j in max(0, y)..<max(max(0, y), min(h, y + height)) {
            for i in max(0, x)..<max(max(0, x), min(w, x + width)) { all[j * w + i] = on[(j - y) * width + i - x] }
        }
        return all
    }

    static func combine(_ old: PixelArea?, _ new: PixelArea?, _ op: SelectionOp, width w: Int, height h: Int) -> PixelArea? {
        guard op != .replace, let old else { return op == .subtract ? nil : new }
        guard let new else { return old }
        var all = old.spread(width: w, height: h)
        let other = new.spread(width: w, height: h)
        for i in all.indices where other[i] { all[i] = op == .add }
        return PixelArea(width: w, height: h, all)
    }

    static func inverted(_ old: PixelArea?, width w: Int, height h: Int) -> PixelArea? {
        PixelArea(width: w, height: h, old?.spread(width: w, height: h).map { !$0 } ?? [Bool](repeating: true, count: w * h))
    }

    func moved(_ by: SIMD2<Int>) -> PixelArea {
        var area = self
        area.x += by.x
        area.y += by.y
        return area
    }

    /// Turned in place. Four quarter turns end up exactly where they started.
    func turned(_ turn: PixelTurn) -> PixelArea {
        var area = self
        area.on = Self.turned(on, width: width, height: height, turn)
        area.fade = fade.map { Self.turned($0, width: width, height: height, turn) }
        if turn == .clockwise {
            (area.width, area.height) = (height, width)
            area.x += (width - height) / 2
            area.y += (height - width) / 2
        }
        return area
    }

    static func turned<T>(_ list: [T], width w: Int, height h: Int, _ turn: PixelTurn) -> [T] {
        var out = list
        for j in 0..<h {
            for i in 0..<w {
                switch turn {
                case .flipAcross: out[j * w + w - 1 - i] = list[j * w + i]
                case .flipDown: out[(h - 1 - j) * w + i] = list[j * w + i]
                case .clockwise: out[i * h + h - 1 - j] = list[j * w + i]
                }
            }
        }
        return out
    }
}

/// The pixels picked on one texture. Painting there stays inside them.
struct PixelSelection {
    /// A new one for every change, so a view knows when to draw its outline again.
    let id = UUID()
    weak var material: PaintMaterial?
    let width: Int, height: Int
    let area: PixelArea

    init(_ material: PaintMaterial, _ area: PixelArea) {
        self.material = material
        (width, height) = (material.width, material.height)
        self.area = area
    }
}

enum SelectMethod: String, CaseIterable {
    case box = "Box", lasso = "Lasso", color = "Same color"
    var icon: String { self == .box ? "box" : (self == .lasso ? "lasso" : "picker") }
}

/// Copied pixels: one picture for each channel, or one for a mask (no channel).
struct PixelClip {
    let area: PixelArea
    let width: Int, height: Int
    let pieces: [(channel: Channel?, inverted: Bool, pixels: [SIMD4<UInt16>])]
}

/// Selected pixels lifted off a layer. They stay lifted until something else paints there, so
/// they can be moved again without taking what they were dropped on along.
final class PixelLift {
    var id: UUID?
    var area: PixelArea
    let targets: [PaintTarget]
    /// With 16 bits, whatever the layer has.
    var pixels: [[SIMD4<UInt16>]]
    /// What the layer has under the lifted pixels, while they show.
    var under: [[SIMD4<UInt16>]]?
    private var revisions: [Int] = []

    init(area: PixelArea, targets: [PaintTarget], pixels: [[SIMD4<UInt16>]]) {
        self.area = area
        self.targets = targets
        self.pixels = pixels
    }

    /// Whether nothing else has changed these layers since.
    func fits(_ selection: PixelSelection, _ now: [PaintTarget]) -> Bool {
        id == selection.id && now.count == targets.count
            && zip(now, targets).allSatisfy { $0.image === $1.image } && targets.map(\.image.revision) == revisions
    }

    /// The area's pixels, without those past the texture's edge or outside the selection. `faded`: a soft edge takes
    /// only part of them along.
    static func read(_ image: PixelImage, _ area: PixelArea, faded: Bool = false) -> [SIMD4<UInt16>] {
        var out = [SIMD4<UInt16>](repeating: .zero, count: area.width * area.height)
        for i in out.indices where area.on[i] {
            let x = area.x + i % area.width, y = area.y + i / area.width
            guard image.contains(x, y) else { continue }
            guard faded, let fade = area.fade else { out[i] = image.getDeep(x, y); continue }
            if image.deep {
                out[i] = image.getDeep(x, y)
                out[i].w = UInt16((Int(out[i].w) * Int(fade[i]) + 127) / 255)
            } else {
                var c = image.get(x, y)
                c.w = UInt8((Int(c.w) * Int(fade[i]) + 127) / 255)
                out[i] = deepened(c)
            }
        }
        return out
    }

    private static func rewrite(_ image: PixelImage, _ area: PixelArea, _ undo: UndoStack,
                                _ change: (Int, SIMD4<UInt16>) -> SIMD4<UInt16>) {
        let x0 = max(0, area.x), x1 = min(image.width, area.x + area.width)
        let y0 = max(0, area.y), y1 = min(image.height, area.y + area.height)
        guard x0 < x1, y0 < y1 else { return }
        let tile = UndoStack.tileSize
        for ty in y0 / tile...(y1 - 1) / tile {
            for tx in x0 / tile...(x1 - 1) / tile { undo.willModify(image: image, x: tx * tile, y: ty * tile) }
        }
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y - area.y) * area.width + x - area.x
                if area.on[i] { image.setDeep(x, y, change(i, image.getDeep(x, y))) }
            }
        }
        image.markDirtyRect(x0, y0, x1 - 1, y1 - 1)
    }

    /// Leaves a hole: empty on a layer, and on a mask the value that's most common around it.
    func cut(_ undo: UndoStack) {
        for target in targets {
            var fill = SIMD4<UInt8>.zero
            if target.isMask, !target.correction {
                var counts = [Int](repeating: 0, count: 256)
                let image = target.image
                for y in 0..<image.height { for x in 0..<image.width where !area.contains(x, y) { counts[Int(image.get(x, y).x)] += 1 } }
                let v = UInt8(counts.indices.max { counts[$0] < counts[$1] } ?? 255)
                fill = SIMD4(v, v, v, 255)
            }
            let fade = area.fade
            let deep = target.image.deep
            Self.rewrite(target.image, area, undo) { i, old in
                guard let part = fade?[i], part < 255 else { return deepened(fill) }
                let share = Float(part) / 255
                // An empty pixel has no color of its own, so only the amount goes down.
                if fill.w == 0 {
                    if deep { return SIMD4(old.x, old.y, old.z, UInt16.near(Float(old.w) * (1 - share))) }
                    let c = flattened(old)
                    return deepened(SIMD4(c.x, c.y, c.z, Painter.byte(Float(c.w) * (1 - share))))
                }
                let v = Painter.maskTexel(current: flattened(old).x, goal: fill.x, amount: share)
                return deepened(SIMD4(v, v, v, 255))
            }
        }
    }

    /// Takes the pixels away again, so what was under them shows.
    func hide(_ undo: UndoStack) {
        guard let under else { return }
        for (k, target) in targets.enumerated() { Self.rewrite(target.image, area, undo) { i, _ in under[k][i] } }
        self.under = nil
    }

    func show(at place: PixelArea, _ undo: UndoStack) {
        hide(undo)
        area = place
        under = targets.map { Self.read($0.image, place) }
        for (k, target) in targets.enumerated() {
            let piece = pixels[k], deep = target.image.deep
            Self.rewrite(target.image, place, undo) { i, old in
                let new = piece[i]
                if new.w == 0 { return old }
                if deep { return PixelMath.blend(new, opacity: Float(new.w) / 65535, over: old) }
                let c = flattened(new)
                return deepened(PixelMath.blend(c, opacity: Float(c.w) / 255, over: flattened(old)))
            }
        }
    }

    func settle(_ selection: PixelSelection) {
        id = selection.id
        revisions = targets.map(\.image.revision)
    }
}
