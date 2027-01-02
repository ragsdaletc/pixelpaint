import Compression
import Foundation
import simd

/// How images are written to files: four numbers (width, height, kind of pixel, blank color; five with 16 bits, whose blank
/// color takes two), then for each block how long it is, and then the blocks. Blocks of the blank color have no length, and aren't written.
/// The autosave keeps its blocks in a file of their own, and has for each where in it instead.
enum BlockCoding {
    /// Marks the length of a block that compressing didn't make smaller.
    static let asIs: UInt32 = 1 << 31
    static func header(_ kind: PixelKind) -> Int { kind.isDeep ? 20 : 16 }

    /// Blocks made smaller, on several cores. Nil for blank ones and those `skip` names.
    static func pack(_ store: BlockStore, skip: (Int) -> Bool = { _ in false }) -> [Data?] {
        var out = [Data?](repeating: nil, count: store.count)
        let wanted = (0..<store.count).filter { store.table[$0] != 0 && !skip($0) }
        out.withUnsafeMutableBufferPointer { out in
            let to = out.baseAddress!, size = store.blockBytes
            DispatchQueue.concurrentPerform(iterations: wanted.count) { k in
                let b = wanted[k]
                guard !store.isBlank(b), let from = store.block(b) else { return }
                withUnsafeTemporaryAllocation(byteCount: size, alignment: 16) { room in
                    guard let small = room.baseAddress else { return }
                    let n = compression_encode_buffer(small.assumingMemoryBound(to: UInt8.self), size - 1,
                                                      from.assumingMemoryBound(to: UInt8.self), size, nil, COMPRESSION_LZFSE)
                    to[b] = n > 0 ? Data(bytes: small, count: n) : Data(bytes: from, count: size)
                }
            }
        }
        return out
    }

    /// The length as it's written.
    static func length(_ block: Data, _ store: BlockStore) -> UInt32 {
        UInt32(block.count) | (block.count == store.blockBytes ? asIs : 0)
    }

    static func head(width: Int, height: Int, _ store: BlockStore) -> Data {
        var out = Data()
        for v in [UInt32(width), UInt32(height), store.kind.code] { append(&out, v) }
        if store.kind.isDeep { withUnsafeBytes(of: store.deepBlank) { out.append(contentsOf: $0) } }
        else { withUnsafeBytes(of: store.blank) { out.append(contentsOf: $0) } }
        return out
    }

    static func encode(width: Int, height: Int, _ store: BlockStore) -> Data {
        let blocks = pack(store)
        var out = head(width: width, height: height, store)
        out.reserveCapacity(header(store.kind) + blocks.count * 4 + blocks.reduce(0) { $0 + ($1?.count ?? 0) })
        for block in blocks { append(&out, block.map { length($0, store) } ?? 0) }
        for case let block? in blocks { out.append(block) }
        return out
    }

    /// Reads an image that has to be of this size. `elsewhere`: the file the blocks are in, if not in `data`.
    static func decode(_ data: Data, elsewhere: Data? = nil, width: Int, height: Int) throws -> PixelImage {
        let code = try value(data, 2)
        guard try value(data, 0) == width, try value(data, 1) == height, let kind = PixelKind.all.first(where: { Int($0.code) == code }) else {
            throw ProjectFile.LoadError.damaged("texture layout")
        }
        let header = Self.header(kind), words = header / 4
        guard data.count >= header else { throw ProjectFile.LoadError.damaged("texture layout") }
        let blank = data.withUnsafeBytes { raw -> SIMD4<UInt16> in
            if kind.isDeep { return raw.loadUnaligned(fromByteOffset: 12, as: SIMD4<UInt16>.self) }
            return deepened(raw.loadUnaligned(fromByteOffset: 12, as: SIMD4<UInt8>.self))
        }
        let across = (width + BlockStore.side - 1) / BlockStore.side
        let count = across * ((height + BlockStore.side - 1) / BlockStore.side)
        var places: [(block: Int, offset: Int, length: Int, asIs: Bool)] = []
        let start = header + count * (elsewhere == nil ? 4 : 12)
        guard data.count >= start else { throw ProjectFile.LoadError.damaged("texture blocks") }
        var next = start
        let source = elsewhere ?? data
        for b in 0..<count {
            let word = UInt32(try value(data, words + b)), n = Int(word & ~asIs)
            guard n > 0 else { continue }
            var at = next
            if elsewhere != nil {
                let low = try value(data, words + count + b * 2), high = try value(data, words + 1 + count + b * 2)
                at = low | high << 32
            }
            guard at >= 0, n <= source.count, at <= source.count - n else { throw ProjectFile.LoadError.damaged("texture blocks") }
            places.append((b, at, n, word & asIs != 0))
            next += n
        }
        let store = BlockStore(width: width, height: height, kind: kind, blank: blank, room: places.count)
        var bad = [Bool](repeating: false, count: places.count)
        source.withUnsafeBytes { raw in
            guard let from = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            bad.withUnsafeMutableBufferPointer { bad in
                let failed = bad.baseAddress!, size = store.blockBytes
                DispatchQueue.concurrentPerform(iterations: places.count) { k in
                    let p = places[k], to = store.open(p.block)
                    if p.asIs {
                        if p.length == size { memcpy(to, from + p.offset, size) } else { failed[k] = true }
                        return
                    }
                    let n = compression_decode_buffer(to.assumingMemoryBound(to: UInt8.self), size,
                                                      from + p.offset, p.length, nil, COMPRESSION_LZFSE)
                    if n != size { failed[k] = true }
                }
            }
        }
        if bad.contains(true) { throw ProjectFile.LoadError.damaged("texture blocks") }
        return PixelImage(width: width, height: height, gray: kind.isGray, store: store)
    }

