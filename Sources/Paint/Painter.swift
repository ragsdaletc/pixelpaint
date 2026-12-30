import Foundation
import simd

struct PickHit {
    var objectIndex: Int = 0
    var material: Int
    var uv: SIMD2<Float>
    var position: SIMD3<Float>
}

struct CameraBasis {
    var eye: SIMD3<Float>
    var right: SIMD3<Float>
    var up: SIMD3<Float>
    var forward: SIMD3<Float>

    /// This camera reflected across the mirror planes in `axes`.
    func mirrored(_ axes: [Int], _ frame: MirrorFrame) -> CameraBasis {
        CameraBasis(eye: frame.point(eye, axes),
                    right: frame.direction(right, axes),
                    up: frame.direction(up, axes),
                    forward: frame.direction(forward, axes))
    }
}

enum ShapeKind: String { case line, rect, ellipse, triangle, polygon }

/// Applies brush, eraser, fill and shape strokes to layer images. Whole texels only.
final class Painter {
    static func maskGray(_ c: SIMD4<UInt8>) -> UInt8 {
        byte(0.2126 * Float(c.x) + 0.7152 * Float(c.y) + 0.0722 * Float(c.z))
    }

    static func maskTexel(current: UInt8, goal: UInt8, amount: Float) -> UInt8 {
        byte(Float(current) + (Float(goal) - Float(current)) * amount)
    }

    unowned let doc: PaintDocument

    /// Per-texel stroke state for opacity mode.
    /// While the brush stays on a texel, its opacity rises to the strongest pressure seen
    /// (no runaway build-up from the many stamps per pass). When the brush leaves and comes
    /// back, that's a new pass, which adds on top of the earlier ones.
    private struct TexelState {
        var committed: Float
        var pass: Float
        var lastStamp: Int
        /// The strength it was last painted with; painting that again would change nothing.
        var written: Float = -1
    }
    private var strokeTexels: [Int: TexelState] = [:]
    /// Pixel values from before the stroke, per target image (opacity mode and shapes).
    private var strokeOriginals: [Int: SIMD4<UInt8>] = [:]
    private var stampID = 0
    /// The settings a stroke is made with, taken once when it begins. They are needed for every
    /// texel, and looking them up in the document each time adds up.
    private struct Ink {
        var tool = Tool.brush
        var dither = DitherPattern.off
        var buildsUp = false
        var stencilColors = false
        var palette: Palette?
    }
    private var ink = Ink()
    /// Texels this stroke has already given their final color, per material. Overlapping stamps
    /// of a large brush cover the same texels many times over; these are left alone.
    private var settled: [[Bool]] = []
    private var strokeSizes: [(width: Int, height: Int)] = []
    /// Each material's paint targets for this stroke: one per brush channel, or the mask.
    private(set) var strokeTargets: [[PaintTarget]] = []
    /// The gradient being dragged out, if any.
    var gradient: GradientFill?
    /// Painting on this material stays inside the picked pixels.
    private var limited = -1
    private var limit: PixelArea?
    private var paintedInside = false, keptOut = false
    /// Shapes repaint from scratch on every move, so every touched texel is remembered.
    private var recordingShape = false
    /// The shape being drawn on the model, if any.
    private var sheet: ShapeSheet?
    /// Projects a world position onto the stencil; set by the 3D view while a stencil is on.
    var stencilProject: ((SIMD3<Float>) -> SIMD4<UInt8>?)?
    /// Square-brush rotation in radians (Pencil barrel roll); 0 when off.
    var brushRotation: Float = 0
    /// While set, stamps report the texels they would paint here instead of painting.
    private var previewSink: ((Int, Int, Int) -> Void)?

    /// Shading brush: the palette ramp and direction for this stroke, and every texel the
    /// stroke has already stepped (so overlaps and mirrors step each pixel once).
    private var shadeRamp: [RGB8] = []
    private var shadeDirection: ShadeDirection = .lighten
    private var shadeTouched = Set<Int>()

    /// Every combination of the mirror axes that are on; one extra copy each.
    private var mirrorSets: [[Int]] = []

    init(doc: PaintDocument) {
        self.doc = doc
    }

    // MARK: Mirror math

    /// Every non-empty combination of the active mirror axes (up to 7 extra stamps).
    private static func subsets(_ axes: [Int]) -> [[Int]] {
        var out: [[Int]] = []
        let n = axes.count
        guard n > 0 else { return out }
        for mask in 1..<(1 << n) {
            var s: [Int] = []
            for i in 0..<n where mask & (1 << i) != 0 { s.append(axes[i]) }
            out.append(s)
        }
        return out
    }

    // MARK: Stroke lifecycle

    /// The targets a stroke would write to in a material right now.
    static func targets(for m: PaintMaterial, brush: BrushMaterial, erasing: Bool) -> [PaintTarget] {
        guard let id = m.activeLayerID, m.layers.isEffectivelyVisible(id), !m.layers.isLocked(id),
              let layer = m.activeLayer, !layer.isGroup,
              !layer.isNodeLayer || m.editingMask else { return [] } // node pixels come from nodes
        if m.editingMask || layer.isFill || layer.isAdjustment {
            guard let mask = layer.procedural?.corrections ?? layer.mask else { return [] }
            let g = maskGray(brush.sourceColor(.baseColor))
            return [PaintTarget(image: mask, isMask: true, lockAlpha: false, channel: nil, color: SIMD4(g, g, g, 255),
                                correction: layer.procedural != nil, inverted: layer.procedural?.inverted == true)]
        }
        guard !layer.requiresFlatten else { return [] }
        var out: [PaintTarget] = []
        if erasing {
            // The eraser clears every channel the layer has.
            for ch in Channel.allCases where layer.enabledChannels.contains(ch) {
                if let image = layer.images[ch] {
                    out.append(PaintTarget(image: image, isMask: false, lockAlpha: layer.lockAlpha,
                                           channel: ch, color: .zero))
                }
            }
            return out
        }
        for ch in Channel.allCases where brush.channels.contains(ch) && layer.enabledChannels.contains(ch) {
            guard let image = m.ensureImage(layerID: id, channel: ch) else { continue }
            out.append(PaintTarget(image: image, isMask: false, lockAlpha: layer.lockAlpha,
                                   channel: ch, color: brush.sourceColor(ch)))
        }
        return out
    }

