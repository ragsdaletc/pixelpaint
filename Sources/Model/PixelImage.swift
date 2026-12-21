import Metal

/// CPU-side RGBA8 image (straight alpha) with a lazily created GPU copy.
/// Row 0 is the top row.
final class PixelImage {
    let width: Int
    let height: Int
    var pixels: [UInt8]
    weak var maskCache: MaskCache?

    private var texture: MTLTexture?
    private var uploadedRevision = -1

    /// Only valid if no other consumer uploaded part of the stroke in between.
    func pendingBounds(since revision: Int) -> CGRect? {
        guard revision == uploadedRevision, let d = dirty else { return nil }
        return CGRect(x: d.x0, y: d.y0, width: d.x1-d.x0+1, height: d.y1-d.y0+1)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
    }

    private var dirty: (x0: Int, y0: Int, x1: Int, y1: Int)?
    /// Bumped on every change, so thumbnails know when to re-render.
    private(set) var revision = 0

    init(width: Int, height: Int, fill: SIMD4<UInt8> = SIMD4<UInt8>(0, 0, 0, 0)) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        if fill != SIMD4<UInt8>(0, 0, 0, 0) {
            for i in 0..<(width * height) {
                pixels[i * 4] = fill.x
                pixels[i * 4 + 1] = fill.y
                pixels[i * 4 + 2] = fill.z
                pixels[i * 4 + 3] = fill.w
            }
        }
        dirty = (0, 0, width - 1, height - 1)
    }

    /// Replaces every pixel. `bytes` must be exactly width * height * 4 long.
    func replacePixels(_ bytes: [UInt8]) {
        precondition(bytes.count == width * height * 4, "replacePixels: size mismatch")
        pixels = bytes
        markDirtyRect(0, 0, width - 1, height - 1)
    }

    func copy() -> PixelImage {
        let c = PixelImage(width: width, height: height)
        c.pixels = pixels
        return c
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

    func markDirty(_ x: Int, _ y: Int) {
        markDirtyRect(x, y, x, y)
    }

    func markDirtyRect(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        maskCache?.invalidate(x0, y0, x1, y1)
        revision &+= 1
        if let d = dirty {
            dirty = (min(d.x0, x0), min(d.y0, y0), max(d.x1, x1), max(d.y1, y1))
        } else {
            dirty = (x0, y0, x1, y1)
        }
    }

    /// The GPU texture, with any changed pixels uploaded first.
    func gpuTexture() -> MTLTexture {
        if texture == nil {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            desc.usage = [.shaderRead]
            desc.storageMode = .shared
            guard let tex = GPU.shared.device.makeTexture(descriptor: desc) else {
                fatalError("Texture creation failed")
            }
            texture = tex
            dirty = (0, 0, width - 1, height - 1)
        }
        let tex = texture!
        if let d = dirty {
            uploadedRevision = revision
            dirty = nil
            let x0 = max(0, d.x0), y0 = max(0, d.y0)
            let x1 = min(width - 1, d.x1), y1 = min(height - 1, d.y1)
            if x0 <= x1 && y0 <= y1 {
                let w = width
                pixels.withUnsafeBytes { raw in
                    tex.replace(
                        region: MTLRegionMake2D(x0, y0, x1 - x0 + 1, y1 - y0 + 1),
                        mipmapLevel: 0,
                        withBytes: raw.baseAddress!.advanced(by: (y0 * w + x0) * 4),
                        bytesPerRow: w * 4)
                }
            }
        }
        return tex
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
