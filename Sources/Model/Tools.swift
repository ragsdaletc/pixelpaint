import Foundation
import Metal
import UIKit
import simd

// MARK: - Dithering

/// Hard on/off patterns in texel space. A dithered stroke only paints texels the pattern
/// covers, so the result stays crisp. "Pressure" uses a 4x4 ordered (Bayer) matrix: the
/// harder you press, the more texels it fills.
enum DitherPattern: Int, CaseIterable, Identifiable {
    case off, checker, quarter, threeQuarter, rows, columns, diagonal, pressure
    var id: Self { self }

    var label: String {
        switch self {
        case .off: return "Off"
        case .checker: return "Checker 50%"
        case .quarter: return "Dots 25%"
        case .threeQuarter: return "Dense 75%"
        case .rows: return "Rows"
        case .columns: return "Columns"
        case .diagonal: return "Diagonal"
        case .pressure: return "Ordered (by pressure)"
        }
    }

    private static let bayer: [Float] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    /// Between 0 and 1, spread evenly over every 4 by 4 texels.
    static func threshold(_ x: Int, _ y: Int) -> Float {
        (bayer[(y & 3) * 4 + (x & 3)] + 0.5) / 16
    }

    /// Whether texel (x, y) gets paint. `amount` is the stroke's opacity (used by .pressure).
    func covers(_ x: Int, _ y: Int, amount: Float) -> Bool {
        switch self {
        case .off: return true
        case .checker: return (x + y) & 1 == 0
        case .quarter: return x & 1 == 0 && y & 1 == 0
        case .threeQuarter: return !(x & 1 == 1 && y & 1 == 1)
        case .rows: return y & 1 == 0
        case .columns: return x & 1 == 0
        case .diagonal: return ((x + y) % 4 + 4) % 4 == 0
        case .pressure: return Self.threshold(x, y) < amount
        }
    }

    /// Patterns that turn opacity into texel coverage paint each covered texel fully.
    var usesFullOpacity: Bool { self == .pressure }
}

// MARK: - Palettes

struct RGB8: Codable, Hashable {
    var r: UInt8, g: UInt8, b: UInt8

    init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r; self.g = g; self.b = b
    }

    init(_ c: SIMD4<UInt8>) {
        self.init(c.x, c.y, c.z)
    }

    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 8 { s.removeFirst(2) } // AARRGGBB (paint.net)
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF))
    }

    var simd: SIMD4<UInt8> { SIMD4(r, g, b, 255) }
    var hex: String { String(format: "%02X%02X%02X", r, g, b) }

    func distance2(_ o: RGB8) -> Int {
        // Weighted RGB distance; cheap and good enough for snapping pixel-art colors.
        let dr = Int(r) - Int(o.r), dg = Int(g) - Int(o.g), db = Int(b) - Int(o.b)
        return 3 * dr * dr + 4 * dg * dg + 2 * db * db
    }
}

struct Palette: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var colors: [RGB8]
    var builtIn = false

    func nearest(to c: RGB8) -> RGB8 {
        guard var best = colors.first else { return c }
        var bestD = Int.max
        for p in colors {
            let d = p.distance2(c)
            if d < bestD { bestD = d; best = p }
        }
        return best
    }

    static let builtIns: [Palette] = {
        func p(_ name: String, _ hexes: [String]) -> Palette {
            Palette(id: UUID(uuidString: uuidFor(name)) ?? UUID(), name: name,
                    colors: hexes.compactMap { RGB8(hex: $0) }, builtIn: true)
        }
        return [
            p("Grayscale 8", ["000000", "242424", "494949", "6D6D6D", "929292", "B6B6B6", "DBDBDB", "FFFFFF"]),
            p("Dusty earth 16", ["1A1612", "3B2F25", "5E4A36", "86684A", "AE8C62", "D3B488", "4A3B2A", "6F5236",
                                 "2E3A2C", "4F6043", "7A8B5C", "A7B07E", "3C3F4A", "626877", "8E95A3", "C6C9CF"]),
            p("Rust and steel 12", ["16181C", "2C3036", "474D55", "6A727C", "939BA4", "C2C8CE",
                                    "3A1E14", "5E2F1C", "8A4524", "B5622E", "D98B48", "F0BE78"]),
            p("Night facility 12", ["0B0D10", "1C2127", "323A43", "4D5864", "73808C", "A3AEB8",
                                    "2B1B12", "4E2E18", "7A4A20", "C8A040", "E8D070", "8FB04A"]),
        ]
    }()

    /// Stable ids for built-ins, so the selected palette survives relaunches.
    private static func uuidFor(_ name: String) -> String {
        var h: UInt64 = 1469598103934665603
        for b in name.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        let hex = String(format: "%016llx", h)
        return "00000000-0000-4000-8000-" + String(hex.suffix(12))
    }
}