    /// The shading brush's target in a material: the active layer's base color image, if it has one.
    static func shadeTargets(for m: PaintMaterial) -> [PaintTarget] {
        guard let id = m.activeLayerID, m.layers.isEffectivelyVisible(id), !m.layers.isLocked(id),
              let layer = m.activeLayer, !layer.isGroup, !m.editingMask, !layer.isFill, !layer.isAdjustment,
              !layer.isNodeLayer, !layer.requiresFlatten,
              layer.enabledChannels.contains(.baseColor), let image = layer.images[.baseColor] else { return [] }
        return [PaintTarget(image: image, isMask: false, lockAlpha: layer.lockAlpha, channel: .baseColor, color: .zero)]
    }

    var sampler = StrokeSampler()
    private var sequence = DabSequence(seed: 0)
    private func dab(_ point: SIMD2<Float>, pressure: Float) -> BrushDab {
        let (size, opacity) = brushParams(pressure: pressure)
        guard doc.tool == .brush || doc.tool == .eraser, let options = doc.dynamics.variation else {
            return BrushDab(size: size, opacity: opacity, angle: 0)
        }
        if previewSink != nil {
            return BrushDab(size: size, opacity: opacity, angle: Float(options.angle) * .pi / 180)
        }
        return sequence.next(options, point: point, size: size, opacity: opacity)
    }
    private var tip: BrushTip? {
        doc.tool == .brush || doc.tool == .eraser ? doc.dynamics.tip : nil
    }

    func spaced(_ point: SIMD3<Float>, pressure: Float, unit: Float) -> Bool {
        let size = brushParams(pressure: pressure).size
        guard doc.dynamics.spacing > 0, doc.tool == .brush || doc.tool == .eraser else {
            let smooth = doc.brushShape == .round && tip == nil && doc.dynamics.variation == nil
            let accepted = sampler.accepts(point, interval: Self.solidStep(size: size, round: smooth) * unit)
            owesStamp = !accepted
            return accepted
        }
        return sampler.accepts(point, interval: Float(size) * unit * Float(doc.dynamics.spacing) / 100)
    }

    /// How far a brush without spacing can move between stamps, in texels, and still leave the
    /// same line. Small brushes stamp at every step. Between two stamps of a round brush the edge
    /// dips by step² ÷ (4 × size), so this keeps that to a twentieth of a texel.
    static func solidStep(size: Int, round: Bool) -> Float {
        guard size > 3 else { return 0 }
        return round ? (0.2 * Float(size)).squareRoot() : 0.5
    }

    /// The last place the brush passed was skipped, so the line ends just short of the Pencil.
    private var owesStamp = false
    func takeOwedStamp() -> Bool {
        defer { owesStamp = false }
        return owesStamp
    }

    /// Places on the texture the brush passed since its last stamp. Stamps land on whole texels, so
    /// the next one also fills what only these would have reached.
    private var passed: [SIMD2<Float>] = []
    func passOver(_ texel: SIMD2<Float>) {
        if owesStamp { passed.append(texel) }
    }

    func beginStroke() {
        sampler = StrokeSampler()
        passed.removeAll()
        sequence = DabSequence(seed: UInt64.random(in: .min ... .max))
        doc.strokeBegan()
        doc.undo.begin()
        strokeTexels.removeAll(keepingCapacity: true)
        strokeOriginals.removeAll(keepingCapacity: true)
        stampID = 0
        owesStamp = false
        let varied = (doc.tool == .brush || doc.tool == .eraser) && doc.dynamics.options.opacity > 0
        ink = Ink(tool: doc.tool, dither: doc.dither, buildsUp: doc.pressureMode == .opacity || tip != nil || varied,
                  stencilColors: doc.stencilUseColor, palette: doc.restrictToPalette ? doc.activePalette : nil)
        settled = doc.materials.map { _ in [] }
        strokeSizes = doc.materials.map { ($0.width, $0.height) }
        recordingShape = false
        takeLimit()
        (paintedInside, keptOut) = (false, false)
        let brush = doc.brush
        let erasing = doc.tool == .eraser
        let shading = doc.tool == .shade
        shadeTouched.removeAll(keepingCapacity: true)
        shadeRamp = shading ? (doc.activePalette?.colors ?? []) : []
        shadeDirection = doc.shadeDirection
        strokeTargets = doc.materials.map { m in
            shading ? Self.shadeTargets(for: m) : Self.targets(for: m, brush: brush, erasing: erasing)
        }
        mirrorSets = Self.subsets(doc.mirrorAxes)
    }

    private func takeLimit() {
        let now = doc.paintLimit
        limited = now?.material ?? -1
        limit = now?.area
    }

    func endStroke() {
        if keptOut, !paintedInside { doc.flash("Painting stays inside the selection. Deselect to paint anywhere.") }
        (paintedInside, keptOut) = (false, false)
        recordingShape = false
        sheet = nil
        stencilProject = nil
        doc.undo.end()
        doc.strokeEnded()
    }

    func brushParams(pressure: Float) -> (size: Int, opacity: Float) {
        let p = doc.pressureCurve.evaluate(pressure)
        let params: (size: Int, opacity: Float)
        switch doc.pressureMode {
        case .size: params = (max(1, Int((Float(doc.brushSize) * p).rounded(.up))), 1)
        case .opacity: params = (doc.brushSize, max(p, 0.05))
        case .off: params = (doc.brushSize, 1)
        }
        // Shading writes whole steps: only size follows pressure.
        return doc.tool == .shade ? (params.size, 1) : params
    }

    // MARK: Brush stamps

    /// Stamp in texel space (UV view). `texel` is a continuous texel coordinate.
    func stampUV(material m: Int, at texel: SIMD2<Float>, pressure: Float) {
        stampID += 1
        let mark = dab(texel, pressure: pressure)
        let roll = brushRotation
        defer { brushRotation = roll }
        brushRotation += mark.angle
        let center = texel + mark.offset
        stampSquare(material: m, at: center, size: mark.size, opacity: mark.opacity)
        fillPassed(material: m, upTo: center, size: mark.size, opacity: mark.opacity)
        guard tip == nil, !mirrorSets.isEmpty, m < doc.materials.count else { return }
        mirrorUV(m, at: center, size: mark.size, opacity: mark.opacity)
    }

