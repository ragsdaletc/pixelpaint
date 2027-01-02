import Foundation
import simd

/// How an image keeps its pixels: colors or one value with its alpha, in 8 or in 16 bits.
struct PixelKind: Equatable {
    /// Bytes per pixel, and 256 more for 16 bits. Files and BlockRead.h use the same numbers.
    let code: UInt32

    @inline(__always) static var gray8: PixelKind { PixelKind(code: 2) }
    @inline(__always) static var color8: PixelKind { PixelKind(code: 4) }
    @inline(__always) static var gray16: PixelKind { PixelKind(code: 256 | 4) }
    @inline(__always) static var color16: PixelKind { PixelKind(code: 256 | 8) }
    static let all = [gray8, color8, gray16, color16]

    static func of(gray: Bool, deep: Bool) -> PixelKind {
        gray ? (deep ? gray16 : gray8) : (deep ? color16 : color8)
    }

    @inline(__always) var bytes: Int { Int(code & 255) }
    @inline(__always) var isDeep: Bool { code > 255 }
    var isGray: Bool { self == .gray8 || self == .gray16 }
}

/// One of a pixel's four numbers. Everything that changes pixels is written once and works with both: an image with
/// 8 bits is worked on with UInt8, and one with 16 bits with UInt16.
protocol PixelNumber: FixedWidthInteger & UnsignedInteger & SIMDScalar & Codable {
    /// What 1 is.
    static var top: Float { get }
    static var isDeep: Bool { get }
    static func near(_ v: Float) -> Self
    var float: Float { get }

    static func deep(_ c: SIMD4<Self>) -> SIMD4<UInt16>
    static func bytes(_ c: SIMD4<Self>) -> SIMD4<UInt8>
    static func from(_ c: SIMD4<UInt8>) -> SIMD4<Self>
    static func read(_ place: UnsafeRawPointer, _ slot: Int, _ kind: PixelKind) -> SIMD4<Self>
    static func write(_ place: UnsafeMutableRawPointer, _ slot: Int, _ kind: PixelKind, _ c: SIMD4<Self>)
    static func blank(_ store: BlockStore) -> SIMD4<Self>
    /// A brush's color.
    static func color(_ target: PaintTarget) -> SIMD4<Self>

    /// Normal maps, see NormalMath.
    static func vector(_ pixel: SIMD4<Self>) -> SIMD3<Float>
    static func normal(_ n: SIMD3<Float>, alpha: Self) -> SIMD4<Self>
}

/// 8 bits as 16: 255 becomes 65535.
@inline(__always) func deepened(_ c: SIMD4<UInt8>) -> SIMD4<UInt16> { SIMD4<UInt16>(truncatingIfNeeded: c) &* 257 }

/// 16 bits as 8, to the nearest.
@inline(__always) func flattened(_ c: SIMD4<UInt16>) -> SIMD4<UInt8> {
    let wide = SIMD4<UInt32>(truncatingIfNeeded: c) &* 255 &+ 32895
    return SIMD4<UInt8>(truncatingIfNeeded: wide &>> 16)
}

extension UInt8: PixelNumber {
    static let top: Float = 255
    static let isDeep = false
    @inline(__always) static func near(_ v: Float) -> UInt8 { UInt8(Swift.max(0, Swift.min(255, v.rounded()))) }
    @inline(__always) var float: Float { Float(self) }

    @inline(__always) static func deep(_ c: SIMD4<UInt8>) -> SIMD4<UInt16> { deepened(c) }
    @inline(__always) static func bytes(_ c: SIMD4<UInt8>) -> SIMD4<UInt8> { c }
    @inline(__always) static func from(_ c: SIMD4<UInt8>) -> SIMD4<UInt8> { c }
    @inline(__always) static func read(_ place: UnsafeRawPointer, _ slot: Int, _ kind: PixelKind) -> SIMD4<UInt8> {
        BlockStore.read(place, slot, kind)
    }
    @inline(__always) static func write(_ place: UnsafeMutableRawPointer, _ slot: Int, _ kind: PixelKind, _ c: SIMD4<UInt8>) {
        BlockStore.write(place, slot, kind, c)
    }
    @inline(__always) static func blank(_ store: BlockStore) -> SIMD4<UInt8> { store.blank }
    static func color(_ target: PaintTarget) -> SIMD4<UInt8> { target.color }

    static func vector(_ pixel: SIMD4<UInt8>) -> SIMD3<Float> { NormalMath.vector(pixel) }
    static func normal(_ n: SIMD3<Float>, alpha: UInt8) -> SIMD4<UInt8> { NormalMath.pixel(n, alpha: alpha) }
}

extension UInt16: PixelNumber {
    static let top: Float = 65535
    static let isDeep = true
    @inline(__always) static func near(_ v: Float) -> UInt16 { UInt16(Swift.max(0, Swift.min(65535, v.rounded()))) }
    @inline(__always) var float: Float { Float(self) }

