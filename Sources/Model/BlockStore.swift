import Foundation
import Metal
import simd

/// The pixels of one image, in blocks of 64 × 64. Blocks that hold nothing but the image's `blank` color take no memory.
/// Painting and drawing use the same copy: it all lies in one buffer, a table first and the blocks after it.
final class BlockStore {
    static let side = 64
    static let pixels = side * side

    let across: Int, down: Int
    let kind: PixelKind
    let deepBlank: SIMD4<UInt16>
    /// The same in 8 bits.
    let blank: SIMD4<UInt8>
    private(set) var buffer: MTLBuffer
    /// For each block, one more than its place among the blocks in memory, or 0 for a blank one.
    private(set) var table: UnsafeMutablePointer<UInt32>
    private(set) var data: UnsafeMutableRawPointer
    /// Counts up whenever a block changes, so saving knows which ones are new.
    let stamps: UnsafeMutablePointer<UInt32>
    var clock: UInt32 = 0
    private var capacity: Int
    private var used = 0
    private var spare: [UInt32] = []
    private let lock = NSLock()

    var count: Int { across * down }
    @inline(__always) var blockBytes: Int { Self.pixels * kind.bytes }
    /// Where the blocks start in the buffer.
    var tableBytes: Int { Self.tableBytes(count) }
    var bytes: Int { buffer.length }
    /// Blocks that aren't blank.
    var filled: Int { used - spare.count }

    private static func tableBytes(_ count: Int) -> Int { (count * 4 + 255) / 256 * 256 }

    private static func memory(_ length: Int) -> MTLBuffer {
        guard let buffer = GPU.shared.device.makeBuffer(length: length, options: .storageModeShared) else {
            fatalError("Out of memory for textures")
        }
        return buffer
    }

    /// `room`: for how many blocks there's memory to begin with.
    init(width: Int, height: Int, kind: PixelKind, blank: SIMD4<UInt16>, room: Int = 0) {
        across = (max(1, width) + Self.side - 1) / Self.side
        down = (max(1, height) + Self.side - 1) / Self.side
        self.kind = kind
        self.blank = flattened(blank)
        deepBlank = kind.isDeep ? blank : deepened(flattened(blank))
        let count = across * down
        capacity = min(count, max(0, room))
        let first = Self.tableBytes(count)
        buffer = Self.memory(first + capacity * Self.pixels * kind.bytes)
        table = buffer.contents().bindMemory(to: UInt32.self, capacity: count)
        table.update(repeating: 0, count: count)
        data = buffer.contents() + first
        stamps = UnsafeMutablePointer<UInt32>.allocate(capacity: count)
        stamps.initialize(repeating: 0, count: count)
    }

    private init(copying other: BlockStore) {
        across = other.across
        down = other.down
        kind = other.kind
        blank = other.blank
        deepBlank = other.deepBlank
        clock = other.clock
        used = other.used
        spare = other.spare
        let count = across * down
        // A little more than what's there, as it's copied to be painted on.
        capacity = min(count, other.used + 4)
        let first = Self.tableBytes(count)
        buffer = Self.memory(first + capacity * Self.pixels * kind.bytes)
        memcpy(buffer.contents(), other.buffer.contents(), first + used * Self.pixels * kind.bytes)
        table = buffer.contents().bindMemory(to: UInt32.self, capacity: count)
        data = buffer.contents() + first
        stamps = UnsafeMutablePointer<UInt32>.allocate(capacity: count)
        stamps.initialize(from: other.stamps, count: count)
    }

    deinit { stamps.deallocate() }

    func copy() -> BlockStore { BlockStore(copying: self) }

    /// A block's pixels, or nil if it's blank.
    @inline(__always) func block(_ b: Int) -> UnsafeMutableRawPointer? {
        let n = table[b]
        return n == 0 ? nil : data + Int(n - 1) * blockBytes
    }

    /// A block's pixels to write to. Several cores can call this once `reserve` has made room.
    func open(_ b: Int) -> UnsafeMutableRawPointer {
        if let there = block(b) { return there }
        lock.lock()
        defer { lock.unlock() }
        if let there = block(b) { return there }
        if spare.isEmpty, used == capacity { grow(by: 1) }
        let n = spare.popLast() ?? UInt32(used)
        if Int(n) == used { used += 1 }
        let place = data + Int(n) * blockBytes
        clear(place)
        table[b] = n + 1
        return place
    }

    /// Makes a block blank again.
    func close(_ b: Int) {
        guard table[b] != 0 else { return }
        spare.append(table[b] - 1)
        table[b] = 0
    }

    /// Makes sure this many more blocks fit without moving the others.
    func reserve(_ more: Int) {
        let short = more - spare.count - (capacity - used)
        if short > 0 { grow(by: short) }
    }

    /// The old buffer lives on until the graphics chip is done with it.
    private func grow(by more: Int) {
        let next = min(count, max(capacity + more, capacity + capacity / 2, 2))
        precondition(next > capacity, "An image has no more blocks than this")
        resize(next)
    }

    private func resize(_ next: Int) {
        let first = tableBytes, made = Self.memory(first + next * blockBytes)
        memcpy(made.contents(), buffer.contents(), first + used * blockBytes)
        buffer = made
        capacity = next
        table = made.contents().bindMemory(to: UInt32.self, capacity: count)
        data = made.contents() + first
    }

    /// Gives back memory that was only made ready.
    func trim() {
        if capacity > used + 4 { resize(used) }
    }

