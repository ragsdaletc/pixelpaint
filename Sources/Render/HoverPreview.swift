import Metal
import QuartzCore

/// Texels the Pencil would paint if it touched down now, one r8 mask per material.
final class HoverPreview {
    private final class Mask {
        let texture: MTLTexture
        let width: Int, height: Int
        var bytes: [UInt8]
        /// The texels that are on, and the box around them.
        var lit: [Int] = []
        var box: (x0: Int, y0: Int, x1: Int, y1: Int)?

        init(_ texture: MTLTexture) {
            self.texture = texture
            width = texture.width
            height = texture.height
            bytes = [UInt8](repeating: 0, count: width * height)
        }

        func upload(_ box: (x0: Int, y0: Int, x1: Int, y1: Int)) {
            bytes.withUnsafeBytes { raw in
                texture.replace(region: MTLRegionMake2D(box.x0, box.y0, box.x1 - box.x0 + 1, box.y1 - box.y0 + 1),
                                mipmapLevel: 0, withBytes: raw.baseAddress!.advanced(by: box.y0 * width + box.x0),
                                bytesPerRow: width)
            }
        }

        /// Shows these texels instead of the ones before, sent to the texture in one go.
        func show(_ list: [SIMD2<Int>]) {
            var changed = box
            for i in lit { bytes[i] = 0 }
            lit.removeAll(keepingCapacity: true)
            box = nil
            for t in list where t.x >= 0 && t.y >= 0 && t.x < width && t.y < height {
                let i = t.y * width + t.x
                bytes[i] = 255
                lit.append(i)
                let b = box ?? (t.x, t.y, t.x, t.y)
                box = (min(b.x0, t.x), min(b.y0, t.y), max(b.x1, t.x), max(b.y1, t.y))
            }
            if let b = box {
                let c = changed ?? b
                changed = (min(b.x0, c.x0), min(b.y0, c.y0), max(b.x1, c.x1), max(b.y1, c.y1))
            }
            if let changed { upload(changed) }
        }
    }

    private var masks: [Int: Mask] = [:]

    var isEmpty: Bool { masks.values.allSatisfy { $0.lit.isEmpty } }

    func set(_ texels: [Int: [SIMD2<Int>]], sizes: (Int) -> (Int, Int)) {
        for (m, mask) in masks where texels[m] == nil && !mask.lit.isEmpty { mask.show([]) }
        for (m, list) in texels {
            let (w, h) = sizes(m)
            guard w > 0, h > 0, let mask = mask(m, w, h) else { continue }
            mask.show(list)
        }
    }

    private var next: CFTimeInterval = 0

    /// Finds the texels and shows them. With a large brush that takes a while, so it then rests for twice as long.
    func show(_ texels: () -> [Int: [SIMD2<Int>]], sizes: (Int) -> (Int, Int)) {
        let start = CACurrentMediaTime()
        guard start >= next else { return }
        set(texels(), sizes: sizes)
        let end = CACurrentMediaTime()
        next = end + (end - start) * 2
    }

    func clear() {
        for mask in masks.values where !mask.lit.isEmpty { mask.show([]) }
    }

    func texture(for material: Int) -> MTLTexture? {
        guard let mask = masks[material], !mask.lit.isEmpty else { return nil }
        return mask.texture
    }

    private func mask(_ m: Int, _ w: Int, _ h: Int) -> Mask? {
        if let old = masks[m], old.width == w, old.height == h { return old }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = GPU.shared.device.makeTexture(descriptor: desc) else { return nil }
        let mask = Mask(texture)
        mask.upload((0, 0, w - 1, h - 1))
        masks[m] = mask
        return mask
    }
}
