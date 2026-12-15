import Foundation

/// A tiny CPU-side RGBA8 image. Row 0 is the top row.
struct PixelCanvas {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let shade: UInt8 = (x + y) % 2 == 0 ? 200 : 170
                setPixel(x, y, (shade, shade, shade, 255))
            }
        }
    }

    mutating func setPixel(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8, UInt8)) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        let i = (y * width + x) * 4
        pixels[i] = c.0
        pixels[i + 1] = c.1
        pixels[i + 2] = c.2
        pixels[i + 3] = c.3
    }

    /// Bresenham line, so fast strokes leave no gaps between pixels.
    mutating func drawLine(from a: (Int, Int), to b: (Int, Int), color: (UInt8, UInt8, UInt8, UInt8)) {
        var x0 = a.0, y0 = a.1
        let x1 = b.0, y1 = b.1
        let dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1
        let dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1
        var err = dx + dy
        while true {
            setPixel(x0, y0, color)
            if x0 == x1 && y0 == y1 { break }
            let e2 = 2 * err
            if e2 >= dy { err += dy; x0 += sx }
            if e2 <= dx { err += dx; y0 += sy }
        }
    }
}
