import Metal
import simd

/// An image (straight alpha) with 8 or 16 bits, stored in blocks that painting and drawing share. Row 0 is the top row.
/// Gray ones keep one value and the alpha for each pixel, and give it as all three colors.
final class PixelImage {
    let width: Int
    let height: Int
    let gray: Bool
    /// Whether it has 16 bits. `get` and `set` work with 8 bits all the same, `getDeep` and `setDeep` with 16.
    var deep: Bool { store.kind.isDeep }
    /// Never used twice while the app runs.
    let id = PixelImage.nextID()
    weak var maskCache: MaskCache?

    /// Copies share it until one of them is changed.
    private(set) var store: BlockStore
    private var texture: MTLTexture?
    private var uploadedRevision = -1

    /// Only valid if no other consumer uploaded part of the stroke in between.
    func pendingBounds(since revision: Int) -> CGRect? {
        guard revision == uploadedRevision, let d = dirty else { return nil }
        return CGRect(x: d.x0, y: d.y0, width: d.x1-d.x0+1, height: d.y1-d.y0+1)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// What changed since the last upload to `texture`.
    private var dirty: (x0: Int, y0: Int, x1: Int, y1: Int)?
    /// Bumped on every change, so thumbnails know when to re-render.
    private(set) var revision = 0

    convenience init(width: Int, height: Int, fill: SIMD4<UInt8> = .zero, gray: Bool = false, deep: Bool = false, room: Int = 0) {
        self.init(width: width, height: height, deepFill: deepened(fill), gray: gray, deep: deep, room: room)
    }

    init(width: Int, height: Int, deepFill fill: SIMD4<UInt16>, gray: Bool, deep: Bool, room: Int = 0) {
        self.width = width
        self.height = height
        self.gray = gray
        store = BlockStore(width: width, height: height, kind: .of(gray: gray, deep: deep),
                           blank: gray ? SIMD4(fill.x, fill.x, fill.x, fill.w) : fill, room: room)
    }

    init(width: Int, height: Int, gray: Bool, store: BlockStore) {
        self.width = width
        self.height = height
        self.gray = gray
        self.store = store
    }

    private static let ids = NSLock()
    private static var lastID: UInt64 = 0
    private static func nextID() -> UInt64 {
        ids.lock()
        defer { ids.unlock() }
        lastID += 1
        return lastID
    }

    /// The same picture. It takes no memory until one of the two changes.
    func copy() -> PixelImage { PixelImage(width: width, height: height, gray: gray, store: store) }

    /// Before anything is written: blocks that a copy or a save still uses stay as they are.
    func own() {
        if !isKnownUniquelyReferenced(&store) { store = store.copy() }
    }

    @inline(__always) func contains(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height
    }

    @inline(__always) func get(_ x: Int, _ y: Int) -> SIMD4<UInt8> { store.get(x, y) }
    @inline(__always) func getDeep(_ x: Int, _ y: Int) -> SIMD4<UInt16> { store.getDeep(x, y) }

    /// From 0 to 1, as exactly as the image has it.
    func value(_ x: Int, _ y: Int) -> SIMD4<Float> {
        deep ? SIMD4<Float>(store.getDeep(x, y)) / 65535 : SIMD4<Float>(store.get(x, y)) / 255
    }

    /// The pixel in the numbers `N` works with.
    @inline(__always) func pixel<N: PixelNumber>(_ x: Int, _ y: Int, _: N.Type) -> SIMD4<N> {
        let (b, slot) = store.place(x, y)
        guard let there = store.block(b) else { return N.blank(store) }
        return N.read(there, slot, store.kind)
    }

    func set(_ x: Int, _ y: Int, _ c: SIMD4<UInt8>) { put(x, y, c) }
    func setDeep(_ x: Int, _ y: Int, _ c: SIMD4<UInt16>) { put(x, y, c) }

    func put<N: PixelNumber>(_ x: Int, _ y: Int, _ c: SIMD4<N>) {
        own()
        let (b, slot) = store.place(x, y)
        if store.table[b] == 0, store.kept(c) == store.deepBlank { return }
        N.write(store.open(b), slot, store.kind, c)
    }

    /// The same picture with 16 bits, or rounded to 8. Itself if it has them already.
    func with(deep: Bool) -> PixelImage {
        if deep == self.deep { return self }
        if store.filled == 0 { return PixelImage(width: width, height: height, deepFill: store.deepBlank, gray: gray, deep: deep) }
        let from = store
        return Self.make(width: width, height: height, gray: gray, deep: deep, blank: from.deepBlank) { from.getDeep($0, $1) }
    }

    func markDirty(_ x: Int, _ y: Int) {
        markDirtyRect(x, y, x, y)
    }

    func markDirtyRect(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        own()
        changed(x0, y0, x1, y1, in: store)
    }

    /// The same for who has just written to `store`, which was the image's own then.
    func changed(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, in store: BlockStore) {
        maskCache?.invalidate(x0, y0, x1, y1)
        revision &+= 1
        if let d = dirty {
            dirty = (min(d.x0, x0), min(d.y0, y0), max(d.x1, x1), max(d.y1, y1))
        } else {
            dirty = (x0, y0, x1, y1)
        }
        let left = max(0, x0) >> 6, right = min(width - 1, x1) >> 6
        let top = max(0, y0) >> 6, bottom = min(height - 1, y1) >> 6
        guard left <= right, top <= bottom else { return }
        store.clock &+= 1
        for by in top...bottom { for bx in left...right { store.stamps[by * store.across + bx] = store.clock } }
    }

    // MARK: Whole images

    /// Every pixel as four bytes, row by row, whatever the image has.
    var pixels: [UInt8] {
        get {
            let store = self.store, w = width, h = height, side = BlockStore.side
            return [UInt8](unsafeUninitializedCapacity: w * h * 4) { out, count in
                let base = UnsafeMutableRawPointer(out.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: store.down) { by in
                    for y in by * side..<min(h, (by + 1) * side) {
                        var line = base + y * w * 4
                        for bx in 0..<store.across {
                            let n = min(side, w - bx * side), from = (y & 63) * side
                            let to = line.bindMemory(to: SIMD4<UInt8>.self, capacity: n)
                            if let place = store.block(by * store.across + bx) {
                                if store.kind == .color8 { memcpy(line, place + from * 4, n * 4) } else {
                                    for i in 0..<n { to[i] = BlockStore.read(place, from + i, store.kind) }
                                }
                            } else { to.update(repeating: store.blank, count: n) }
                            line += n * 4
                        }
                    }
                }
                count = w * h * 4
            }
        }
        set { take(newValue) }
    }

    /// Replaces every pixel. `bytes` must be exactly width * height * 4 long.
    func replacePixels(_ bytes: [UInt8]) {
        take(bytes)
        markDirtyRect(0, 0, width - 1, height - 1)
    }

    private func take(_ bytes: [UInt8]) {
        let wide = bytes.count == width * height * 8
        precondition(wide || bytes.count == width * height * 4, "replacePixels: size mismatch")
        let clock = store.clock &+ 1
        bytes.withUnsafeBytes { raw in
            let from = raw.baseAddress!, w = width
            if wide {
                store = Self.blocks(width, height, .of(gray: gray, deep: deep), blank: nil) { x, y -> SIMD4<UInt16> in
                    from.loadUnaligned(fromByteOffset: (y * w + x) * 8, as: SIMD4<UInt16>.self)
                }
                return
            }
            store = Self.blocks(width, height, .of(gray: gray, deep: deep), blank: nil) { x, y -> SIMD4<UInt8> in
                from.load(fromByteOffset: (y * w + x) * 4, as: SIMD4<UInt8>.self)
            }
        }
        store.clock = clock
        store.stamps.update(repeating: clock, count: store.count)
    }

    /// An image whose colors `color` gives. Several cores work on it at once.
    static func make(width: Int, height: Int, gray: Bool, blank: SIMD4<UInt8>? = .zero,
                     _ color: (Int, Int) -> SIMD4<UInt8>) -> PixelImage {
        PixelImage(width: width, height: height, gray: gray, store: blocks(width, height, .of(gray: gray, deep: false), blank: blank, color))
    }

    /// The same with more bits to begin with.
    static func make<N: PixelNumber>(width: Int, height: Int, gray: Bool, deep: Bool, blank: SIMD4<N>?,
                                     _ color: (Int, Int) -> SIMD4<N>) -> PixelImage {
        PixelImage(width: width, height: height, gray: gray, store: blocks(width, height, .of(gray: gray, deep: deep), blank: blank, color))
    }

    /// Without `blank`, the color of the first block that has only one.
    private static func blocks<N: PixelNumber>(_ width: Int, _ height: Int, _ kind: PixelKind, blank: SIMD4<N>?,
                                               _ color: (Int, Int) -> SIMD4<N>) -> BlockStore {
        let side = BlockStore.side, gray = kind.isGray
        func fill(_ b: Int, _ across: Int, _ out: UnsafeMutablePointer<SIMD4<N>>, _ outside: SIMD4<N>) {
            let x0 = b % across * side, y0 = b / across * side
            let w = min(side, width - x0), h = min(side, height - y0)
            for j in 0..<h {
                let row = out + j * side
                for i in 0..<w {
                    let c = color(x0 + i, y0 + j)
                    row[i] = gray ? SIMD4(c.x, c.x, c.x, c.w) : c
                }
                if w < side { (row + w).update(repeating: outside, count: side - w) }
            }
            if h < side { (out + h * side).update(repeating: outside, count: (side - h) * side) }
        }
        func only(_ out: UnsafePointer<SIMD4<N>>) -> Bool {
            memcmp(out, out + 1, (BlockStore.pixels - 1) * MemoryLayout<SIMD4<N>>.stride) == 0
        }
        let across = (width + side - 1) / side, count = across * ((height + side - 1) / side)
        var blank = blank
        if blank == nil {
            withUnsafeTemporaryAllocation(of: SIMD4<N>.self, capacity: BlockStore.pixels) { scratch in
                guard let out = scratch.baseAddress else { return }
                for b in 0..<count {
                    // Most blocks with more than one color show it in their corners.
                    let x = b % across * side, y = b / across * side, first = color(x, y)
                    guard color(min(width, x + side) - 1, min(height, y + side) - 1) == first else { continue }
                    fill(b, across, out, gray ? SIMD4(first.x, first.x, first.x, first.w) : first)
                    if only(out) { blank = out[0]; break }
                }
            }
        }
        let store = BlockStore(width: width, height: height, kind: kind, blank: N.deep(blank ?? .zero), room: count)
        let empty = N.blank(store)
        DispatchQueue.concurrentPerform(iterations: count) { b in
            withUnsafeTemporaryAllocation(of: SIMD4<N>.self, capacity: BlockStore.pixels) { scratch in
                guard let out = scratch.baseAddress else { return }
                fill(b, across, out, empty)
                if store.kept(out[0]) == store.deepBlank, only(out) { return }
                store.put(out, into: b)
            }
        }
        store.trim()
        return store
    }

    /// Takes over a picture of the same size and says which part of it was different, or nil if nothing was.
    func update(_ color: (Int, Int) -> SIMD4<UInt8>) -> (x0: Int, y0: Int, x1: Int, y1: Int)? { takeOver(color) }

    /// The same from rows of pixels with 8 or 16 bits for each number.
    func update(rows: [UInt8]) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        let w = width
        return rows.withUnsafeBytes { raw in
            guard let from = raw.baseAddress else { return nil }
            if rows.count == width * height * 8 {
                return takeOver { x, y -> SIMD4<UInt16> in from.loadUnaligned(fromByteOffset: (y * w + x) * 8, as: SIMD4<UInt16>.self) }
            }
            precondition(rows.count == width * height * 4, "update: size mismatch")
            return takeOver { x, y -> SIMD4<UInt8> in from.loadUnaligned(fromByteOffset: (y * w + x) * 4, as: SIMD4<UInt8>.self) }
        }
    }