    private func mirrorUV(_ m: Int, at texel: SIMD2<Float>, size: Int, opacity: Float) {
        // Mirror through the model: find this texel's 3D point, reflect it, paint there.
        let pm = doc.positionMap(for: m)
        let cx = Int(texel.x.rounded(.down)), cy = Int(texel.y.rounded(.down))
        guard cx >= 0, cy >= 0, cx < pm.width, cy < pm.height else { return }
        let idx = cy * pm.width + cx
        guard pm.covered[idx] else { return }
        let p = pm.positions[idx], n = pm.normals[idx]
        let radius = max(Float(size) / 2, 0.5) * pm.texelWorldSize
        let frame = doc.mirrorFrame(Int(pm.owners[idx]))
        for axes in mirrorSets {
            stampSphere(center: frame.point(p, axes), radius: radius,
                        round: true, camera: nil, normal: frame.direction(n, axes),
                        opacity: opacity, nearestOnly: size <= 1, mirror: (axes, frame))
        }
    }

    /// Paints what a round stamp at each passed place covers and the one at `texel` doesn't.
    private func fillPassed(material m: Int, upTo texel: SIMD2<Float>, size: Int, opacity: Float) {
        guard !passed.isEmpty else { return }
        defer { passed.removeAll(keepingCapacity: true) }
        let half = Float(size) / 2
        func corner(_ p: SIMD2<Float>) -> SIMD2<Int> {
            SIMD2(Int((p.x - half + 0.5).rounded(.down)), Int((p.y - half + 0.5).rounded(.down)))
        }
        var rows = [Range<Int>](repeating: 0..<0, count: max(1, size))
        for o in Footprint.square(size: size, rotation: 0, round: true) {
            rows[o.y] = rows[o.y].isEmpty ? o.x..<(o.x + 1) : rows[o.y].lowerBound..<(o.x + 1)
        }
        let end = corner(texel)
        var last = end
        for p in passed {
            let at = corner(p)
            if at == last { continue }
            last = at
            let shift = at &- end
            for (j, row) in rows.enumerated() {
                // The part of this row the stamp itself has just painted.
                var from = row.upperBound, to = row.upperBound
                if rows.indices.contains(j + shift.y), !rows[j + shift.y].isEmpty {
                    let done = rows[j + shift.y]
                    from = min(row.upperBound, max(row.lowerBound, done.lowerBound - shift.x))
                    to = min(row.upperBound, max(row.lowerBound, done.upperBound - shift.x))
                }
                for i in row.lowerBound..<from { applyTexel(m, at.x + i, at.y + j, opacity: opacity, stencilPos: nil) }
                for i in to..<row.upperBound { applyTexel(m, at.x + i, at.y + j, opacity: opacity, stencilPos: nil) }
            }
        }
    }

    private func stampSquare(material m: Int, at texel: SIMD2<Float>, size: Int, opacity: Float) {
        let half = Float(size) / 2
        let ox = Int((texel.x - half + 0.5).rounded(.down))
        let oy = Int((texel.y - half + 0.5).rounded(.down))
        let c = cos(brushRotation), s = sin(brushRotation)
        let alpha = tip
        for o in Footprint.square(size: size, rotation: brushRotation, round: doc.brushShape == .round) {
            let x = (Float(o.x) + 0.5 - half) / half
            let y = (Float(o.y) + 0.5 - half) / half
            let weight = alpha?.sample(c*x + s*y, c*y - s*x) ?? 1
            guard weight > 0 else { continue }
            applyTexel(m, ox + o.x, oy + o.y, opacity: opacity * weight, stencilPos: nil)
            if alpha != nil, !mirrorSets.isEmpty, m < doc.materials.count {
                let point = SIMD2(Float(ox + o.x) + 0.5, Float(oy + o.y) + 0.5)
                mirrorUV(m, at: point, size: 1, opacity: opacity * weight)
            }
        }
    }

    // MARK: Hover preview

    /// Texels (per material) a full-pressure UV-view stamp at `texel` would paint, mirrors included.
    func previewStampUV(material m: Int, at texel: SIMD2<Float>) -> [Int: [SIMD2<Int>]] {
        collectPreview { stampUV(material: m, at: texel, pressure: 1) }
    }

    /// Texels (per material) a full-pressure stamp on the model would paint, mirrors included.
    func previewStampWorld(hit: PickHit, camera: CameraBasis) -> [Int: [SIMD2<Int>]] {
        collectPreview { stampWorld(hit: hit, pressure: 1, camera: camera) }
    }

    private func collectPreview(_ body: () -> Void) -> [Int: [SIMD2<Int>]] {
        var out: [Int: [SIMD2<Int>]] = [:]
        let saved = (mirrorSets, stampID)
        mirrorSets = Self.subsets(doc.mirrorAxes)
        takeLimit()
        previewSink = { m, x, y in out[m, default: []].append(SIMD2(x, y)) }
        body()
        previewSink = nil
        (mirrorSets, stampID) = saved
        return out
    }

    /// Stamp on the model (3D view).
    func stampWorld(hit original: PickHit, pressure: Float, camera: CameraBasis,
                    repick: (SIMD3<Float>) -> PickHit? = { _ in nil }) {
        guard doc.materials.indices.contains(original.material) else { return }
        let point = SIMD2(simd_dot(original.position, camera.right), -simd_dot(original.position, camera.up))
        let mark = dab(point, pressure: pressure)
        var hit = original
        if mark.offset != .zero {
            let unit = doc.positionMap(for: original.material).texelWorldSize
            let delta = camera.right * mark.offset.x - camera.up * mark.offset.y
            guard let moved = repick(original.position + delta * unit),
                  doc.materials.indices.contains(moved.material) else { return }
            hit = moved
        }
        let roll = brushRotation
        defer { brushRotation = roll }
        brushRotation -= mark.angle
        stampID += 1
        let (size, opacity) = (mark.size, mark.opacity)
        let hitMat = doc.materials[hit.material]
        let hx = min(hitMat.width - 1, max(0, Int((hit.uv.x * Float(hitMat.width)).rounded(.down))))
        let hy = min(hitMat.height - 1, max(0, Int((hit.uv.y * Float(hitMat.height)).rounded(.down))))
        if tip == nil || size == 1 {
            let weight = tip?.sample(0, 0) ?? 1
            if weight > 0 { applyTexel(hit.material, hx, hy, opacity: opacity * weight, stencilPos: hit.position) }
        }

        let tws = doc.positionMap(for: hit.material).texelWorldSize
        let radius = Float(size) / 2 * tws
        let round = doc.brushShape == .round
        if size > 1 {
            stampSphere(center: hit.position, radius: radius, round: round, camera: camera,
                        normal: nil, opacity: opacity, nearestOnly: false, mirror: nil)
        }
        doc.noteMirrorObject(hit.objectIndex)
        guard !mirrorSets.isEmpty else { return }
        let frame = doc.mirrorFrame(hit.objectIndex)
        for axes in mirrorSets {
            stampSphere(center: frame.point(hit.position, axes),
                        radius: max(radius, 0.5 * tws), round: round,
                        camera: camera.mirrored(axes, frame), normal: nil,
                        opacity: opacity, nearestOnly: size <= 1, mirror: (axes, frame))
        }
    }