enum PaletteStore {
    private static let key = "palettes.v1"

    static func load() -> [Palette] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Palette].self, from: data) else { return [] }
        return list
    }

    static func save(_ palettes: [Palette]) {
        if let data = try? JSONEncoder().encode(palettes.filter { !$0.builtIn }) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

enum PaletteParser {
    enum ParseError: LocalizedError {
        case empty
        var errorDescription: String? { "No colors found in that file." }
    }

    /// Reads GIMP .gpl, .hex (one RRGGBB per line), paint.net .txt, JASC .pal, and
    /// palette images (.png etc., unique colors in reading order). Lospec offers all of these.
    static func parse(url: URL) throws -> Palette {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        var colors: [RGB8] = []
        var paletteName = name

        if ["png", "gif", "bmp", "jpg", "jpeg"].contains(ext) {
            colors = imageColors(data)
        } else {
            let text = String(decoding: data, as: UTF8.self)
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix(";") { continue }
                if line.lowercased().hasPrefix("name:") {
                    paletteName = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    continue
                }
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if parts.count >= 3, let r = UInt8(parts[0]), let g = UInt8(parts[1]), let b = UInt8(parts[2]) {
                    colors.append(RGB8(r, g, b))           // .gpl / JASC .pal
                } else if parts.count == 1, !line.hasPrefix("#") || line.count == 7, let c = RGB8(hex: line) {
                    colors.append(c)                        // .hex / .txt
                }
            }
        }
        guard !colors.isEmpty else { throw ParseError.empty }
        return Palette(name: paletteName.isEmpty ? name : paletteName, colors: Array(colors.prefix(256)))
    }

    private static func imageColors(_ data: Data) -> [RGB8] {
        guard let img = PixelImage.decodeRGBA(data) else { return [] }
        var seen = Set<RGB8>()
        var out: [RGB8] = []
        for i in 0..<(img.width * img.height) {
            let o = i * 4
            if img.bytes[o + 3] < 128 { continue }
            let c = RGB8(img.bytes[o], img.bytes[o + 1], img.bytes[o + 2])
            if seen.insert(c).inserted {
                out.append(c)
                if out.count >= 256 { break }
            }
        }
        return out
    }
}

// MARK: - Stencil

/// What a stencil's picture is for.
enum StencilUse: String, CaseIterable { case colors, normals, mask }

/// An image laid over the 3D view. Brush strokes on the model take their color (and
/// coverage) from the stencil pixel under each texel; "Project" stamps the whole image.
final class Stencil {
    let width: Int
    let height: Int
    let bytes: [UInt8] // RGBA8, straight alpha
    let texture: MTLTexture?
    /// Top-left and size on screen, in points.
    var origin: CGPoint
    var size: CGSize
    /// Rotation about the center, in radians (Pencil barrel roll while placing).
    var rotation: CGFloat = 0