    private func takeOver<N: PixelNumber>(_ color: (Int, Int) -> SIMD4<N>) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        own()
        let store = self.store, side = BlockStore.side, w = width, h = height
        var differs = [Bool](repeating: false, count: store.count)
        store.reserve(store.count - store.filled)
        let kind = store.kind
        differs.withUnsafeMutableBufferPointer { differs in
            let found = differs.baseAddress!
            DispatchQueue.concurrentPerform(iterations: store.count) { b in
                let x0 = b % store.across * side, y0 = b / store.across * side
                var place = store.block(b)
                for y in y0..<min(h, y0 + side) {
                    for x in x0..<min(w, x0 + side) {
                        let c = store.kept(color(x, y)), slot = (y - y0) * side + x - x0
                        if c == (place.map { BlockStore.readDeep($0, slot, kind) } ?? store.deepBlank) { continue }
                        let to = place ?? store.open(b)
                        place = to
                        BlockStore.writeDeep(to, slot, kind, c)
                        found[b] = true
                    }
                }
            }
        }
        store.trim()
        var rect: (x0: Int, y0: Int, x1: Int, y1: Int)?
        for b in differs.indices where differs[b] {
            let x = b % store.across * side, y = b / store.across * side
            let r = rect ?? (x, y, x, y)
            rect = (min(r.x0, x), min(r.y0, y), max(r.x1, min(w, x + side) - 1), max(r.y1, min(h, y + side) - 1))
        }
        if let r = rect { changed(r.x0, r.y0, r.x1, r.y1, in: store) }
        return rect
    }

    /// Whether every pixel is clear or black, without its alpha.
    var isBlack: Bool {
        let none = store.deepBlank, empty = none.x | none.y | none.z == 0
        for b in 0..<store.count {
            guard let place = store.block(b) else {
                if !empty { return false }
                continue
            }
            let x0 = b % store.across * BlockStore.side, y0 = b / store.across * BlockStore.side
            for j in 0..<min(BlockStore.side, height - y0) {
                for i in 0..<min(BlockStore.side, width - x0) {
                    let c = BlockStore.readDeep(place, j * BlockStore.side + i, store.kind)
                    if c.x | c.y | c.z != 0 { return false }
                }
            }
        }
        return true
    }

    /// Blocks that became blank again give their memory back.
    func dropBlank(_ blocks: Set<Int>) {
        for b in blocks where store.table[b] != 0 && store.isBlank(b) {
            own()
            store.close(b)
        }
    }

    // MARK: On the graphics chip

    /// What a shader needs to read the image straight from its blocks.
    var layout: BlockStore.Layout {
        var blank = unsafeBitCast(store.blank, to: UInt32.self), rest: UInt32 = 0
        if deep {
            let c = store.deepBlank
            blank = UInt32(c.x) | UInt32(c.y) << 16
            rest = UInt32(c.z) | UInt32(c.w) << 16
        }
        return BlockStore.Layout(across: UInt32(store.across), kind: store.kind.code, blank: blank, blankRest: rest,
                                 size: UInt32(width) | UInt32(height) << 16)
    }

    /// A texture with the same pixels, for shaders that filter or read at any place. Only what changed is copied.
    /// It's dropped when it isn't used for a while (see `PictureTextures`).
    func gpuTexture() -> MTLTexture {
        let tex: MTLTexture
        if let texture { tex = texture } else {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: deep ? .rgba16Unorm : .rgba8Unorm, width: width, height: height, mipmapped: false)
            desc.usage = [.shaderRead]
            desc.storageMode = .shared
            guard let made = GPU.shared.device.makeTexture(descriptor: desc) else { fatalError("Texture creation failed") }
            tex = made
            texture = made
            dirty = (0, 0, width - 1, height - 1)
        }
        PictureTextures.shared.used(self, bytes: width * height * (deep ? 8 : 4))
        if let d = dirty {
            uploadedRevision = revision
            dirty = nil
            let x0 = max(0, d.x0), y0 = max(0, d.y0), x1 = min(width - 1, d.x1), y1 = min(height - 1, d.y1)
            if deep { upload(x0, y0, x1, y1, to: tex, UInt16.self) } else { upload(x0, y0, x1, y1, to: tex, UInt8.self) }
        }
        return tex
    }

    private func upload<N: PixelNumber>(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, to tex: MTLTexture, _: N.Type) {
        guard x0 <= x1, y0 <= y1 else { return }
        let side = BlockStore.side, store = self.store, size = MemoryLayout<SIMD4<N>>.stride
        withUnsafeTemporaryAllocation(of: SIMD4<N>.self, capacity: BlockStore.pixels) { scratch in
            guard let out = scratch.baseAddress else { return }
            var plain = false
            for by in y0 / side...y1 / side {
                for bx in x0 / side...x1 / side {
                    let x = bx * side, y = by * side
                    let left = max(x0, x), top = max(y0, y), right = min(x1, x + side - 1), bottom = min(y1, y + side - 1)
                    let region = MTLRegionMake2D(left, top, right - left + 1, bottom - top + 1)
                    let first = (top - y) * side + left - x
                    let place = store.block(by * store.across + bx)
                    if let place, !store.kind.isGray {
                        tex.replace(region: region, mipmapLevel: 0, withBytes: place + first * size, bytesPerRow: side * size)
                        continue
                    }
                    if let place {
                        for i in 0..<BlockStore.pixels { out[i] = N.read(place, i, store.kind) }
                        plain = false
                    } else if !plain {
                        out.update(repeating: N.blank(store), count: BlockStore.pixels)
                        plain = true
                    }
                    tex.replace(region: region, mipmapLevel: 0, withBytes: out + first, bytesPerRow: side * size)
                }
            }
        }
    }

    /// The next use makes a new one.
    func dropTexture() {
        texture = nil
        uploadedRevision = -1
    }

    // MARK: Sizes

    func resized(width newW: Int, height newH: Int, smooth: Bool) -> PixelImage {
        smooth ? resizedSmooth(width: newW, height: newH) : resizedNearest(width: newW, height: newH)
    }

    /// Averages the pixels that become one, and blends between them where one becomes several.
    func resizedSmooth(width newW: Int, height newH: Int) -> PixelImage {
        guard newW != width || newH != height else { return copy() }
        if store.filled == 0 { return PixelImage(width: newW, height: newH, deepFill: store.deepBlank, gray: gray, deep: deep) }
        return deep ? averaged(newW, newH, UInt16.self) : averaged(newW, newH, UInt8.self)
    }

    /// Which old pixels a new one is made of, along one side.
    private struct Mix { var first: Int; var weights: [Float] }

    private func averaged<N: PixelNumber>(_ newW: Int, _ newH: Int, _: N.Type) -> PixelImage {
        func mixes(_ old: Int, _ new: Int) -> [Mix] {
            let scale = Float(old) / Float(new)
            return (0..<new).map { i in
                if scale > 1 {
                    let from = Float(i) * scale, to = Float(i + 1) * scale
                    let first = min(old - 1, Int(from)), last = max(first, min(old - 1, Int(to.rounded(.up)) - 1))
                    let weights = (first...last).map { max(0, min(to, Float($0 + 1)) - max(from, Float($0))) / scale }
                    return Mix(first: first, weights: weights)
                }
                let at = (Float(i) + 0.5) * scale - 0.5
                let low = Int(at.rounded(.down)), part = at - Float(low)
                if low < 0 { return Mix(first: 0, weights: [1]) }
                if low >= old - 1 { return Mix(first: old - 1, weights: [1]) }
                return Mix(first: low, weights: [1 - part, part])
            }
        }
        let across = mixes(width, newW), down = mixes(height, newH)
        // Colors count by how much of them there is, so clear pixels don't darken an edge.
        return Self.make(width: newW, height: newH, gray: gray, deep: deep, blank: N.blank(store)) { x, y -> SIMD4<N> in
            let column = across[x], row = down[y]
            var sum = SIMD4<Float>.zero
            for (j, high) in row.weights.enumerated() {
                var line = SIMD4<Float>.zero
                for (i, wide) in column.weights.enumerated() {
                    let c = self.pixel(column.first + i, row.first + j, N.self)
                    let p = SIMD4(c.x.float, c.y.float, c.z.float, c.w.float)
                    line += SIMD4(p.x * p.w, p.y * p.w, p.z * p.w, p.w) * wide
                }
                sum += line * high
            }
            guard sum.w > 0.001 else { return .zero }
            return SIMD4(N.near(sum.x / sum.w), N.near(sum.y / sum.w), N.near(sum.z / sum.w), N.near(sum.w))
        }
    }

    /// Nearest-neighbor resample: pixels stay hard.
    func resizedNearest(width newW: Int, height newH: Int) -> PixelImage {
        if store.filled == 0 { return PixelImage(width: newW, height: newH, deepFill: store.deepBlank, gray: gray, deep: deep) }
        let store = self.store, w = width, h = height
        if deep {
            return Self.make(width: newW, height: newH, gray: gray, deep: true, blank: store.deepBlank) { x, y -> SIMD4<UInt16> in
                store.getDeep(min(w - 1, x * w / newW), min(h - 1, y * h / newH))
            }
        }
        return Self.make(width: newW, height: newH, gray: gray, blank: store.blank) { x, y in
            store.get(min(w - 1, x * w / newW), min(h - 1, y * h / newH))
        }
    }
}

