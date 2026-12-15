import Metal
import simd

/// One material of the model: its paint layer (base color for M1) plus PBR preview values.
final class PaintMaterial {
    var name: String
    private(set) var image: PixelImage
    private(set) var texture: MTLTexture

    /// Color shown where nothing is painted (layer alpha = 0). sRGB, 0...1.
    var fillColor = SIMD4<Float>(0.55, 0.55, 0.55, 1)
    var roughness: Float = 0.8
    var metallic: Float = 0

    /// Built lazily for 3D painting; invalidated on resize.
    var positionMap: PositionMap?
    var wireframe: (buffer: MTLBuffer?, count: Int)?

    private var dirty: (x0: Int, y0: Int, x1: Int, y1: Int)?

    var width: Int { image.width }
    var height: Int { image.height }

    init(name: String, width: Int, height: Int) {
        self.name = name
        image = PixelImage(width: width, height: height)
        texture = PaintMaterial.makeTexture(width: width, height: height)
        markDirtyRect(0, 0, width - 1, height - 1)
    }

    private static func makeTexture(width: Int, height: Int) -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else {
            fatalError("Texture creation failed")
        }
        return tex
    }

    func markDirty(_ x: Int, _ y: Int) {
        markDirtyRect(x, y, x, y)
    }

    func markDirtyRect(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        if let d = dirty {
            dirty = (min(d.x0, x0), min(d.y0, y0), max(d.x1, x1), max(d.y1, y1))
        } else {
            dirty = (x0, y0, x1, y1)
        }
    }

    /// Copies the changed region of the CPU image to the GPU texture.
    func uploadIfDirty() {
        guard let d = dirty else { return }
        dirty = nil
        let x0 = max(0, d.x0), y0 = max(0, d.y0)
        let x1 = min(width - 1, d.x1), y1 = min(height - 1, d.y1)
        guard x0 <= x1, y0 <= y1 else { return }
        let w = width
        image.pixels.withUnsafeBytes { raw in
            texture.replace(
                region: MTLRegionMake2D(x0, y0, x1 - x0 + 1, y1 - y0 + 1),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!.advanced(by: (y0 * w + x0) * 4),
                bytesPerRow: w * 4)
        }
    }

    /// The color you see at a texel: the layer over the fill color.
    func compositeColor(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let c = image.get(x, y)
        let a = Float(c.w) / 255
        func mix(_ layer: UInt8, _ fill: Float) -> UInt8 {
            let v = Float(layer) * a + fill * 255 * (1 - a)
            return UInt8(max(0, min(255, v.rounded())))
        }
        return SIMD4(mix(c.x, fillColor.x), mix(c.y, fillColor.y), mix(c.z, fillColor.z), 255)
    }

    func resize(width newW: Int, height newH: Int) {
        guard newW != width || newH != height else { return }
        image = image.resizedNearest(width: newW, height: newH)
        texture = PaintMaterial.makeTexture(width: newW, height: newH)
        positionMap = nil
        dirty = nil
        markDirtyRect(0, 0, newW - 1, newH - 1)
    }
}
