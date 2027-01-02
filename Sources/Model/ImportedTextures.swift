import Foundation
import simd

/// Turns the textures and base values a model file brought along into a material's
/// starting state: fill values, plus an "Imported textures" layer under an empty Layer 1.
enum ImportedTextures {
    /// `greenUp`: how the model's normal maps were made.
    static func makeMaterial(name: String, imported: ImportedMaterial, defaultSize: (Int, Int), greenUp: Bool = true) -> PaintMaterial {
        var decoded: [TextureSlot: (width: Int, height: Int, bytes: [UInt8])] = [:]
        for (slot, data) in imported.textures {
            if let img = PixelImage.decodeRGBA(data) { decoded[slot] = img }
        }

        // Texture size: the base color texture's own size, so its pixels map 1:1.
        var size = defaultSize
        if let ref = decoded[.baseColor] ?? decoded[.metallicRoughness] ?? decoded[.emissive] ?? decoded[.occlusion] ?? decoded[.normal] {
            size = (clampSize(ref.width), clampSize(ref.height))
        }
        let m = PaintMaterial(name: name, width: size.0, height: size.1)
        m.smooth = imported.smooth
        let f = imported.factors

        if f.hasValues {
            let base = srgb(SIMD3(f.baseColor.x, f.baseColor.y, f.baseColor.z))
            m.fill[.baseColor] = SIMD4(base, 1)
            m.fill[.opacity] = SIMD4(repeating: f.baseColor.w)
            m.fill[.roughness] = SIMD4(repeating: f.roughness)
            m.fill[.metallic] = SIMD4(repeating: f.metallic)
            m.fill[.emissive] = SIMD4(srgb(simd_min(f.emissive, SIMD3(repeating: 1))), 1)
        }

        var images: [Channel: PixelImage] = [:]
        let w = size.0, h = size.1

        if let t = decoded[.baseColor] {
            let factor = f.hasValues ? srgb(SIMD3(f.baseColor.x, f.baseColor.y, f.baseColor.z)) : SIMD3(repeating: 1)
            let color = PixelImage(width: t.width, height: t.height)
            let opacity = PixelImage(width: t.width, height: t.height, gray: true)
            var anyAlpha = false
            resample(t, t.width, t.height) { x, y, p in
                color.set(x, y, SIMD4(scale(p.x, factor.x), scale(p.y, factor.y), scale(p.z, factor.z), 255))
                let a = scale(p.w, f.hasValues ? f.baseColor.w : 1)
                if a < 255 { anyAlpha = true }
                opacity.set(x, y, SIMD4(a, a, a, 255))
            }
            images[.baseColor] = color
            if anyAlpha { images[.opacity] = opacity }
        }
        if let t = decoded[.metallicRoughness] {
            let rough = PixelImage(width: t.width, height: t.height, gray: true)
            let metal = PixelImage(width: t.width, height: t.height, gray: true)
            resample(t, t.width, t.height) { x, y, p in
                let r = scale(p.y, f.hasValues ? f.roughness : 1)
                let mt = scale(p.z, f.hasValues ? f.metallic : 1)
                rough.set(x, y, SIMD4(r, r, r, 255))
                metal.set(x, y, SIMD4(mt, mt, mt, 255))
            }
            images[.roughness] = rough
            images[.metallic] = metal
        }
        if let t = decoded[.occlusion] {
            let ao = PixelImage(width: t.width, height: t.height, gray: true)
            resample(t, t.width, t.height) { x, y, p in ao.set(x, y, SIMD4(p.x, p.x, p.x, 255)) }
            images[.ao] = ao
        }
        if let t = decoded[.emissive] {
            // A zero factor with a texture would hide it; treat that as "use the texture as is".
            let ef = f.emissive
            let factor = (f.hasValues && simd_reduce_max(ef) > 0) ? srgb(simd_min(ef, SIMD3(repeating: 1))) : SIMD3(repeating: 1)
            let em = PixelImage(width: t.width, height: t.height)
            resample(t, t.width, t.height) { x, y, p in
                em.set(x, y, SIMD4(scale(p.x, factor.x), scale(p.y, factor.y), scale(p.z, factor.z), 255))
            }
            images[.emissive] = em
        }

        if let t = decoded[.normal] {
            // An OBJ's bump map can also be a gray picture of the height.
            let channel: Channel = looksLikeNormals(t.bytes) ? .normal : .height
            images[channel] = PaintDocument.sourceImage(t, channel: channel, greenUp: greenUp)
        }

        if !images.isEmpty {
            var node = LayerNode.paint(name: "Imported textures", width: w, height: h)
            node.sources = images
            node.images = images.mapValues { source in
                if source.width == w && source.height == h { return source }
                return source.resized(width: w, height: h, smooth: imported.smooth)
            }
            m.layers.append(node) // below the empty Layer 1, which stays active
        }
        return m
    }

    /// Normal maps are mostly blue.
    static func looksLikeNormals(_ bytes: [UInt8]) -> Bool {
        var sum = SIMD3<Int>.zero, count = 0
        let step = max(1, bytes.count / 4 / 4096) * 4
        for i in stride(from: 0, to: bytes.count - 3, by: step) where bytes[i + 3] > 0 {
            sum &+= SIMD3(Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
            count += 1
        }
        return count == 0 || sum.z > max(sum.x, sum.y) + 20 * count
    }

    static func clampSize(_ v: Int) -> Int { max(16, min(4096, v)) }

    /// Calls `body` for every target texel with the nearest source pixel.
    static func resample(_ src: (width: Int, height: Int, bytes: [UInt8]), _ w: Int, _ h: Int,
                         _ body: (Int, Int, SIMD4<UInt8>) -> Void) {
        for y in 0..<h {
            let sy = min(src.height - 1, y * src.height / h)
            for x in 0..<w {
                let sx = min(src.width - 1, x * src.width / w)
                let o = (sy * src.width + sx) * 4
                body(x, y, SIMD4(src.bytes[o], src.bytes[o + 1], src.bytes[o + 2], src.bytes[o + 3]))
            }
        }
    }

    private static func srgb(_ linear: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(pow(max(linear.x, 0), 1 / 2.2), pow(max(linear.y, 0), 1 / 2.2), pow(max(linear.z, 0), 1 / 2.2))
    }

    private static func scale(_ v: UInt8, _ f: Float) -> UInt8 {
        UInt8(max(0, min(255, (Float(v) * f).rounded())))
    }
}
