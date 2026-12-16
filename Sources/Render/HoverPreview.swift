import Metal

/// Texels the Pencil would paint if it touched down now, one r8 mask per material.
final class HoverPreview {
    private var textures: [Int: MTLTexture] = [:]
    private var lit: [Int: [SIMD2<Int>]] = [:]

    var isEmpty: Bool { lit.isEmpty }

    func set(_ texels: [Int: [SIMD2<Int>]], sizes: (Int) -> (Int, Int)) {
        clear()
        for (m, list) in texels {
            let (w, h) = sizes(m)
            guard w > 0, h > 0, let tex = texture(m, w, h) else { continue }
            for t in list where t.x >= 0 && t.y >= 0 && t.x < w && t.y < h {
                var one: UInt8 = 255
                tex.replace(region: MTLRegionMake2D(t.x, t.y, 1, 1), mipmapLevel: 0, withBytes: &one, bytesPerRow: 1)
            }
            lit[m] = list
        }
    }

    func clear() {
        for (m, list) in lit {
            guard let tex = textures[m] else { continue }
            for t in list where t.x >= 0 && t.y >= 0 && t.x < tex.width && t.y < tex.height {
                var zero: UInt8 = 0
                tex.replace(region: MTLRegionMake2D(t.x, t.y, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 1)
            }
        }
        lit.removeAll()
    }

    func texture(for material: Int) -> MTLTexture? {
        lit[material] == nil ? nil : textures[material]
    }

    private func texture(_ m: Int, _ w: Int, _ h: Int) -> MTLTexture? {
        if let t = textures[m], t.width == w, t.height == h { return t }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let t = GPU.shared.device.makeTexture(descriptor: desc) else { return nil }
        let zeros = [UInt8](repeating: 0, count: w * h)
        zeros.withUnsafeBytes { raw in
            t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: w)
        }
        textures[m] = t
        return t
    }
}