    /// Paints texels near a world point on every visible material, object and face. Facing is checked against
    /// the camera when given, otherwise against a reference normal.
    private func stampSphere(center: SIMD3<Float>, radius: Float, round: Bool, camera: CameraBasis?,
                             normal: SIMD3<Float>?, opacity: Float, nearestOnly: Bool,
                             mirror: (axes: [Int], frame: MirrorFrame)?) {
        // A rotated square reaches √2 further at its corners.
        let rotated = camera != nil && !round && brushRotation != 0
        let searchRadius = nearestOnly ? radius * 2 : (rotated ? radius * 1.4143 : radius)
        let cosR = cos(brushRotation), sinR = sin(brushRotation)
        let alpha = tip
        let right = (camera?.right ?? .zero) * cosR + (camera?.up ?? .zero) * sinR
        let up = (camera?.up ?? .zero) * cosR - (camera?.right ?? .zero) * sinR
        var best: (mi: Int, idx: Int, d: Float, p: SIMD3<Float>)?
        for mi in doc.materials.indices {
            if !nearestOnly, previewSink == nil, strokeTargets.indices.contains(mi), strokeTargets[mi].isEmpty { continue }
            let pm = doc.paintMap(for: mi)
            pm.forEachPlace(near: center, radius: searchRadius) { idx, p, n in
                let d = p - center
                let d2 = simd_length_squared(d)
                if let cam = camera, !round && !nearestOnly {
                    if abs(simd_dot(d, right)) > radius || abs(simd_dot(d, up)) > radius
                        || abs(simd_dot(d, cam.forward)) > radius { return }
                } else if d2 > searchRadius * searchRadius {
                    return
                }
                if simd_length_squared(n) > 0 {
                    if let cam = camera {
                        if simd_dot(n, cam.eye - p) <= 0 { return }
                    } else if let ref = normal, simd_dot(n, ref) < 0.3 {
                        return
                    }
                }
                if nearestOnly {
                    if best == nil || d2 < best!.d { best = (mi, idx, d2, p) }
                    return
                }
                let sp = mirror.map { $0.frame.point(p, $0.axes) } ?? p
                var weight: Float = 1
                if let alpha, let cam = camera, radius > 0 {
                    let dx = simd_dot(d, cam.right) / radius
                    let dy = -simd_dot(d, cam.up) / radius
                    weight = alpha.sample(dx*cosR - dy*sinR, dy*cosR + dx*sinR)
                }
                if weight > 0 {
                    applyTexel(mi, idx % pm.width, idx / pm.width, opacity: opacity * weight, stencilPos: sp)
                }
            }
        }
        if let b = best {
            let pm = doc.paintMap(for: b.mi)
            let sp = mirror.map { $0.frame.point(b.p, $0.axes) } ?? b.p
            let weight = camera == nil ? 1 : (alpha?.sample(0, 0) ?? 1)
            if weight > 0 { applyTexel(b.mi, b.idx % pm.width, b.idx / pm.width, opacity: opacity * weight, stencilPos: sp) }
        }
    }

    /// Paints one texel at full strength, sampling the stencil at world point `p`.
    func projectTexel(material m: Int, x: Int, y: Int, at p: SIMD3<Float>) {
        stampID += 2
        applyTexel(m, x, y, opacity: 1, stencilPos: p)
    }

    // MARK: Fill

    /// Bucket fill from a texel. Matches the color of the current view's channel (all layers
    /// or just the active one), within the tolerance. Returns false if nothing was filled.
    @discardableResult
    func fill(material m: Int, x: Int, y: Int, hit: PickHit? = nil) -> Bool {
        fillMirrored(m, x, y, hit, region: fillRegion)
    }

    /// Fills the whole UV island under a texel. Returns false if the texel is on no island.
    @discardableResult
    func fillIsland(material m: Int, x: Int, y: Int, hit: PickHit? = nil) -> Bool {
        fillMirrored(m, x, y, hit, region: islandRegion)
    }

    /// Fills the region at a texel, and the one at each place it mirrors to. `hit` is where the 3D
    /// view was touched, which settles texels that several faces share. Every region is found
    /// before anything is painted, so one fill can't change what the next one matches.
    private func fillMirrored(_ m: Int, _ x: Int, _ y: Int, _ hit: PickHit?,
                              region: (Int, Int, Int) -> [Int]) -> Bool {
        if let hit { doc.noteMirrorObject(hit.objectIndex) }
        var regions = [(material: m, texels: region(m, x, y))]
        guard !regions[0].texels.isEmpty else { return false }
        for seed in mirrorSeeds(m, x, y, hit) {
            let i = seed.y * doc.materials[seed.material].width + seed.x
            if regions.contains(where: { $0.material == seed.material && $0.texels.contains(i) }) { continue }
            regions.append((seed.material, region(seed.material, seed.x, seed.y)))
        }
        for r in regions { _ = paintList(material: r.material, r.texels, width: doc.materials[r.material].width) }
        return true
    }