    init?(data: Data, viewSize: CGSize) {
        guard let img = PixelImage.decodeRGBA(data), img.width > 0, img.height > 0 else { return nil }
        width = img.width
        height = img.height
        bytes = img.bytes
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                            height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        let tex = GPU.shared.device.makeTexture(descriptor: desc)
        img.bytes.withUnsafeBytes { raw in
            tex?.replace(region: MTLRegionMake2D(0, 0, img.width, img.height), mipmapLevel: 0,
                         withBytes: raw.baseAddress!, bytesPerRow: img.width * 4)
        }
        texture = tex
        // Start centered at half the view's short side, keeping the image's aspect.
        let side = max(64, min(viewSize.width, viewSize.height) * 0.5)
        let aspect = CGFloat(width) / CGFloat(height)
        size = aspect >= 1 ? CGSize(width: side, height: side / aspect) : CGSize(width: side * aspect, height: side)
        origin = CGPoint(x: (viewSize.width - size.width) / 2, y: (viewSize.height - size.height) / 2)
    }

    /// Stencil pixel under a point in view coordinates (points), or nil outside / transparent.
    /// A view point in the stencil's own unrotated frame.
    private func unrotated(_ p: CGPoint) -> CGPoint {
        guard rotation != 0 else { return p }
        let c = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        let dx = p.x - c.x, dy = p.y - c.y
        let cs = cos(-rotation), sn = sin(-rotation)
        return CGPoint(x: c.x + dx * cs - dy * sn, y: c.y + dx * sn + dy * cs)
    }

    /// `smooth` blends between the picture's pixels.
    func sample(at point: CGPoint, smooth: Bool = false) -> SIMD4<UInt8>? {
        let p = unrotated(point)
        let u = (p.x - origin.x) / size.width, v = (p.y - origin.y) / size.height
        if smooth { return blended(SIMD2(Float(u), Float(v))) }
        guard u >= 0, v >= 0, u < 1, v < 1 else { return nil }
        let x = min(width - 1, Int(u * CGFloat(width))), y = min(height - 1, Int(v * CGFloat(height)))
        let o = (y * width + x) * 4
        let a = bytes[o + 3]
        guard a > 0 else { return nil }
        return SIMD4(bytes[o], bytes[o + 1], bytes[o + 2], a)
    }

    private func blended(_ uv: SIMD2<Float>) -> SIMD4<UInt8>? {
        guard uv.x > -1, uv.y > -1, uv.x < 2, uv.y < 2 else { return nil }
        let at = uv * SIMD2(Float(width), Float(height)) - 0.5
        let low = at.rounded(.down), part = at - low
        var sum = SIMD4<Float>.zero
        for i in 0..<4 {
            let x = Int(low.x) + (i & 1), y = Int(low.y) + (i >> 1)
            guard x >= 0, y >= 0, x < width, y < height else { continue }
            let weight = (i & 1 == 1 ? part.x : 1 - part.x) * (i >> 1 == 1 ? part.y : 1 - part.y), o = (y * width + x) * 4
            let k = Float(bytes[o + 3]) * weight
            sum += SIMD4(Float(bytes[o]) * k, Float(bytes[o + 1]) * k, Float(bytes[o + 2]) * k, k)
        }
        guard sum.w >= 0.5 else { return nil }
        return SIMD4(Painter.byte(sum.x / sum.w), Painter.byte(sum.y / sum.w), Painter.byte(sum.z / sum.w), Painter.byte(sum.w))
    }

    /// The ways the picture's right and down point in the world.
    func directions(_ camera: CameraBasis) -> (right: SIMD3<Float>, down: SIMD3<Float>) {
        let c = Float(cos(rotation)), s = Float(sin(rotation))
        return (camera.right * c - camera.up * s, -camera.up * c - camera.right * s)
    }

    func contains(_ point: CGPoint) -> Bool {
        let p = unrotated(point)
        return p.x >= origin.x && p.y >= origin.y && p.x < origin.x + size.width && p.y < origin.y + size.height
    }
}