    static func append(_ data: inout Data, _ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

    private static func value(_ data: Data, _ i: Int) throws -> Int {
        guard data.count >= i * 4 + 4 else { throw ProjectFile.LoadError.damaged("texture layout") }
        return Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)) })
    }
}

/// The blocks of the autosave. New and changed ones are written to the end of the file; when more than half of it is
/// of no use any more, what's still used moves to a new file.
final class BlockLog {
    struct Place { var offset: Int; var length: UInt32 }
    private struct Known { var stamps: [UInt32]; var places: [Place] }

    let folder: URL
    private(set) var name = ""
    private var size = 0
    private var known: [UInt64: Known] = [:]
    /// Files no manifest needs any more, once the next one is written.
    private var old: [String] = []
    /// A file smaller than this isn't cleaned up.
    var least = 32 * 1024 * 1024

    init(folder: URL) { self.folder = folder }

    private var url: URL { folder.appendingPathComponent(name) }

    /// Writes what changed and gives, for each image, where all of its blocks are.
    func write(_ images: [ProjectFile.Picture]) throws -> [[Place]] {
        if name.isEmpty || !FileManager.default.fileExists(atPath: url.path) { try start() }
        var out: [[Place]] = [], live = 0
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(size))
        var now: [UInt64: Known] = [:]
        for image in images {
            let store = image.store, before = known[image.id]
            let same = before?.stamps.count == store.count
            func isKnown(_ b: Int) -> Bool { same && before!.stamps[b] == store.stamps[b] }
            let blocks = BlockCoding.pack(store, skip: isKnown)
            var places: [Place] = [], added = Data()
            places.reserveCapacity(store.count)
            for b in 0..<store.count {
                if isKnown(b) { places.append(before!.places[b]); continue }
                guard let block = blocks[b] else { places.append(Place(offset: 0, length: 0)); continue }
                places.append(Place(offset: size + added.count, length: BlockCoding.length(block, store)))
                added.append(block)
            }
            if !added.isEmpty { try file.write(contentsOf: added) }
            size += added.count
            live += places.reduce(0) { $0 + Int($1.length & ~BlockCoding.asIs) }
            now[image.id] = Known(stamps: Array(UnsafeBufferPointer(start: store.stamps, count: store.count)), places: places)
            out.append(places)
        }
        known = now
        if size > max(least, live * 2) { out = try cleaned(out, images) }
        return out
    }

    private func start() throws {
        if !name.isEmpty { old.append(name) }
        name = "blocks-\(UUID().uuidString).bin"
        size = 0
        known = [:]
        try Data().write(to: url)
    }

    private func cleaned(_ places: [[Place]], _ images: [ProjectFile.Picture]) throws -> [[Place]] {
        let from = try Data(contentsOf: url, options: .alwaysMapped), before = known
        try start()
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        var out = places
        for k in out.indices {
            var added = Data()
            for b in out[k].indices where out[k][b].length != 0 {
                let p = out[k][b], n = Int(p.length & ~BlockCoding.asIs)
                out[k][b].offset = size + added.count
                added.append(from[p.offset..<p.offset + n])
            }
            try file.write(contentsOf: added)
            size += added.count
            known[images[k].id] = Known(stamps: before[images[k].id]?.stamps ?? [], places: out[k])
        }
        return out
    }

    /// After a manifest that goes with this file is in place.
    func settled() {
        for name in old { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        old = []
    }

    /// Files left from earlier, which nothing reads any more.
    func sweep() {
        for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where file.hasPrefix("blocks-") && file != name { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
        old = []
    }
}