    /// The texels a fill's starting texel mirrors to. A side with no surface there is left out.
    private func mirrorSeeds(_ m: Int, _ x: Int, _ y: Int, _ hit: PickHit?) -> [(material: Int, x: Int, y: Int)] {
        guard !mirrorSets.isEmpty else { return [] }
        let source = doc.positionMap(for: m)
        let i = y * source.width + x
        guard source.covered[i] else { return [] }
        let p = hit?.position ?? source.positions[i], n = source.normals[i]
        let frame = doc.mirrorFrame(hit?.objectIndex ?? Int(source.owners[i]))
        return mirrorSets.compactMap { axes in
            let goal = frame.point(p, axes), facing = frame.direction(n, axes)
            var best: (material: Int, index: Int, distance: Float)?
            for mi in doc.materials.indices {
                let pm = doc.paintMap(for: mi)
                let radius = 3 * max(source.texelWorldSize, pm.texelWorldSize)
                pm.forEachPlace(near: goal, radius: radius) { j, place, normal in
                    let d = simd_length_squared(place - goal)
                    guard d <= radius * radius, d < best?.distance ?? .greatestFiniteMagnitude,
                          simd_dot(normal, facing) >= 0.3 || simd_length_squared(n) == 0 else { return }
                    best = (mi, j, d)
                }
            }
            return best.map { ($0.material, $0.index % doc.materials[$0.material].width, $0.index / doc.materials[$0.material].width) }
        }
    }

    /// The texels a bucket fill from here would paint.
    func fillRegion(_ m: Int, _ x: Int, _ y: Int) -> [Int] {
        guard m < doc.materials.count else { return [] }
        let mat = doc.materials[m]
        let w = mat.width, h = mat.height
        guard x >= 0, y >= 0, x < w, y < h else { return [] }
        let channel = doc.viewMode.channel
        let allLayers = doc.fillAllLayers
        let activeImage = mat.editingMask ? mat.activeLayer?.resolvedMask : mat.activeLayer?.images[channel]
        let tol = doc.fillTolerance

        func key(_ x: Int, _ y: Int) -> SIMD4<Int> {
            if allLayers {
                let v = mat.displayValue(channel, x, y)
                return SIMD4(Int((v.x * 255).rounded()), Int((v.y * 255).rounded()), Int((v.z * 255).rounded()), 255)
            }
            guard let img = activeImage else { return .zero }
            let c = img.get(x, y)
            // Fully transparent pixels all count as the same "empty" color.
            return c.w == 0 ? .zero : SIMD4(Int(c.x), Int(c.y), Int(c.z), Int(c.w))
        }
        let ref = key(x, y)
        func matches(_ k: SIMD4<Int>) -> Bool {
            let d = k &- ref
            return max(max(abs(d.x), abs(d.y)), max(abs(d.z), abs(d.w))) <= tol
        }

        var picked = [Bool](repeating: false, count: w * h)
        var list: [Int] = []
        if doc.fillContiguous {
            var stack = [y * w + x]
            picked[y * w + x] = true
            while let i = stack.popLast() {
                list.append(i)
                let px = i % w, py = i / w
                for (nx, ny) in [(px - 1, py), (px + 1, py), (px, py - 1), (px, py + 1)] {
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let j = ny * w + nx
                    if picked[j] { continue }
                    if matches(key(nx, ny)) {
                        picked[j] = true
                        stack.append(j)
                    }
                }
            }
        } else {
            for j in 0..<(w * h) where matches(key(j % w, j / w)) { list.append(j) }
        }
        return list
    }

    private func islandRegion(_ m: Int, _ x: Int, _ y: Int) -> [Int] {
        guard m < doc.materials.count else { return [] }
        let pm = doc.positionMap(for: m)
        guard x >= 0, y >= 0, x < pm.width, y < pm.height else { return [] }
        let id = pm.islands[y * pm.width + x]
        guard id >= 0 else { return [] }
        return pm.islands.indices.filter { pm.islands[$0] == id }
    }

    /// Fills the UV footprints of mesh triangles (indices into `doc.paintMesh`) and of the triangles
    /// they mirror to. Returns false if nothing was painted.
    @discardableResult
    func fillTriangles(material m: Int, _ triangles: [Int]) -> Bool {
        guard m < doc.materials.count, !triangles.isEmpty else { return false }
        let mesh = doc.paintMesh
        var wanted = [m: triangles]
        if !mirrorSets.isEmpty {
            let shown = doc.paintableRanges()
            for t in triangles {
                let object = mesh.objects.firstIndex { $0.indices.contains(3 * t) } ?? -1
                doc.noteMirrorObject(object)
                let frame = doc.mirrorFrame(object)
                for axes in mirrorSets {
                    if let twin = TriangleFill.mirrored(t, in: mesh, frame, axes, among: shown) {
                        wanted[twin.material, default: []].append(twin.triangle)
                    }
                }
            }
        }
        var painted = false
        for (mi, list) in wanted {
            let size = doc.materials[mi]
            var seen = Set<Int>()
            for t in list { seen.formUnion(TriangleFill.texels(ofTriangle: t, in: mesh, width: size.width, height: size.height)) }
            if paintList(material: mi, seen.sorted(), width: size.width) { painted = true }
        }
        return painted
    }

    private func paintList(material m: Int, _ list: [Int], width w: Int) -> Bool {
        guard !list.isEmpty else { return false }
        stampID += 2
        let opacity: Float = 1
        for i in list { applyTexel(m, i % w, i / w, opacity: opacity, stencilPos: nil) }
        return true
    }

    // MARK: Shapes

    func beginShape() {
        beginStroke()
        recordingShape = true
    }

    /// Redraws the shape from `a` to `b` (texel coordinates), replacing the previous preview.
    func updateShape(material m: Int, kind: ShapeKind, from a: SIMD2<Int>, to b: SIMD2<Int>, filled: Bool) {
        restoreShape()
        let size = doc.brushSize
        let (a, b) = shapeEnds(kind, a, b)
        heading = kind == .line ? Self.heading(b &- a) : nil
        drawShape(kind, a, b, filled: filled,
                  stroke: { stampShapePoint(m, $0, size) },
                  fill: { applyTexel(m, $0, $1, opacity: 1, stencilPos: nil) })
    }

    /// Which of the eight 45° directions the line being drawn is exactly on, if any.
    private(set) var heading: Int?

    static func heading(_ d: SIMD2<Int>) -> Int? {
        guard max(abs(d.x), abs(d.y)) >= 6, d.x == 0 || d.y == 0 || abs(d.x) == abs(d.y) else { return nil }
        return (Int((atan2(Double(d.y), Double(d.x)) / (.pi / 4)).rounded()) + 8) % 8
    }

