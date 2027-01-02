import Metal

/// A part of an image, in pixels. The last column and row belong to it.
struct PixelBox: Equatable {
    var x0: Int, y0: Int, x1: Int, y1: Int

    static func whole(_ width: Int, _ height: Int) -> PixelBox { PixelBox(x0: 0, y0: 0, x1: width - 1, y1: height - 1) }

    var width: Int { x1 - x0 + 1 }
    var height: Int { y1 - y0 + 1 }

    func union(_ b: PixelBox?) -> PixelBox {
        guard let b else { return self }
        return PixelBox(x0: min(x0, b.x0), y0: min(y0, b.y0), x1: max(x1, b.x1), y1: max(y1, b.y1))
    }

    /// This much larger on every side, as far as the image goes.
    func grown(_ n: Int, _ width: Int, _ height: Int) -> PixelBox? {
        let b = PixelBox(x0: max(0, x0 - n), y0: max(0, y0 - n), x1: min(width - 1, x1 + n), y1: min(height - 1, y1 + n))
        return b.x0 <= b.x1 && b.y0 <= b.y1 ? b : nil
    }

    /// The same part of a version that's smaller by half, `level` times.
    func smaller(_ level: Int) -> PixelBox { PixelBox(x0: x0 >> level, y0: y0 >> level, x1: x1 >> level, y1: y1 >> level) }

    var scissor: MTLScissorRect { MTLScissorRect(x: x0, y: y0, width: width, height: height) }
}