    @inline(__always) static func deep(_ c: SIMD4<UInt16>) -> SIMD4<UInt16> { c }
    @inline(__always) static func bytes(_ c: SIMD4<UInt16>) -> SIMD4<UInt8> { flattened(c) }
    @inline(__always) static func from(_ c: SIMD4<UInt8>) -> SIMD4<UInt16> { deepened(c) }
    @inline(__always) static func read(_ place: UnsafeRawPointer, _ slot: Int, _ kind: PixelKind) -> SIMD4<UInt16> {
        BlockStore.readDeep(place, slot, kind)
    }
    @inline(__always) static func write(_ place: UnsafeMutableRawPointer, _ slot: Int, _ kind: PixelKind, _ c: SIMD4<UInt16>) {
        BlockStore.writeDeep(place, slot, kind, c)
    }
    @inline(__always) static func blank(_ store: BlockStore) -> SIMD4<UInt16> { store.deepBlank }
    static func color(_ target: PaintTarget) -> SIMD4<UInt16> { target.deepColor ?? deepened(target.color) }

    static func vector(_ pixel: SIMD4<UInt16>) -> SIMD3<Float> {
        NormalMath.unit(NormalMath.decode(SIMD3(Float(pixel.x), Float(pixel.y), Float(pixel.z)) / 65535))
    }
    static func normal(_ n: SIMD3<Float>, alpha: UInt16) -> SIMD4<UInt16> {
        let c = NormalMath.encode(n) * 65535
        return SIMD4(near(c.x), near(c.y), near(c.z), alpha)
    }
}

/// The math of painting, for both kinds of pixels.
enum PixelMath {
    /// Straight-alpha "over".
    static func blend<N: PixelNumber>(_ src: SIMD4<N>, opacity: Float, over dst: SIMD4<N>) -> SIMD4<N> {
        if opacity >= 1 { return SIMD4(src.x, src.y, src.z, N.max) }
        let sa = opacity, da = dst.w.float / N.top
        let outA = sa + da * (1 - sa)
        guard outA > 0 else { return .zero }
        func ch(_ s: N, _ d: N) -> N { N.near((s.float * sa + d.float * da * (1 - sa)) / outA) }
        return SIMD4(ch(src.x, dst.x), ch(src.y, dst.y), ch(src.z, dst.z), N.near(outA * N.top))
    }

    @inline(__always) static func toward<N: PixelNumber>(_ now: N, _ goal: N, _ amount: Float) -> N {
        N.near(now.float + (goal.float - now.float) * amount)
    }

    /// What a target's pixel becomes when `src` is put over `base`.
    static func painted<N: PixelNumber>(_ target: PaintWay, base: SIMD4<N>, src: SIMD4<N>, amount: Float, erasing: Bool) -> SIMD4<N> {
        if target.isMask {
            let goal = erasing ? N.max : src.x
            if target.correction {
                let v = target.inverted ? N.max - goal : goal
                return blend(SIMD4(v, v, v, N.max), opacity: amount, over: base)
            }
            let v = toward(base.x, goal, amount)
            return SIMD4(v, v, v, N.max)
        }
        if erasing { return SIMD4(base.x, base.y, base.z, N.near(base.w.float * (1 - amount))) }
        // Recolor existing pixels only; keep their alpha.
        if target.lockAlpha {
            return SIMD4(toward(base.x, src.x, amount), toward(base.y, src.y, amount), toward(base.z, src.z, amount), base.w)
        }
        return blend(src, opacity: amount, over: base)
    }

    // Transparent pixels never add their color.

    static func average<N: PixelNumber>(_ pixels: [SIMD4<N>]) -> SIMD4<N> {
        var color = SIMD3<Float>.zero, alpha: Float = 0
        for p in pixels {
            let a = p.w.float
            color += SIMD3(p.x.float, p.y.float, p.z.float) * a
            alpha += a
        }
        guard alpha > 0 else { return .zero }
        color /= alpha
        return SIMD4(N.near(color.x), N.near(color.y), N.near(color.z), N.near(alpha / Float(pixels.count)))
    }

    static func mix<N: PixelNumber>(_ a: SIMD4<N>, _ b: SIMD4<N>, _ t: Float, keepAlpha: Bool) -> SIMD4<N> {
        let from = a.w.float * (1 - t), to = b.w.float * t
        guard from + to > 0 else { return a }
        func channel(_ x: N, _ y: N) -> N { N.near((x.float * from + y.float * to) / (from + to)) }
        return SIMD4(channel(a.x, b.x), channel(a.y, b.y), channel(a.z, b.z), keepAlpha ? a.w : N.near(from + to))
    }
}
