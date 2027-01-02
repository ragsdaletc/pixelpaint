import simd

/// Normal maps the way layers hold them: red points to the right, green down the texture, and 128 is flat.
/// BlendCommon.h does the same on the GPU.
enum NormalMath {
    static let flat = SIMD4<UInt8>(128, 128, 255, 255)
    static let flatColor = SIMD3<Float>(128.0 / 255, 128.0 / 255, 1)

    static func decode(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3((c.x - flatColor.x) * 2, (c.y - flatColor.y) * 2, c.z * 2 - 1)
    }

    static func encode(_ n: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(n.x * 0.5 + flatColor.x, n.y * 0.5 + flatColor.y, n.z * 0.5 + 0.5)
    }

    static func unit(_ n: SIMD3<Float>) -> SIMD3<Float> {
        let size = simd_length(n)
        return size > 1e-6 ? n / size : SIMD3(0, 0, 1)
    }

    static func vector(_ pixel: SIMD4<UInt8>) -> SIMD3<Float> {
        unit(decode(SIMD3(Float(pixel.x), Float(pixel.y), Float(pixel.z)) / 255))
    }

    static func pixel(_ n: SIMD3<Float>, alpha: UInt8 = 255) -> SIMD4<UInt8> {
        let c = encode(n)
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return SIMD4(byte(c.x), byte(c.y), byte(c.z), alpha)
    }

    /// Lays `detail` on a surface that is already bent by `base`.
    static func combine(_ base: SIMD3<Float>, _ detail: SIMD3<Float>) -> SIMD3<Float> {
        let t = SIMD3(base.x, base.y, base.z + 1)
        let u = SIMD3(-detail.x, -detail.y, detail.z)
        return unit(t * (simd_dot(t, u) / max(t.z, 1e-4)) - u)
    }

    /// A layer's normal over the ones below it. `below` is multiplied by its alpha.
    static func layered(_ below: SIMD4<Float>, _ color: SIMD3<Float>, _ a: Float) -> SIMD4<Float> {
        guard a > 0 else { return below }
        let under = SIMD3(below.x, below.y, below.z) + flatColor * (1 - below.w)
        let over = flatColor + (color - flatColor) * a
        let alpha = a + below.w * (1 - a)
        let mixed = encode(combine(unit(decode(under)), unit(decode(over)))) - flatColor * (1 - alpha)
        return SIMD4(mixed, alpha)
    }

    /// The same normal with green pointing the other way. Flat stays flat.
    static func flippedGreen(_ g: UInt8) -> UInt8 { UInt8(min(255, 256 - Int(g))) }
    static func flippedGreen(_ g: UInt16) -> UInt16 { UInt16(min(65535, 65792 - Int(g))) }
    /// A 16-bit file's red or green. Flat is in the middle there, and a little above it here.
    static func fromFile(_ v: UInt16) -> UInt16 { UInt16(min(65535, Int(v) + 128)) }

    /// A pixel of a picture that is turned on the texture by an angle with this cosine and sine.
    static func turned<N: PixelNumber>(_ p: SIMD4<N>, _ c: Float, _ s: Float) -> SIMD4<N> {
        if p.w == 0 || (c == 1 && s == 0) { return p }
        let n = N.vector(p)
        return N.normal(SIMD3(c * n.x - s * n.y, s * n.x + c * n.y, n.z), alpha: p.w)
    }
}

/// Which way the texture runs at a place on the model: right and down, along the surface.
struct TexelFrame {
    var normal: SIMD3<Float>
    var right: SIMD3<Float>
    var down: SIMD3<Float>

    func world(_ n: SIMD3<Float>) -> SIMD3<Float> { right * n.x + down * n.y + normal * n.z }
    func local(_ n: SIMD3<Float>) -> SIMD3<Float> {
        NormalMath.unit(SIMD3(simd_dot(right, n), simd_dot(down, n), simd_dot(normal, n)))
    }

    /// The normal here from a picture whose own right and down point these ways in the world.
    func laid(_ n: SIMD3<Float>, right across: SIMD3<Float>, down along: SIMD3<Float>) -> SIMD3<Float> {
        func flat(_ v: SIMD3<Float>) -> SIMD3<Float> {
            let on = v - normal * simd_dot(normal, v), size = simd_length(on)
            return size > 1e-5 ? on / size : .zero
        }
        return local(flat(across) * n.x + flat(along) * n.y + normal * n.z)
    }
}

extension PositionMap {
    /// How the texture lies at a texel, from the texels around it.
    func frame(_ texel: Int) -> TexelFrame? {
        var i = texel
        guard covered.indices.contains(i), covered[i] else { return nil }
        if !drawn[i] {
            // At the edge of an island, where its neighbor's place is used.
            let x = i % width, y = i / width
            search: for dy in -1...1 {
                for dx in -1...1 where contains(x + dx, y + dy) {
                    let k = (y + dy) * width + x + dx
                    if drawn[k], islands[k] == islands[texel] { i = k; break search }
                }
            }
        }
        let n = normals[i]
        guard simd_length_squared(n) > 0 else { return nil }
        let x = i % width, y = i / width
        func step(_ dx: Int, _ dy: Int) -> SIMD3<Float>? {
            for side in [1, -1] where contains(x + dx * side, y + dy * side) {
                let k = (y + dy * side) * width + x + dx * side
                guard drawn[k], islands[k] == islands[i] else { continue }
                let way = (positions[k] - positions[i]) * Float(side), on = way - n * simd_dot(n, way)
                if simd_length_squared(on) > 1e-20 { return simd_normalize(on) }
            }
            return nil
        }
        let v = step(0, 1)
        if let right = step(1, 0) {
            let down = simd_cross(n, right)
            return TexelFrame(normal: n, right: right, down: v.map { simd_dot($0, down) < 0 } == true ? -down : down)
        }
        return v.map { TexelFrame(normal: n, right: simd_cross($0, n), down: $0) }
    }

    private func contains(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height }
}
