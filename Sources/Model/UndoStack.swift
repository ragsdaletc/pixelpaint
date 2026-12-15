import Foundation

struct TileKey: Hashable {
    let material: Int
    let tx: Int
    let ty: Int
}

/// Tile-based undo: before a stroke changes a 32x32 tile, the old tile is saved.
final class UndoStack {
    static let tileSize = 32
    static let maxSteps = 200

    private var undoRecords: [[TileKey: [UInt8]]] = []
    private var redoRecords: [[TileKey: [UInt8]]] = []
    private var current: [TileKey: [UInt8]]?
    private var lastKey: TileKey?

    var canUndo: Bool { !undoRecords.isEmpty }
    var canRedo: Bool { !redoRecords.isEmpty }

    func begin() {
        current = [:]
        lastKey = nil
    }

    func willModify(material: Int, image: PixelImage, x: Int, y: Int) {
        guard current != nil else { return }
        let key = TileKey(material: material, tx: x / Self.tileSize, ty: y / Self.tileSize)
        if key == lastKey { return }
        lastKey = key
        if current![key] == nil {
            current![key] = Self.copyTile(image, key)
        }
    }

    func end() {
        defer { current = nil; lastKey = nil }
        guard let record = current, !record.isEmpty else { return }
        undoRecords.append(record)
        if undoRecords.count > Self.maxSteps { undoRecords.removeFirst() }
        redoRecords.removeAll()
    }

    func undo(_ materials: [PaintMaterial]) -> Bool {
        guard let record = undoRecords.popLast() else { return false }
        redoRecords.append(swapIn(record, materials))
        return true
    }

    func redo(_ materials: [PaintMaterial]) -> Bool {
        guard let record = redoRecords.popLast() else { return false }
        undoRecords.append(swapIn(record, materials))
        return true
    }

    func clear() {
        undoRecords.removeAll()
        redoRecords.removeAll()
        current = nil
        lastKey = nil
    }

    /// Writes the record's tiles into the images, returning what was there before.
    private func swapIn(_ record: [TileKey: [UInt8]], _ materials: [PaintMaterial]) -> [TileKey: [UInt8]] {
        var opposite: [TileKey: [UInt8]] = [:]
        for (key, bytes) in record where key.material < materials.count {
            let m = materials[key.material]
            opposite[key] = Self.copyTile(m.image, key)
            Self.pasteTile(bytes, into: m, key)
        }
        return opposite
    }

    private static func tileRect(_ image: PixelImage, _ key: TileKey) -> (x0: Int, y0: Int, w: Int, h: Int) {
        let x0 = key.tx * tileSize, y0 = key.ty * tileSize
        return (x0, y0, max(0, min(tileSize, image.width - x0)), max(0, min(tileSize, image.height - y0)))
    }

    private static func copyTile(_ image: PixelImage, _ key: TileKey) -> [UInt8] {
        let r = tileRect(image, key)
        var out = [UInt8]()
        out.reserveCapacity(r.w * r.h * 4)
        for y in r.y0..<(r.y0 + r.h) {
            let start = (y * image.width + r.x0) * 4
            out.append(contentsOf: image.pixels[start..<(start + r.w * 4)])
        }
        return out
    }

    private static func pasteTile(_ bytes: [UInt8], into m: PaintMaterial, _ key: TileKey) {
        let image = m.image
        let r = tileRect(image, key)
        guard bytes.count == r.w * r.h * 4, r.w > 0, r.h > 0 else { return }
        for row in 0..<r.h {
            let dst = ((r.y0 + row) * image.width + r.x0) * 4
            let src = row * r.w * 4
            image.pixels.replaceSubrange(dst..<(dst + r.w * 4), with: bytes[src..<(src + r.w * 4)])
        }
        m.markDirtyRect(r.x0, r.y0, r.x0 + r.w - 1, r.y0 + r.h - 1)
    }
}
