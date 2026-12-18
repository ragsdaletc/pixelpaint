import UIKit
import simd

enum MaterialPreview {
    static let queue = DispatchQueue(label: "material.previews", qos: .utility)
    static let cache = NSCache<NSString, UIImage>()

    static func image(_ item: SmartMaterial) -> UIImage? {
        if let hit = cache.object(forKey: item.key as NSString) { return hit }
        guard let m = try? item.read() else { return nil }
        let side = 112
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let light = simd_normalize(SIMD3<Float>(-0.55, -0.75, 0.65))
        let halfVector = simd_normalize(light + SIMD3<Float>(0, 0, 1))
        for y in 0..<side {
            for x in 0..<side {
                let u = (Float(x) + 0.5) / Float(side)
                let v = (Float(y) + 0.5) / Float(side)
                let a = 2 * u - 1, b = 2 * v - 1
                let z2 = 1 - a * a - b * b
                guard z2 > 0 else { continue }
                let n = SIMD3<Float>(a, b, sqrt(z2))
                func sample(_ channel: Channel) -> SIMD4<Float> {
                    Compositor.cpuSample(m.layers, channel, Int(u * Float(m.width)), Int(v * Float(m.height)))
                }
                let c = sample(.baseColor), r = sample(.roughness), metal = sample(.metallic).x
                let rough = r.x + (1 - r.w) * 0.65
                let diffuse = 0.32 + 0.8 * max(0, simd_dot(n, light))
                let shine = pow(max(0, simd_dot(n, halfVector)), 5 + 100 * (1 - rough))
                let i = (y * side + x) * 4
                for k in 0..<3 {
                    let color = c[k] + (1 - c.w) * 0.5
                    let spec = (1 - rough * 0.85) * (0.45 + metal * color)
                    let value = color * diffuse + shine * spec
                    bytes[i+k] = UInt8(clamping: Int(value * 255))
                }
                bytes[i+3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: item.key as NSString, cost: bytes.count)
        return image
    }
}
