import Metal
import simd

/// An 8-bit image (straight alpha), stored in blocks that painting and drawing share. Row 0 is the top row.
/// Gray ones keep one value and the alpha for each pixel, and give it as all three colors.
final class PixelImage {
    let width: Int
    let height: Int
    let gray: Bool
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

    init(width: Int, height: Int, fill: SIMD4<UInt8> = .zero, gray: Bool = false, room: Int = 0) {
        self.width = width
        self.height = height
        self.gray = gray
        store = BlockStore(width: width, height: height, depth: gray ? 2 : 4,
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

    func set(_ x: Int, _ y: Int, _ c: SIMD4<UInt8>) {
        own()
        let (b, slot) = store.place(x, y)
        if store.table[b] == 0, store.kept(c) == store.blank { return }
        BlockStore.write(store.open(b), slot, store.depth, c)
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

    /// Every pixel as four bytes, row by row.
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
                                if store.depth == 4 { memcpy(line, place + from * 4, n * 4) } else {
                                    for i in 0..<n { to[i] = BlockStore.read(place, from + i, 2) }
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
        precondition(bytes.count == width * height * 4, "replacePixels: size mismatch")
        let clock = store.clock &+ 1
        bytes.withUnsafeBytes { raw in
            let from = raw.baseAddress!, w = width
            store = Self.blocks(width, height, gray: gray, blank: nil) { x, y in
                from.load(fromByteOffset: (y * w + x) * 4, as: SIMD4<UInt8>.self)
            }
        }
        store.clock = clock
        store.stamps.update(repeating: clock, count: store.count)
    }

    /// An image whose colors `color` gives. Several cores work on it at once.
    static func make(width: Int, height: Int, gray: Bool, blank: SIMD4<UInt8>? = .zero,
                     _ color: (Int, Int) -> SIMD4<UInt8>) -> PixelImage {
        PixelImage(width: width, height: height, gray: gray, store: blocks(width, height, gray: gray, blank: blank, color))
    }

    /// Without `blank`, the color of the first block that has only one.
    private static func blocks(_ width: Int, _ height: Int, gray: Bool, blank: SIMD4<UInt8>?,
                               _ color: (Int, Int) -> SIMD4<UInt8>) -> BlockStore {
        let side = BlockStore.side
        func fill(_ b: Int, _ across: Int, _ out: UnsafeMutablePointer<SIMD4<UInt8>>, _ outside: SIMD4<UInt8>) {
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
        func only(_ out: UnsafePointer<SIMD4<UInt8>>) -> Bool { memcmp(out, out + 1, (BlockStore.pixels - 1) * 4) == 0 }
        let across = (width + side - 1) / side, count = across * ((height + side - 1) / side)
        var blank = blank
        if blank == nil {
            withUnsafeTemporaryAllocation(of: SIMD4<UInt8>.self, capacity: BlockStore.pixels) { scratch in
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
        let store = BlockStore(width: width, height: height, depth: gray ? 2 : 4, blank: blank ?? .zero, room: count)
        DispatchQueue.concurrentPerform(iterations: count) { b in
            withUnsafeTemporaryAllocation(of: SIMD4<UInt8>.self, capacity: BlockStore.pixels) { scratch in
                guard let out = scratch.baseAddress else { return }
                fill(b, across, out, store.blank)
                if out[0] == store.blank, only(out) { return }
                store.put(out, into: b)
            }
        }
        store.trim()
        return store
    }

    /// Takes over a picture of the same size and says which part of it was different, or nil if nothing was.
    func update(_ color: (Int, Int) -> SIMD4<UInt8>) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        own()
        let store = self.store, side = BlockStore.side, w = width, h = height
        var differs = [Bool](repeating: false, count: store.count)
        store.reserve(store.count - store.filled)
        differs.withUnsafeMutableBufferPointer { differs in
            let found = differs.baseAddress!
            DispatchQueue.concurrentPerform(iterations: store.count) { b in
                let x0 = b % store.across * side, y0 = b / store.across * side
                var place = store.block(b)
                for y in y0..<min(h, y0 + side) {
                    for x in x0..<min(w, x0 + side) {
                        let c = store.kept(color(x, y)), slot = (y - y0) * side + x - x0
                        if c == (place.map { BlockStore.read($0, slot, store.depth) } ?? store.blank) { continue }
                        let to = place ?? store.open(b)
                        place = to
                        BlockStore.write(to, slot, store.depth, c)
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
        let empty = store.blank.x | store.blank.y | store.blank.z == 0
        for b in 0..<store.count {
            guard let place = store.block(b) else {
                if !empty { return false }
                continue
            }
            let x0 = b % store.across * BlockStore.side, y0 = b / store.across * BlockStore.side
            for j in 0..<min(BlockStore.side, height - y0) {
                for i in 0..<min(BlockStore.side, width - x0) {
                    let c = BlockStore.read(place, j * BlockStore.side + i, store.depth)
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
        BlockStore.Layout(across: UInt32(store.across), depth: UInt32(store.depth),
                          blank: unsafeBitCast(store.blank, to: UInt32.self), size: UInt32(width) | UInt32(height) << 16)
    }

    /// A texture with the same pixels, for shaders that filter or read at any place. Only what changed is copied.
    /// It's dropped when it isn't used for a while (see `PictureTextures`).
    func gpuTexture() -> MTLTexture {
        let tex: MTLTexture
        if let texture { tex = texture } else {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            desc.usage = [.shaderRead]
            desc.storageMode = .shared
            guard let made = GPU.shared.device.makeTexture(descriptor: desc) else { fatalError("Texture creation failed") }
            tex = made
            texture = made
            dirty = (0, 0, width - 1, height - 1)
        }
        PictureTextures.shared.used(self, bytes: width * height * 4)
        if let d = dirty {
            uploadedRevision = revision
            dirty = nil
            upload(max(0, d.x0), max(0, d.y0), min(width - 1, d.x1), min(height - 1, d.y1), to: tex)
        }
        return tex
    }

    private func upload(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, to tex: MTLTexture) {
        guard x0 <= x1, y0 <= y1 else { return }
        let side = BlockStore.side, store = self.store
        withUnsafeTemporaryAllocation(of: SIMD4<UInt8>.self, capacity: BlockStore.pixels) { scratch in
            guard let out = scratch.baseAddress else { return }
            var plain = false
            for by in y0 / side...y1 / side {
                for bx in x0 / side...x1 / side {
                    let x = bx * side, y = by * side
                    let left = max(x0, x), top = max(y0, y), right = min(x1, x + side - 1), bottom = min(y1, y + side - 1)
                    let region = MTLRegionMake2D(left, top, right - left + 1, bottom - top + 1)
                    let first = (top - y) * side + left - x
                    let place = store.block(by * store.across + bx)
                    if let place, store.depth == 4 {
                        tex.replace(region: region, mipmapLevel: 0, withBytes: place + first * 4, bytesPerRow: side * 4)
                        continue
                    }
                    if let place {
                        for i in 0..<BlockStore.pixels { out[i] = BlockStore.read(place, i, 2) }
                        plain = false
                    } else if !plain {
                        out.update(repeating: store.blank, count: BlockStore.pixels)
                        plain = true
                    }
                    tex.replace(region: region, mipmapLevel: 0, withBytes: out + first, bytesPerRow: side * 4)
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
        if store.filled == 0 { return PixelImage(width: newW, height: newH, fill: store.blank, gray: gray) }
        // Which old pixels a new one is made of, along one side.
        struct Mix { var first: Int; var weights: [Float] }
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
        return Self.make(width: newW, height: newH, gray: gray, blank: store.blank) { x, y in
            let column = across[x], row = down[y]
            var sum = SIMD4<Float>.zero
            for (j, high) in row.weights.enumerated() {
                var line = SIMD4<Float>.zero
                for (i, wide) in column.weights.enumerated() {
                    let p = SIMD4<Float>(self.get(column.first + i, row.first + j))
                    line += SIMD4(p.x * p.w, p.y * p.w, p.z * p.w, p.w) * wide
                }
                sum += line * high
            }
            guard sum.w > 0.001 else { return .zero }
            let c = SIMD4(sum.x / sum.w, sum.y / sum.w, sum.z / sum.w, sum.w)
            return SIMD4<UInt8>(clamping: SIMD4<Int32>(c.rounded(.toNearestOrAwayFromZero)))
        }
    }

    /// Nearest-neighbor resample: pixels stay hard.
    func resizedNearest(width newW: Int, height newH: Int) -> PixelImage {
        if store.filled == 0 { return PixelImage(width: newW, height: newH, fill: store.blank, gray: gray) }
        let store = self.store, w = width, h = height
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
