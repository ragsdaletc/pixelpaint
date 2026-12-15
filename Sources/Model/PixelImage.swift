import Foundation

/// CPU-side RGBA8 image (straight alpha). Row 0 is the top row.
final class PixelImage {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    @inline(__always) func contains(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height
    }

    func get(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let i = (y * width + x) * 4
        return SIMD4(pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
    }

    func set(_ x: Int, _ y: Int, _ c: SIMD4<UInt8>) {
        let i = (y * width + x) * 4
        pixels[i] = c.x
        pixels[i + 1] = c.y
        pixels[i + 2] = c.z
        pixels[i + 3] = c.w
    }

    /// Nearest-neighbor resample: pixels stay hard.
    func resizedNearest(width newW: Int, height newH: Int) -> PixelImage {
        let out = PixelImage(width: newW, height: newH)
        for y in 0..<newH {
            let sy = min(height - 1, y * height / newH)
            for x in 0..<newW {
                let sx = min(width - 1, x * width / newW)
                out.set(x, y, get(sx, sy))
            }
        }
        return out
    }
}
