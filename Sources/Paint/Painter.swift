import simd

struct PickHit {
    var material: Int
    var uv: SIMD2<Float>
    var position: SIMD3<Float>
}

struct CameraBasis {
    var eye: SIMD3<Float>
    var right: SIMD3<Float>
    var up: SIMD3<Float>
    var forward: SIMD3<Float>
}

/// Applies brush and eraser stamps to material images. Whole texels only, no anti-aliasing.
final class Painter {
    unowned let doc: PaintDocument

    /// Per-texel stroke state for opacity mode.
    /// While the brush stays on a texel, its opacity rises to the strongest pressure seen
    /// (no runaway build-up from the many stamps per pass). When the brush leaves and comes
    /// back, that's a new pass, which adds on top of the earlier ones.
    private struct TexelState {
        var original: SIMD4<UInt8>
        var committed: Float
        var pass: Float
        var lastStamp: Int
    }
    private var strokeTexels: [Int: TexelState] = [:]
    private var stampID = 0
    /// Each material's paint target (active layer or mask), fixed for the stroke.
    private var strokeTargets: [PaintTarget?] = []

    init(doc: PaintDocument) {
        self.doc = doc
    }

    func beginStroke() {
        doc.undo.begin()
        strokeTexels.removeAll(keepingCapacity: true)
        stampID = 0
        strokeTargets = doc.materials.map { m in
            guard let id = m.activeLayerID, m.layers.isEffectivelyVisible(id) else { return nil }
            return m.paintTarget()
        }
    }

    func endStroke() {
        doc.undo.end()
        doc.strokeEnded()
    }

    func brushParams(pressure: Float) -> (size: Int, opacity: Float) {
        let p = min(1, max(0, pressure * 1.6))
        switch doc.pressureMode {
        case .size: return (max(1, Int((Float(doc.brushSize) * p).rounded(.up))), 1)
        case .opacity: return (doc.brushSize, max(p, 0.05))
        case .off: return (doc.brushSize, 1)
        }
    }

    /// Stamp in texel space (UV view). `texel` is a continuous texel coordinate.
    func stampUV(material m: Int, at texel: SIMD2<Float>, pressure: Float) {
        stampID += 1
        let (size, opacity) = brushParams(pressure: pressure)
        let half = Float(size) / 2
        let ox = Int((texel.x - half + 0.5).rounded(.down))
        let oy = Int((texel.y - half + 0.5).rounded(.down))
        let round = doc.brushShape == .round && size > 2
        for j in 0..<size {
            for i in 0..<size {
                if round {
                    let dx = Float(i) + 0.5 - half, dy = Float(j) + 0.5 - half
                    if dx * dx + dy * dy > half * half { continue }
                }
                applyTexel(m, ox + i, oy + j, opacity: opacity)
            }
        }
    }

    /// Stamp on the model (3D view).
    func stampWorld(hit: PickHit, pressure: Float, camera: CameraBasis) {
        guard hit.material < doc.materials.count else { return }
        stampID += 1
        let (size, opacity) = brushParams(pressure: pressure)
        let hitMat = doc.materials[hit.material]
        let hx = min(hitMat.width - 1, max(0, Int((hit.uv.x * Float(hitMat.width)).rounded(.down))))
        let hy = min(hitMat.height - 1, max(0, Int((hit.uv.y * Float(hitMat.height)).rounded(.down))))
        applyTexel(hit.material, hx, hy, opacity: opacity)
        guard size > 1 else { return }

        let radius = Float(size) / 2 * doc.positionMap(for: hit.material).texelWorldSize
        let round = doc.brushShape == .round
        for mi in doc.materials.indices {
            let pm = doc.positionMap(for: mi)
            pm.forEachCandidate(near: hit.position, radius: radius) { idx in
                let p = pm.positions[idx]
                let d = p - hit.position
                if round {
                    if simd_length_squared(d) > radius * radius { return }
                } else {
                    if abs(simd_dot(d, camera.right)) > radius || abs(simd_dot(d, camera.up)) > radius
                        || abs(simd_dot(d, camera.forward)) > radius { return }
                }
                let n = pm.normals[idx]
                if simd_length_squared(n) > 0 && simd_dot(n, camera.eye - p) <= 0 { return }
                applyTexel(mi, idx % pm.width, idx / pm.width, opacity: opacity)
            }
        }
    }

    private func applyTexel(_ m: Int, _ x: Int, _ y: Int, opacity: Float) {
        guard m < strokeTargets.count, let target = strokeTargets[m] else { return }
        let image = target.image
        guard image.contains(x, y) else { return }
        let current = image.get(x, y)
        if target.lockAlpha && (current.w == 0 || doc.tool == .eraser) { return }
        doc.undo.willModify(image: image, x: x, y: y)

        // Effective opacity for this texel, and the pixel to blend onto.
        var amount = opacity
        var base = current
        if doc.pressureMode == .opacity {
            let key = (m << 44) | (y << 22) | x
            var s = strokeTexels[key] ?? TexelState(original: base, committed: 0, pass: 0, lastStamp: -10)
            if s.lastStamp >= stampID - 1 {
                s.pass = max(s.pass, opacity)                    // still on this texel
            } else {
                s.committed += s.pass * (1 - s.committed)        // came back: new pass
                s.pass = opacity
            }
            s.lastStamp = stampID
            strokeTexels[key] = s
            amount = s.committed + s.pass * (1 - s.committed)
            base = s.original
        }

        let result: SIMD4<UInt8>
        if target.isMask {
            // On a mask: brush hides (toward black), eraser reveals (toward white).
            let goal: Float = doc.tool == .eraser ? 255 : 0
            let v = Self.byte(Float(base.x) + (goal - Float(base.x)) * amount)
            result = SIMD4(v, v, v, 255)
        } else if doc.tool == .eraser {
            result = SIMD4(base.x, base.y, base.z, Self.byte(Float(base.w) * (1 - amount)))
        } else if target.lockAlpha {
            // Recolor existing pixels only; keep their alpha.
            let src = doc.brushColor
            func mixc(_ s: UInt8, _ d: UInt8) -> UInt8 { Self.byte(Float(d) + (Float(s) - Float(d)) * amount) }
            result = SIMD4(mixc(src.x, base.x), mixc(src.y, base.y), mixc(src.z, base.z), base.w)
        } else {
            result = Self.blend(src: doc.brushColor, opacity: amount, dst: base)
        }
        image.set(x, y, result)
        image.markDirty(x, y)
        doc.materials[m].compositeDirty = true
    }

    private static func byte(_ v: Float) -> UInt8 {
        UInt8(max(0, min(255, v.rounded())))
    }

    /// Straight-alpha "over".
    private static func blend(src: SIMD4<UInt8>, opacity: Float, dst: SIMD4<UInt8>) -> SIMD4<UInt8> {
        if opacity >= 1 { return SIMD4(src.x, src.y, src.z, 255) }
        let sa = opacity
        let da = Float(dst.w) / 255
        let outA = sa + da * (1 - sa)
        guard outA > 0 else { return .zero }
        func ch(_ s: UInt8, _ d: UInt8) -> UInt8 {
            byte((Float(s) * sa + Float(d) * da * (1 - sa)) / outA)
        }
        return SIMD4(ch(src.x, dst.x), ch(src.y, dst.y), ch(src.z, dst.z), byte(outA * 255))
    }
}
