import Foundation
import simd

/// A project that's hard work for the app: always the same one, so timings can be compared.
enum TestProject {
    static let sizes = [2048, 4096]
    static let channels: [Channel] = [.baseColor, .roughness, .height]

    /// Five painted layers with three channels each. Each covers about half of the texture in large patches.
    static func material(size: Int) -> PaintMaterial {
        let material = PaintMaterial(name: "Test", width: size, height: size)
        let count = 5
        var images = [PixelImage?](repeating: nil, count: count * channels.count)
        images.withUnsafeMutableBufferPointer { out in
            let out = UncheckedBox(out)
            DispatchQueue.concurrentPerform(iterations: count * channels.count) { k in
                out.value[k] = picture(size: size, layer: k / channels.count, channel: channels[k % channels.count])
            }
        }
        material.layers = (0..<count).map { k in
            var layer = LayerNode.paint(name: "Layer \(count - k)", width: size, height: size)
            for (c, channel) in channels.enumerated() { layer.images[channel] = images[k * channels.count + c] }
            return layer
        }
        material.layerCounter = count
        material.activeLayerID = material.layers[0].id
        return material
    }

    private struct UncheckedBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private static func picture(size: Int, layer: Int, channel: Channel) -> PixelImage {
        let image = PixelImage(width: size, height: size, gray: channel.isGray)
        let seed = layer * 3 + (channel == .baseColor ? 0 : channel == .roughness ? 1 : 2)
        let scale = 16 / Float(size), shift = Float(layer) * 1.7
        for y in 0..<size {
            let v = Float(y) * scale
            for x in 0..<size {
                let u = Float(x) * scale
                let wave = sin(u * 0.9 + shift) + sin(v * 1.1 - shift) + 0.5 * sin((u + v) * 2.3 + shift)
                guard wave > 0 else { continue }
                // Grain in every pixel, so nothing about it is easy to store.
                let grain = ((x &* 73_856_093) ^ (y &* 19_349_663) ^ (seed &* 83_492_791)) >> 7 & 31
                let value = UInt8(min(255, 60 + Int(wave * 55) + grain))
                let alpha = UInt8(min(255, wave * 900))
                image.set(x, y, channel == .baseColor
                          ? SIMD4(value, UInt8(40 * layer + grain), 255 - value, alpha) : SIMD4(value, value, value, alpha))
            }
        }
        return image
    }
}

extension PaintDocument {
    /// Replaces what's open, like a new project.
    func openTestProject(size: Int) {
        guard !isLoading else { return }
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let mesh = PrimitiveShape.sphere.mesh(size: 1, segments: 96)
            let material = TestProject.material(size: size)
            DispatchQueue.main.async {
                self.load(mesh: mesh, name: "Test project", width: size, height: size, materials: [material])
                self.isLoading = false
                self.markEdited()
                self.requestRedraw()
            }
        }
    }
}