    /// The corners to draw between, after "Equal width and height" and "Draw from center".
    private func shapeEnds(_ kind: ShapeKind, _ a: SIMD2<Int>, _ b: SIMD2<Int>) -> (SIMD2<Int>, SIMD2<Int>) {
        var delta = b &- a
        if doc.constrainShape {
            if kind == .line {
                let step = Double.pi/4
                let angle = (atan2(Double(delta.y),Double(delta.x))/step).rounded()*step
                let length = hypot(Double(delta.x),Double(delta.y))
                delta = SIMD2(Int((length*cos(angle)).rounded()), Int((length*sin(angle)).rounded()))
            } else {
                let side = max(abs(delta.x),abs(delta.y))
                delta = SIMD2(delta.x < 0 ? -side : side,delta.y < 0 ? -side : side)
            }
        }
        return (doc.fromCenter ? a &- delta : a, a &+ delta)
    }

    /// Calls `stroke` for every point the brush draws along the outline, or `fill` for every texel inside.
    private func drawShape(_ kind: ShapeKind, _ a: SIMD2<Int>, _ b: SIMD2<Int>, filled: Bool,
                           stroke: (SIMD2<Int>) -> Void, fill: (Int, Int) -> Void) {
        switch kind {
        case .line:
            Self.linePoints(a, b).forEach(stroke)
        case .ellipse, .triangle, .polygon, .rect where doc.cornerRadius > 0:
            let points = Self.outline(kind, a, b, sides: doc.polygonSides, corner: doc.cornerRadius)
            var spans = [Int: ClosedRange<Int>]()
            for i in points.indices {
                for p in Self.linePoints(points[i],points[(i+1)%points.count]) {
                    if !filled { stroke(p); continue }
                    let span = spans[p.y] ?? (p.x...p.x)
                    spans[p.y] = min(span.lowerBound,p.x)...max(span.upperBound,p.x)
                }
            }
            for (y,span) in spans { for x in span { fill(x,y) } }
        case .rect:
            let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
            if filled {
                for y in y0...y1 { for x in x0...x1 { fill(x, y) } }
            } else {
                let corners = [SIMD2(x0, y0), SIMD2(x1, y0), SIMD2(x1, y1), SIMD2(x0, y1)]
                for k in 0..<4 { Self.linePoints(corners[k], corners[(k + 1) % 4]).forEach(stroke) }
            }
        }
    }

    // MARK: Shapes (3D view)

    /// Starts a shape on the model. It lies flat on the touched face, lined up with that face's
    /// texels, and lands on whatever the camera sees behind it. `sees` says whether nothing hides a
    /// point, give or take a distance. Returns false if the touch has no material to paint.
    func beginShape(on hit: PickHit, view: ShapeCamera, sees: (SIMD3<Float>, Float) -> Bool) -> Bool {
        guard doc.materials.indices.contains(hit.material) else { return false }
        beginShape()
        brushRotation = 0
        doc.noteMirrorObject(hit.objectIndex)
        let m = doc.materials[hit.material]
        let size = SIMD2(Float(m.width), Float(m.height)), unit = doc.positionMap(for: hit.material).texelWorldSize
        let mesh = doc.paintMesh
        var face: ShapePlane?
        if let t = TriangleFill.triangle(in: mesh, material: hit.material, uv: hit.uv, position: hit.position,
                                         object: hit.objectIndex) {
            let v = (0..<3).map { mesh.vertices[Int(mesh.indices[3*t+$0])] }
            face = ShapePlane(v.map(\.position), v.map { $0.uv * size })
        }
        let right = view.camera.right * unit, down = -view.camera.up * unit, at = hit.uv * size
        // A face without usable UVs gets a sheet that faces the camera instead.
        guard let plane = face ?? ShapePlane([hit.position, hit.position + right, hit.position + down],
                                              [at, at + SIMD2(1, 0), at + SIMD2(0, 1)]) else {
            endStroke()
            return false
        }
        var spots = [ShapeSheet.Spot]()
        for mi in doc.materials.indices where !strokeTargets[mi].isEmpty {
            let pm = doc.paintMap(for: mi)
            pm.forEachPlace { i, position, normal, owner in
                // Each texel counts where it is, and again wherever a mirror puts it.
                for k in -1..<mirrorSets.count {
                    var p = position, n = normal
                    if k >= 0 {
                        let frame = doc.mirrorFrame(owner)
                        p = frame.point(p, mirrorSets[k])
                        n = frame.direction(n, mirrorSets[k])
                    }
                    guard simd_length_squared(n) == 0 || simd_dot(n, view.ray(to: p)) < 0,
                          let cell = plane.cell(p, view), sees(p, pm.texelWorldSize * 3) else { continue }
                    spots.append(ShapeSheet.Spot(material: Int32(mi), index: Int32(i), x: Int32(cell.x), y: Int32(cell.y)))
                }
            }
        }
        sheet = ShapeSheet(plane: plane, view: view, material: hit.material,
                           start: SIMD2(Int(at.x.rounded(.down)), Int(at.y.rounded(.down))), spots: spots)
        return true
    }