    private func clear(_ place: UnsafeMutableRawPointer) {
        // The first pixel, and then all there is so far again and again.
        Self.writeDeep(place, 0, kind, deepBlank)
        var done = kind.bytes
        while done < blockBytes {
            memcpy(place + done, place, done)
            done *= 2
        }
    }

    /// Whether a block that takes memory holds nothing but the blank color.
    func isBlank(_ b: Int) -> Bool {
        guard let place = block(b) else { return true }
        guard Self.readDeep(place, 0, kind) == deepBlank else { return false }
        // The same as itself moved by one pixel: every pixel is like the one before it.
        return memcmp(place, place + kind.bytes, blockBytes - kind.bytes) == 0
    }

    // MARK: Pixels

    @inline(__always) static func read(_ place: UnsafeRawPointer, _ slot: Int, _ kind: PixelKind) -> SIMD4<UInt8> {
        if kind == .color8 { return place.load(fromByteOffset: slot * 4, as: SIMD4<UInt8>.self) }
        if kind.isDeep { return flattened(loadDeep(place, slot, kind)) }
        let v = place.load(fromByteOffset: slot * 2, as: UInt8.self)
        return SIMD4(v, v, v, place.load(fromByteOffset: slot * 2 + 1, as: UInt8.self))
    }

    @inline(__always) static func write(_ place: UnsafeMutableRawPointer, _ slot: Int, _ kind: PixelKind, _ c: SIMD4<UInt8>) {
        if kind == .color8 { place.storeBytes(of: c, toByteOffset: slot * 4, as: SIMD4<UInt8>.self); return }
        if kind.isDeep { storeDeep(place, slot, kind, deepened(c)); return }
        place.storeBytes(of: c.x, toByteOffset: slot * 2, as: UInt8.self)
        place.storeBytes(of: c.w, toByteOffset: slot * 2 + 1, as: UInt8.self)
    }

    @inline(__always) static func readDeep(_ place: UnsafeRawPointer, _ slot: Int, _ kind: PixelKind) -> SIMD4<UInt16> {
        kind.isDeep ? loadDeep(place, slot, kind) : deepened(read(place, slot, kind))
    }

    @inline(__always) static func writeDeep(_ place: UnsafeMutableRawPointer, _ slot: Int, _ kind: PixelKind, _ c: SIMD4<UInt16>) {
        if kind.isDeep { storeDeep(place, slot, kind, c) } else { write(place, slot, kind, flattened(c)) }
    }

    @inline(__always) private static func loadDeep(_ place: UnsafeRawPointer, _ slot: Int, _ kind: PixelKind) -> SIMD4<UInt16> {
        if kind == .color16 { return place.load(fromByteOffset: slot * 8, as: SIMD4<UInt16>.self) }
        let v = place.load(fromByteOffset: slot * 4, as: UInt16.self)
        return SIMD4(v, v, v, place.load(fromByteOffset: slot * 4 + 2, as: UInt16.self))
    }

    @inline(__always) private static func storeDeep(_ place: UnsafeMutableRawPointer, _ slot: Int, _ kind: PixelKind, _ c: SIMD4<UInt16>) {
        if kind == .color16 { place.storeBytes(of: c, toByteOffset: slot * 8, as: SIMD4<UInt16>.self); return }
        place.storeBytes(of: c.x, toByteOffset: slot * 4, as: UInt16.self)
        place.storeBytes(of: c.w, toByteOffset: slot * 4 + 2, as: UInt16.self)
    }

    /// What the color comes back as: a gray image only keeps one value of it, and one with 8 bits rounds it.
    @inline(__always) func kept<N: PixelNumber>(_ c: SIMD4<N>) -> SIMD4<UInt16> {
        let c = kind.isDeep ? N.deep(c) : deepened(N.bytes(c))
        return kind.isGray ? SIMD4(c.x, c.x, c.x, c.w) : c
    }

    /// The block a pixel is in, and where in it.
    @inline(__always) func place(_ x: Int, _ y: Int) -> (block: Int, slot: Int) {
        ((y >> 6) * across + (x >> 6), (y & 63) << 6 | (x & 63))
    }

    @inline(__always) func get(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let (b, slot) = place(x, y)
        guard let there = block(b) else { return blank }
        return Self.read(there, slot, kind)
    }

    @inline(__always) func getDeep(_ x: Int, _ y: Int) -> SIMD4<UInt16> {
        let (b, slot) = place(x, y)
        guard let there = block(b) else { return deepBlank }
        return Self.readDeep(there, slot, kind)
    }

    /// Writes a whole block.
    func put<N: PixelNumber>(_ colors: UnsafePointer<SIMD4<N>>, into b: Int) {
        let place = open(b), kind = self.kind
        if !kind.isGray, kind.isDeep == N.isDeep { memcpy(place, colors, blockBytes); return }
        for i in 0..<Self.pixels { N.write(place, i, kind, colors[i]) }
    }

    // MARK: Drawing

    /// What a shader needs to read the blocks. BlockRead.h has the same.
    struct Layout {
        var across: UInt32
        /// A PixelKind's code.
        var kind: UInt32
        /// The blank color, as four bytes, or its first two numbers with 16 bits.
        var blank: UInt32
        /// Its other two numbers with 16 bits.
        var blankRest: UInt32
        /// The image's size, 16 bits each.
        var size: UInt32

        static let none = Layout(across: 1, kind: 4, blank: 0, blankRest: 0, size: 0x10001)
    }
}
