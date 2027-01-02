import Foundation
import Metal
import simd

/// The pixels of one image, in blocks of 64 × 64. Blocks that hold nothing but the image's `blank` color take no memory.
/// Painting and drawing use the same copy: it all lies in one buffer, a table first and the blocks after it.
final class BlockStore {
    static let side = 64
    static let pixels = side * side

    let across: Int, down: Int
    /// Bytes per pixel: 4 for a color, or 2 for one value and its coverage.
    let depth: Int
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
    var blockBytes: Int { Self.pixels * depth }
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
    init(width: Int, height: Int, depth: Int, blank: SIMD4<UInt8>, room: Int = 0) {
        across = (max(1, width) + Self.side - 1) / Self.side
        down = (max(1, height) + Self.side - 1) / Self.side
        self.depth = depth
        self.blank = blank
        let count = across * down
        capacity = min(count, max(0, room))
        let first = Self.tableBytes(count)
        buffer = Self.memory(first + capacity * Self.pixels * depth)
        table = buffer.contents().bindMemory(to: UInt32.self, capacity: count)
        table.update(repeating: 0, count: count)
        data = buffer.contents() + first
        stamps = UnsafeMutablePointer<UInt32>.allocate(capacity: count)
        stamps.initialize(repeating: 0, count: count)
    }

    private init(copying other: BlockStore) {
        across = other.across
        down = other.down
        depth = other.depth
        blank = other.blank
        clock = other.clock
        used = other.used
        spare = other.spare
        let count = across * down
        // A little more than what's there, as it's copied to be painted on.
        capacity = min(count, other.used + 4)
        let first = Self.tableBytes(count)
        buffer = Self.memory(first + capacity * Self.pixels * depth)
        memcpy(buffer.contents(), other.buffer.contents(), first + used * Self.pixels * depth)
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
        if depth == 2 {
            let v = UInt16(blank.x) | UInt16(blank.w) << 8
            place.bindMemory(to: UInt16.self, capacity: Self.pixels).update(repeating: v, count: Self.pixels)
        } else {
            place.bindMemory(to: SIMD4<UInt8>.self, capacity: Self.pixels).update(repeating: blank, count: Self.pixels)
        }
    }

    /// Whether a block that takes memory holds nothing but the blank color.
    func isBlank(_ b: Int) -> Bool {
        guard let place = block(b) else { return true }
        guard Self.read(place, 0, depth) == blank else { return false }
        // The same as itself moved by one pixel: every pixel is like the one before it.
        return memcmp(place, place + depth, blockBytes - depth) == 0
    }

    // MARK: Pixels

    @inline(__always) static func read(_ place: UnsafeRawPointer, _ slot: Int, _ depth: Int) -> SIMD4<UInt8> {
        if depth == 4 { return place.load(fromByteOffset: slot * 4, as: SIMD4<UInt8>.self) }
        let v = place.load(fromByteOffset: slot * 2, as: UInt8.self)
        return SIMD4(v, v, v, place.load(fromByteOffset: slot * 2 + 1, as: UInt8.self))
    }

    @inline(__always) static func write(_ place: UnsafeMutableRawPointer, _ slot: Int, _ depth: Int, _ c: SIMD4<UInt8>) {
        if depth == 4 { place.storeBytes(of: c, toByteOffset: slot * 4, as: SIMD4<UInt8>.self); return }
        place.storeBytes(of: c.x, toByteOffset: slot * 2, as: UInt8.self)
        place.storeBytes(of: c.w, toByteOffset: slot * 2 + 1, as: UInt8.self)
    }

    /// What the color is stored as: with 2 bytes, only one value of it.
    @inline(__always) func kept(_ c: SIMD4<UInt8>) -> SIMD4<UInt8> { depth == 4 ? c : SIMD4(c.x, c.x, c.x, c.w) }

    /// The block a pixel is in, and where in it.
    @inline(__always) func place(_ x: Int, _ y: Int) -> (block: Int, slot: Int) {
        ((y >> 6) * across + (x >> 6), (y & 63) << 6 | (x & 63))
    }

    @inline(__always) func get(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let (b, slot) = place(x, y)
        guard let there = block(b) else { return blank }
        return Self.read(there, slot, depth)
    }

    /// Writes a whole block.
    func put(_ colors: UnsafePointer<SIMD4<UInt8>>, into b: Int) {
        let place = open(b)
        if depth == 4 { memcpy(place, colors, blockBytes); return }
        let out = place.bindMemory(to: UInt16.self, capacity: Self.pixels)
        for i in 0..<Self.pixels { out[i] = UInt16(colors[i].x) | UInt16(colors[i].w) << 8 }
    }

    // MARK: Drawing

    /// What a shader needs to read the blocks. BlockRead.h has the same.
    struct Layout {
        var across: UInt32
        var depth: UInt32
        /// The blank color, as four bytes.
        var blank: UInt32
        /// The image's size, 16 bits each.
        var size: UInt32

        static let none = Layout(across: 1, depth: 4, blank: 0, size: 0x10001)
    }
}