    /// Redraws the shape to where `ray` from the eye (or from `origin`, without perspective) meets its
    /// sheet. `pick` finds what the camera sees at a world point.
    func updateShape(kind: ShapeKind, origin: SIMD3<Float>, ray: SIMD3<Float>, filled: Bool,
                     pick: (SIMD3<Float>) -> PickHit?) {
        guard var sheet else { return }
        if let p = sheet.plane.texel(origin, ray, bothWays: sheet.view.parallel) {
            let far = SIMD2<Float>(repeating: 2048), start = SIMD2<Float>(Float(sheet.start.x), Float(sheet.start.y))
            let q = simd_clamp(p, start - far, start + far)
            sheet.end = SIMD2(Int(q.x.rounded(.down)), Int(q.y.rounded(.down)))
            self.sheet = sheet
        }
        restoreShape()
        let (a, b) = shapeEnds(kind, sheet.start, sheet.end)
        heading = kind == .line ? Self.heading(b &- a) : nil
        let size = doc.brushSize, half = Float(size) / 2
        let low = SIMD2(min(a.x, b.x) - size - 1, min(a.y, b.y) - size - 1)
        let wide = max(a.x, b.x) + size + 2 - low.x, high = max(a.y, b.y) + size + 2 - low.y
        var marked = [Bool](repeating: false, count: wide * high)
        func mark(_ x: Int, _ y: Int) {
            let x = x - low.x, y = y - low.y
            if x >= 0, y >= 0, x < wide, y < high { marked[y * wide + x] = true }
        }
        let tip = Footprint.square(size: size, rotation: 0, round: doc.brushShape == .round)
        var path = [SIMD2<Int>]()
        drawShape(kind, a, b, filled: filled, stroke: { p in
            path.append(p)
            let x = Int((Float(p.x) + 1 - half).rounded(.down)), y = Int((Float(p.y) + 1 - half).rounded(.down))
            for o in tip { mark(x + o.x, y + o.y) }
        }, fill: mark)
        for s in sheet.spots {
            let x = Int(s.x) - low.x, y = Int(s.y) - low.y
            guard x >= 0, y >= 0, x < wide, y < high, marked[y * wide + x] else { continue }
            let w = doc.materials[Int(s.material)].width
            applyTexel(Int(s.material), Int(s.index) % w, Int(s.index) / w, opacity: 1, stencilPos: nil)
        }
        // Past the first face, texels can be larger than the sheet's and slip between its points.
        // Paint the ones the outline runs over too, so it has no gaps.
        for p in path {
            let middle = SIMD2(Float(p.x) + 0.5, Float(p.y) + 0.5)
            guard let hit = pick(sheet.plane.point(middle)), doc.materials.indices.contains(hit.material) else { continue }
            let m = doc.materials[hit.material]
            let at = hit.uv * SIMD2(Float(m.width), Float(m.height)), off = simd_abs(at - middle)
            if hit.material == sheet.material, max(off.x, off.y) < 1.5 { continue }
            applyTexel(hit.material, Int(at.x.rounded(.down)), Int(at.y.rounded(.down)), opacity: 1, stencilPos: nil)
            guard !mirrorSets.isEmpty else { continue }
            let frame = doc.mirrorFrame(hit.objectIndex)
            for axes in mirrorSets {
                stampSphere(center: frame.point(hit.position, axes), radius: 0.5 * doc.positionMap(for: hit.material).texelWorldSize,
                            round: true, camera: sheet.view.camera.mirrored(axes, frame), normal: nil,
                            opacity: 1, nearestOnly: true, mirror: nil)
            }
        }
    }

    // Convex perimeter. Rasterize consecutive points with the same pixel line as Line.
    static func outline(_ kind: ShapeKind, _ a: SIMD2<Int>, _ b: SIMD2<Int>, sides: Int, corner: Int) -> [SIMD2<Int>] {
        let cx = Double(a.x+b.x)/2, cy = Double(a.y+b.y)/2
        let rx = Double(abs(b.x-a.x))/2, ry = Double(abs(b.y-a.y))/2
        func pixel(_ x: Double, _ y: Double) -> SIMD2<Int> {
            SIMD2(Int((cx+x).rounded()), Int((cy+y).rounded()))
        }
        if rx == 0 || ry == 0 { return [a,b] }
        var points = [SIMD2<Int>]()
        if kind == .rect {
            let r = min(Double(corner),rx,ry)
            let steps = max(1,Int(ceil(r*2)))
            for k in 0..<4 {
                let x = (k == 0 || k == 3) ? rx-r : r-rx
                let y = k < 2 ? ry-r : r-ry
                for j in 0...steps {
                    let t = (Double(k)+Double(j)/Double(steps))*Double.pi/2
                    points.append(pixel(x+r*cos(t),y+r*sin(t)))
                }
            }
        } else {
            let count = kind == .ellipse ? max(12,Int(ceil(max(rx,ry)*7))) : (kind == .triangle ? 3 : sides)
            for k in 0..<count {
                let t = Double(k)*2*Double.pi/Double(count)
                let p = pixel(rx*sin(t),-ry*cos(t))
                if points.last != p { points.append(p) }
            }
        }
        return points
    }

    private func stampShapePoint(_ m: Int, _ p: SIMD2<Int>, _ size: Int) {
        stampID += 2 // each point is its own pass, so overlaps don't stack in opacity mode
        stampSquare(material: m, at: SIMD2(Float(p.x) + 0.5, Float(p.y) + 0.5), size: size, opacity: 1)
    }

    /// Puts back every texel the current shape preview changed.
    private func restoreShape() {
        guard recordingShape else { return }
        for (key, value) in strokeOriginals {
            let t = (key >> 58) & 0x1F
            let m = (key >> 44) & 0x3FFF
            let y = (key >> 22) & 0x3FFFFF
            let x = key & 0x3FFFFF
            guard m < strokeTargets.count, t < strokeTargets[m].count else { continue }
            let target = strokeTargets[m][t]
            target.image.set(x, y, value)
            target.image.markDirty(x, y)
            markChanged(m, target)
        }
        strokeOriginals.removeAll(keepingCapacity: true)
        strokeTexels.removeAll(keepingCapacity: true)
    }

    static func linePoints(_ a: SIMD2<Int>, _ b: SIMD2<Int>) -> [SIMD2<Int>] {
        var out: [SIMD2<Int>] = []
        var x = a.x, y = a.y
        let dx = abs(b.x - a.x), dy = -abs(b.y - a.y)
        let sx = a.x < b.x ? 1 : -1, sy = a.y < b.y ? 1 : -1
        var err = dx + dy
        while true {
            out.append(SIMD2(x, y))
            if x == b.x && y == b.y { break }
            let e2 = 2 * err
            if e2 >= dy { err += dy; x += sx }
            if e2 <= dx { err += dx; y += sy }
        }
        return out
    }

    // MARK: Outline helper

    /// Paints a one-texel outline (brush channels) around everything on the active layer.
    @discardableResult
    func outlineActiveLayer(material m: Int) -> Int {
        guard m < doc.materials.count else { return 0 }
        let mat = doc.materials[m]
        guard let layer = mat.activeLayer, !layer.isGroup else { return 0 }
        let images = Array(layer.images.values)
        guard !images.isEmpty else { return 0 }
        let w = mat.width, h = mat.height
        var solid = [Bool](repeating: false, count: w * h)
        for img in images {
            for y in 0..<h {
                for x in 0..<w where img.get(x, y).w > 0 { solid[y * w + x] = true }
            }
        }
        var list: [Int] = []
        for y in 0..<h {
            for x in 0..<w where !solid[y * w + x] {
                if (x > 0 && solid[y * w + x - 1]) || (x < w - 1 && solid[y * w + x + 1])
                    || (y > 0 && solid[(y - 1) * w + x]) || (y < h - 1 && solid[(y + 1) * w + x]) {
                    list.append(y * w + x)
                }
            }
        }
        _ = paintList(material: m, list, width: w)
        return list.count
    }