extension PixelImage {
    /// The bytes of a picture for a channel: 16 bits for each number if both have them, and 8 otherwise.
    static func decode(_ data: Data, for channel: Channel) -> (width: Int, height: Int, bytes: [UInt8])? {
        (channel.canBeDeep ? decodeDeep(data) : nil) ?? decodeRGBA(data)
    }

    /// A picture with 16 bits for each number, as they are in the file. Nil if it has fewer.
    static func decodeDeep(_ data: Data) -> (width: Int, height: Int, bytes: [UInt8])? {
        guard let cg = UIImage(data: data)?.cgImage, cg.bitsPerComponent == 16, cg.bitsPerPixel % 16 == 0,
              !cg.bitmapInfo.contains(.floatComponents), let stored = cg.dataProvider?.data as Data? else { return nil }
        let w = cg.width, h = cg.height, each = cg.bitsPerPixel / 16, row = cg.bytesPerRow
        let gray = cg.colorSpace?.model == .monochrome, colors = gray ? 1 : 3
        guard w > 0, h > 0, w <= 8192, h <= 8192, gray || cg.colorSpace?.model == .rgb, stored.count >= (h - 1) * row + w * each * 2 else { return nil }
        // Where alpha is, and whether the colors are multiplied by it.
        var alpha: Int?, multiplied = false, first = 0
        switch cg.alphaInfo {
        case .none, .noneSkipLast: break
        case .last: alpha = colors
        case .premultipliedLast: alpha = colors; multiplied = true
        case .noneSkipFirst: first = 1
        case .first: alpha = 0; first = 1
        case .premultipliedFirst: alpha = 0; first = 1; multiplied = true
        default: return nil
        }
        guard each >= max(first + colors, (alpha ?? 0) + 1) else { return nil }
        let little = cg.byteOrderInfo == .order16Little
        var out = [UInt8](repeating: 0, count: w * h * 8)
        stored.withUnsafeBytes { from in
            out.withUnsafeMutableBytes { to in
                for y in 0..<h {
                    for x in 0..<w {
                        let place = y * row + x * each * 2
                        func value(_ k: Int) -> UInt16 {
                            let v = from.loadUnaligned(fromByteOffset: place + k * 2, as: UInt16.self)
                            return little ? UInt16(littleEndian: v) : UInt16(bigEndian: v)
                        }
                        var c = SIMD4<UInt16>(repeating: value(first))
                        if !gray { c.y = value(first + 1); c.z = value(first + 2) }
                        c.w = alpha.map { value($0) } ?? 65535
                        if multiplied, c.w > 0, c.w < 65535 {
                            let f = 65535 / Float(c.w)
                            c = SIMD4(UInt16.near(Float(c.x) * f), UInt16.near(Float(c.y) * f), UInt16.near(Float(c.z) * f), c.w)
                        }
                        to.storeBytes(of: c, toByteOffset: (y * w + x) * 8, as: SIMD4<UInt16>.self)
                    }
                }
            }
        }
        return (w, h, out)
    }

    /// Decodes PNG/JPEG/etc. into straight-alpha RGBA8 bytes.
    static func decodeRGBA(_ data: Data) -> (width: Int, height: Int, bytes: [UInt8])? {
        guard let ui = UIImage(data: data), let cg = ui.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, w <= 8192, h <= 8192 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        // Un-premultiply so colors stay exact.
        var i = 0
        while i < buf.count {
            let a = buf[i + 3]
            if a > 0 && a < 255 {
                let f = 255 / Float(a)
                buf[i] = UInt8(min(255, (Float(buf[i]) * f).rounded()))
                buf[i + 1] = UInt8(min(255, (Float(buf[i + 1]) * f).rounded()))
                buf[i + 2] = UInt8(min(255, (Float(buf[i + 2]) * f).rounded()))
            }
            i += 4
        }
        return (w, h, buf)
    }
}
