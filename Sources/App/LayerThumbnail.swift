import SwiftUI
import UIKit

/// Small nearest-neighbor previews for the layers panel.
enum LayerThumbnail {
    static let size = 28
    private static var cache: [String: UIImage] = [:]

    /// Nearest-neighbor resample of RGBA8 pixels to s × s (works both down and up).
    static func downsample(_ px: [UInt8], w: Int, h: Int, to s: Int) -> [UInt8] {
        downsample(w: w, h: h, to: s) { x, y in
            let i = (y * w + x) * 4
            return SIMD4(px[i], px[i + 1], px[i + 2], px[i + 3])
        }
    }

    private static func downsample(w: Int, h: Int, to s: Int, _ pixel: (Int, Int) -> SIMD4<UInt8>) -> [UInt8] {
        guard w > 0, h > 0, s > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: s * s * 4)
        for oy in 0..<s {
            let sy = min(h - 1, oy * h / s)
            for ox in 0..<s {
                let sx = min(w - 1, ox * w / s)
                let c = pixel(sx, sy), di = (oy * s + ox) * 4
                out[di] = c.x
                out[di + 1] = c.y
                out[di + 2] = c.z
                out[di + 3] = c.w
            }
        }
        return out
    }

    /// Preview of one channel of a paint layer, cached until its pixels change.
    static func image(for node: LayerNode, channel: Channel) -> UIImage? {
        guard let img = node.displayImages[channel] ?? node.displayImages.values.first else { return nil }
        return image(img, keyPrefix: "\(node.id)-\(channel.rawValue)")
    }

    static func image(_ img: PixelImage, keyPrefix: String) -> UIImage? {
        let key = "\(keyPrefix)-\(img.id)-\(img.revision)"
        if let c = cache[key] { return c }
        let small = downsample(w: img.width, h: img.height, to: size, img.get)
        let ui = uiImage(small, size: size)
        if cache.count > 400 { cache.removeAll() }
        cache[key] = ui
        return ui
    }

    /// The badge on a layer row's thumbnail: none, a node layer, or a node layer with an
    /// input that is unassigned, points at nothing, or reads the layer itself (orange).
    enum NodeBadge: Equatable {
        case hidden, node, warning
    }

    static func nodeBadge(for node: LayerNode, in layers: [LayerNode]) -> NodeBadge {
        guard node.isNodeLayer, let graph = node.nodeGraph else { return .hidden }
        return NodeDependencies.unresolvedInputs(graph, in: layers, layer: node.id).isEmpty ? .node : .warning
    }

    /// A flat swatch of a value (base row, fill layers).
    static func swatch(_ c: SIMD4<Float>) -> Color {
        Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }

    private static func uiImage(_ rgba: [UInt8], size s: Int) -> UIImage? {
        guard !rgba.isEmpty else { return nil }
        // Straight alpha in, premultiplied for CoreGraphics.
        var pre = rgba
        for i in stride(from: 0, to: pre.count, by: 4) {
            let a = UInt16(pre[i + 3])
            pre[i] = UInt8(UInt16(pre[i]) * a / 255)
            pre[i + 1] = UInt8(UInt16(pre[i + 1]) * a / 255)
            pre[i + 2] = UInt8(UInt16(pre[i + 2]) * a / 255)
        }
        let data = Data(pre) as CFData
        guard let provider = CGDataProvider(data: data),
              let cg = CGImage(width: s, height: s, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: s * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false,
                               intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Checkerboard behind thumbnails so transparent pixels read as empty.
struct Checker: View {
    var body: some View {
        Canvas { ctx, size in
            let n = 4
            let cell = size.width / CGFloat(n)
            for j in 0..<n {
                for i in 0..<n where (i + j) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: CGFloat(i) * cell, y: CGFloat(j) * cell, width: cell, height: cell)),
                             with: .color(Theme.dim.opacity(0.35)))
                }
            }
        }
        .background(Theme.canvas)
    }
}