    // MARK: Texel write

    func markChanged(_ m: Int, _ target: PaintTarget) {
        let material = doc.materials[m]
        if let ch = target.channel {
            material.dirtyChannels.insert(ch)
        } else {
            material.compositeDirty = true // a mask affects every channel
        }
    }

    private func applyTexel(_ m: Int, _ x: Int, _ y: Int, opacity: Float, stencilPos: SIMD3<Float>?) {
        if let sink = previewSink {
            if x >= 0, y >= 0, m != limited || limit?.contains(x, y) != false { sink(m, x, y) }
            return
        }
        guard m < strokeTargets.count, !strokeTargets[m].isEmpty,
              x >= 0, y >= 0, x < strokeSizes[m].width, y < strokeSizes[m].height else { return }
        if m == limited {
            guard limit?.contains(x, y) != false else { keptOut = true; return }
        }
        paintedInside = true
        let place = y * strokeSizes[m].width + x
        if !settled[m].isEmpty, settled[m][place] { return }

        // Dither decides per texel, in texture space, before anything else.
        let dither = ink.dither
        guard dither.covers(x, y, amount: opacity) else { return }
        var opacity = dither.usesFullOpacity ? 1 : opacity

        // Stencil: texels outside the image (or on transparent pixels) get nothing.
        var stencilColor: SIMD4<UInt8>?
        if let project = stencilProject, ink.tool != .eraser {
            guard let p = stencilPos, let s = project(p) else { return }
            stencilColor = s
            opacity *= Float(s.w) / 255
        }

        let texelKey = (m << 44) | (y << 22) | x

        if ink.tool == .shade {
            if let s = stencilColor, s.w == 0 { return }
            shadeTexel(m, x, y, key: texelKey)
            return
        }

        // Effective opacity for this texel (shared by every channel the brush writes).
        var amount = opacity
        let opacityMode = ink.buildsUp && !recordingShape
        if opacityMode {
            var s = strokeTexels[texelKey] ?? TexelState(committed: 0, pass: 0, lastStamp: -10)
            if s.lastStamp >= stampID - 1 {
                s.pass = max(s.pass, opacity)                    // still on this texel
            } else {
                s.committed += s.pass * (1 - s.committed)        // came back: new pass
                s.pass = opacity
            }
            s.lastStamp = stampID
            amount = s.committed + s.pass * (1 - s.committed)
            let same = s.written == amount && stencilColor == nil
            s.written = amount
            strokeTexels[texelKey] = s
            if same { return }
        }

        for (t, target) in strokeTargets[m].enumerated() {
            let image = target.image
            guard image.contains(x, y) else { continue }
            let current = image.get(x, y)
            if target.lockAlpha && (current.w == 0 || ink.tool == .eraser) { continue }
            doc.undo.willModify(image: image, x: x, y: y)

            var base = current
            if opacityMode || recordingShape {
                let origKey = texelKey | (t << 58)
                if let o = strokeOriginals[origKey] { base = o } else { strokeOriginals[origKey] = current }
                if recordingShape { base = current }
            }

            var src = target.color
            if let s = stencilColor, ink.stencilColors, target.channel == .baseColor {
                src = SIMD4(s.x, s.y, s.z, 255)
            }

            let result = Self.mixed(target, base: base, src: src, amount: amount, erasing: ink.tool == .eraser, palette: ink.palette)
            image.set(x, y, result)
            image.markDirty(x, y)
            markChanged(m, target)
        }
        if amount >= 1, stencilColor == nil, !recordingShape {
            if settled[m].isEmpty {
                settled[m] = [Bool](repeating: false, count: strokeSizes[m].width * strokeSizes[m].height)
            }
            settled[m][place] = true
        }
    }

    /// What a target's pixel becomes when `src` is put over `base`.
    static func mixed(_ target: PaintTarget, base: SIMD4<UInt8>, src: SIMD4<UInt8>, amount: Float, erasing: Bool,
                      palette: Palette?) -> SIMD4<UInt8> {
        var result: SIMD4<UInt8>
        if target.isMask {
            let goal = erasing ? 255 : src.x
            if target.correction {
                let v = target.inverted ? 255 - goal : goal
                result = blend(src: SIMD4(v, v, v, 255), opacity: amount, dst: base)
            } else {
                let v = maskTexel(current: base.x, goal: goal, amount: amount)
                result = SIMD4(v, v, v, 255)
            }
        } else if erasing {
            result = SIMD4(base.x, base.y, base.z, byte(Float(base.w) * (1 - amount)))
        } else if target.lockAlpha {
            // Recolor existing pixels only; keep their alpha.
            func mixc(_ s: UInt8, _ d: UInt8) -> UInt8 { byte(Float(d) + (Float(s) - Float(d)) * amount) }
            result = SIMD4(mixc(src.x, base.x), mixc(src.y, base.y), mixc(src.z, base.z), base.w)
        } else {
            result = blend(src: src, opacity: amount, dst: base)
        }
        if let palette, target.channel == .baseColor, !erasing, result.w > 0 {
            let snapped = palette.nearest(to: RGB8(result))
            result = SIMD4(snapped.r, snapped.g, snapped.b, result.w)
        }
        return result
    }

    /// Steps one texel along the palette ramp, once per stroke. Opacity and lock alpha don't
    /// apply (alpha is always kept); dither and the stencil have already gated coverage.
    private func shadeTexel(_ m: Int, _ x: Int, _ y: Int, key: Int) {
        guard !shadeTouched.contains(key) else { return }
        shadeTouched.insert(key)
        for target in strokeTargets[m] {
            let image = target.image
            guard image.contains(x, y) else { continue }
            let current = image.get(x, y)
            guard let result = ShadeStep.next(current, ramp: shadeRamp, direction: shadeDirection),
                  result != current else { continue }
            doc.undo.willModify(image: image, x: x, y: y)
            image.set(x, y, result)
            image.markDirty(x, y)
            markChanged(m, target)
        }
    }

    static func byte(_ v: Float) -> UInt8 {
        UInt8(max(0, min(255, v.rounded())))
    }

    /// Straight-alpha "over".
    static func blend(src: SIMD4<UInt8>, opacity: Float, dst: SIMD4<UInt8>) -> SIMD4<UInt8> {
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