/// The textures that images made for shaders. Ones that haven't been used for a while go when there are too many.
final class PictureTextures {
    static let shared = PictureTextures()
    /// Four 4096 × 4096 pictures.
    static let limit = 256 * 1024 * 1024
    /// In seconds. What's in use in one frame or the next has to stay.
    static let rest: TimeInterval = 2

    private struct Entry { weak var image: PixelImage?; var bytes: Int; var time: TimeInterval }
    private var entries: [UInt64: Entry] = [:]
    private let lock = NSLock()

    func used(_ image: PixelImage, bytes: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        let isNew = entries[image.id] == nil
        entries[image.id] = Entry(image: image, bytes: bytes, time: now)
        guard isNew else { return }
        entries = entries.filter { $0.value.image != nil }
        var total = entries.values.reduce(0) { $0 + $1.bytes }
        guard total > Self.limit else { return }
        for (id, entry) in entries.sorted(by: { $0.value.time < $1.value.time }) where now - entry.time > Self.rest {
            entry.image?.dropTexture()
            entries[id] = nil
            total -= entry.bytes
            if total <= Self.limit { return }
        }
    }

    /// Memory is short: everything that isn't in use right now.
    func releaseAll() {
        lock.lock()
        defer { lock.unlock() }
        for entry in entries.values { entry.image?.dropTexture() }
        entries = [:]
    }
}
