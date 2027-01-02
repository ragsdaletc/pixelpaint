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

    /// This camera reflected and turned the way a copy is.
    func mirrored(_ axes: PaintCopy, _ frame: MirrorFrame) -> CameraBasis {
        CameraBasis(eye: frame.point(eye, axes),
                    right: frame.direction(right, axes),
                    up: frame.direction(up, axes),
                    forward: frame.direction(forward, axes))
    }
}

enum ShapeKind: String { case line, rect, ellipse, triangle, polygon }

/// Applies brush, eraser, fill and shape strokes to layer images. On Pixel materials in whole texels only.
final class Painter {
    static func maskGray(_ c: SIMD4<UInt8>) -> UInt8 {
        byte(0.2126 * Float(c.x) + 0.7152 * Float(c.y) + 0.0722 * Float(c.z))
    }

    static func maskTexel(current: UInt8, goal: UInt8, amount: Float) -> UInt8 {
        byte(Float(current) + (Float(goal) - Float(current)) * amount)
    }

    unowned let doc: PaintDocument

    /// Per-texel stroke state for opacity mode and Smooth materials, for each material.
    /// While the brush stays on a texel, its opacity rises to the strongest pressure seen
    /// (no runaway build-up from the many stamps per pass). When the brush leaves and comes
    /// back, that's a new pass, which adds on top of the earlier ones.
    private var strokeTiles: [StrokeTiles] = []
    /// Pixel values from before the stroke, per target image (cloning, and shapes on Pixel materials).
    private var strokeOriginals: [Int: SIMD4<UInt8>] = [:]
    private var stampID = 0
    /// The settings a stroke is made with, taken once when it begins. They are needed for every
    /// texel, and looking them up in the document each time adds up.
    private struct Ink {
        var tool = Tool.brush
        var dither = DitherPattern.off
        var buildsUp = false
        var stencilColors = false
        var greenUp = false
        var palette: Palette?
        var strength: Float = 1
        /// How much of its color each stamp adds.
        var flow: Float = 1
    }
    private var ink = Ink()
    /// The materials this stroke paints on smoothly: stamps fade at their edge, and move by parts of a texel.
    private var smoothHere: [Bool] = []
    private var smoothTip: TipPicture?
    private var hardness: Float = 1
    /// The stroke was last on a smooth material.
    private var onSmooth = false
    /// The opacity of the stamp being made, without its edge. Flow builds up to it.
    private var ceiling: Float = 1
    /// Where the last smooth stamp was. Without gaps between stamps, the next one is drawn from there.
    private var lastPlace: (material: Int, texel: SIMD2<Float>)?
    private var lastPoint: SIMD3<Float>?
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
    /// The second value asks for it to be read smoothly.
    var stencilProject: ((SIMD3<Float>, Bool) -> SIMD4<UInt8>?)?
    /// The ways a normal map's right and down point, when the stencil is one.
    var stencilWays: (right: SIMD3<Float>, down: SIMD3<Float>)?
    /// The copy being painted now.
    private var copying: (copy: PaintCopy, frame: MirrorFrame)?
    /// Square-brush rotation in radians (Pencil barrel roll); 0 when off.
    var brushRotation: Float = 0
    /// While set, stamps report the texels they would paint here instead of painting.
    private var previewSink: ((Int, Int, Int) -> Void)?

    /// Shading brush: the palette ramp and direction for this stroke, and every texel the
    /// stroke has already stepped (so overlaps and mirrors step each pixel once).
    private var shadeRamp: [RGB8] = []
    private var shadeDirection: ShadeDirection = .lighten
    private var shadeTouched = Set<Int>()

    /// Everywhere else this stroke appears: across the mirrors, and around the axis it's repeated on.
    private var mirrorSets: [PaintCopy] = []

    // Clone, smudge and blur.
    /// Set by the first stroke after the source is picked.
    var cloneStart: CloneStart?
    /// Where the clone brush is copying from at this moment.
    private(set) var cloneNow: CloneSource?
    private var cloningTexture = false
    /// The source of each texel looked up so far, or -1 without one.
    private var cloned: [Int: Int] = [:]
    /// A stamp of smudge or blur is worked out as a whole, so texels don't pick up each other's result.
    private struct Gathered {
        var m: Int, x: Int, y: Int
        var opacity: Float
        /// Where it is on the model and how far the brush moved there, when that decides what is dragged along.
        var place: SIMD3<Float>?
        var move: SIMD3<Float>
    }
    private var gathered: [Gathered] = []
    private var lastSpot: SIMD3<Float>?
    private var lastTexel: SIMD2<Int>?
    /// How far the brush moved since its last stamp, on the model and on the texture.
    private var moved = SIMD3<Float>.zero
    private var slid = SIMD2<Int>.zero

    init(doc: PaintDocument) {
        self.doc = doc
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
        var mark = wholeDab(point, pressure: pressure)
        if doc.pressureMode == .size {
            let size = brushParams(pressure: pressure).size
            mark.width = exactSize(pressure: pressure) * Float(mark.size) / Float(size)
        }
        return mark
    }

    private func exactSize(pressure: Float) -> Float {
        doc.pressureMode == .size ? Float(doc.brushSize) * doc.pressureCurve.evaluate(pressure) : Float(doc.brushSize)
    }

    private func wholeDab(_ point: SIMD2<Float>, pressure: Float) -> BrushDab {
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
        if doc.tool == .smudge || doc.tool == .blur {
            // One stamp for each texel moved. More would only depend on how far in the view is zoomed.
            owesStamp = false
            return sampler.accepts(point, interval: Self.retouchStep(size) * unit)
        }
        if onSmooth, doc.dynamics.spacing == 0 || !(doc.tool == .brush || doc.tool == .eraser) {
            let accepted = sampler.accepts(point, interval: smoothStep(max(1, exactSize(pressure: pressure))) * unit)
            owesStamp = !accepted
            return accepted
        }
        if ink.flow < 1, doc.dynamics.spacing == 0 {
            owesStamp = false
            return sampler.accepts(point, interval: max(0.5, Float(size) / 16) * unit)
        }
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

    /// Stamps that can be drawn as one line from the last one don't have to be close together.
    private var joinsStamps: Bool {
        guard doc.tool == .brush || doc.tool == .eraser else { return doc.tool == .clone }
        return smoothTip == nil && ink.flow >= 1 && doc.dynamics.spacing == 0 && doc.dynamics.variation == nil
    }

    private func smoothStep(_ size: Float) -> Float {
        joinsStamps ? max(1, size / 8) : max(0.5, size / (smoothTip == nil ? 16 : 24))
    }

    private static func retouchStep(_ size: Int) -> Float { max(1, Float(size) / 8) }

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
        strokeTiles = doc.materials.map { StrokeTiles(width: $0.width, height: $0.height) }
        strokeOriginals.removeAll(keepingCapacity: true)
        stampID = 0
        owesStamp = false
        let painting = doc.tool == .brush || doc.tool == .eraser
        let varied = painting && doc.dynamics.options.opacity > 0, flow = painting && doc.dither == .off ? Float(doc.dynamics.rate) / 100 : 1
        ink = Ink(tool: doc.tool, dither: doc.dither, buildsUp: doc.pressureMode == .opacity || tip != nil || varied || flow < 1,
                  stencilColors: doc.stencilUse == .colors, greenUp: doc.normalsGreenUp, palette: doc.restrictToPalette ? doc.activePalette : nil,
                  strength: Float(doc.retouchStrength), flow: flow)
        smoothHere = doc.materials.map { paintsSmoothly($0) }
        takeEdge()
        onSmooth = smoothHere[safe: doc.activeMaterial] ?? false
        (lastPlace, lastPoint) = (nil, nil)
        gathered.removeAll(keepingCapacity: true)
        cloned.removeAll(keepingCapacity: true)
        (lastSpot, lastTexel) = (nil, nil)
        if !doc.cloneAligned { cloneStart = nil }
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
            shading ? Self.shadeTargets(for: m) : Self.targets(for: m, brush: brush, erasing: erasing || doc.tool.retouches)
        }
        mirrorSets = doc.paintCopies
    }

    /// Dither, a palette and shading work in whole texels.
    private func paintsSmoothly(_ m: PaintMaterial) -> Bool {
        m.smooth && doc.tool != .shade && doc.dither == .off && !(doc.restrictToPalette && doc.activePalette != nil)
    }

    private func takeEdge() {
        smoothTip = tip.map(TipPicture.init)
        hardness = smoothTip != nil ? 1 : Float(doc.dynamics.edge) / 100
    }

    private func isSmooth(_ m: Int) -> Bool {
        if previewSink != nil { return doc.materials[safe: m].map(paintsSmoothly) ?? false }
        return smoothHere.indices.contains(m) && smoothHere[m]
    }

    /// The preview shows the whole brush, and none of its fading edge.
    private func brushEdge(radius: Float) -> BrushEdge { BrushEdge(radius: radius, hardness: previewSink == nil ? hardness : 1) }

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
        cloneNow = nil
        stencilProject = nil
        stencilWays = nil
        strokeTiles = strokeSizes.map { StrokeTiles(width: $0.width, height: $0.height) }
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
        beginRetouch(material: m, at: center)
        defer { finishRetouch() }
        ceiling = mark.opacity
        onSmooth = isSmooth(m)
        if onSmooth {
            passed.removeAll(keepingCapacity: true)
            stampSmooth(material: m, at: center, mark)
            return
        }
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
        let before = SIMD2(cx, cy) &- slid
        var move = SIMD3<Float>.zero
        if before.x >= 0, before.y >= 0, before.x < pm.width, before.y < pm.height {
            let k = before.y * pm.width + before.x
            if pm.covered[k], pm.islands[k] == pm.islands[idx] { move = p - pm.positions[k] }
        }
        for axes in mirrorSets {
            moved = frame.direction(move, axes)
            stampSphere(center: frame.point(p, axes), radius: radius,
                        round: true, camera: nil, normal: frame.direction(n, axes),
                        opacity: opacity, nearestOnly: size <= 1, mirror: (axes, frame))
        }
    }

    /// A stamp whose middle can be anywhere on a texel, and whose edge fades.
    private func stampSmooth(material m: Int, at center: SIMD2<Float>, _ mark: BrushDab) {
        guard let material = doc.materials[safe: m] else { return }
        let size = takeSize(mark), radius = size / 2, opacity = ceiling
        let back = joinsStamps && lastPlace?.material == m ? (lastPlace?.texel ?? center) - center : .zero
        lastPlace = (m, center)
        let edge = brushEdge(radius: radius), round = doc.brushShape == .round
        let tip = smoothTip, level = tip?.level(size) ?? 0
        let reach = round ? edge.outer : edge.outer * 1.4143
        let low = center + simd_min(back, .zero) - reach, high = center + simd_max(back, .zero) + reach
        let x0 = max(0, Int(low.x.rounded(.down))), x1 = min(material.width - 1, Int(high.x.rounded(.down)))
        let y0 = max(0, Int(low.y.rounded(.down))), y1 = min(material.height - 1, Int(high.y.rounded(.down)))
        let c = cos(brushRotation), s = sin(brushRotation)
        func turned(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(c * p.x + s * p.y, c * p.y - s * p.x) }
        let turnedBack = turned(back)
        if x0 <= x1, y0 <= y1 {
            for y in y0...y1 {
                for x in x0...x1 {
                    let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - center
                    var weight = edge.fade(round ? BrushEdge.distance(p, back) : BrushEdge.side(turned(p), turnedBack))
                    guard weight > 0 else { continue }
                    if previewSink != nil, weight < 0.5 { continue }
                    if let tip { weight *= tip.sample(turned(p) / radius, level) }
                    if weight > 0.002 { applyTexel(m, x, y, opacity: opacity * weight, stencilPos: nil) }
                }
            }
        }
        guard !mirrorSets.isEmpty, let here = surface(m, center) else { return }
        // On the other side, the brush lies on the surface the way it does here.
        let pm = doc.positionMap(for: m), unit = pm.texelWorldSize, frame = doc.mirrorFrame(here.owner)
        var from: SIMD3<Float>?
        if back != .zero, let last = surface(m, center + back)?.point {
            let far = 4 * (simd_length(back) + 1) * unit
            if simd_distance(last, here.point) < far { from = last }
        }
        var view: CameraBasis?
        if !round || tip != nil, let u = here.u, let v = here.v, simd_length_squared(u) > 0 {
            let right = simd_normalize(u), down = v - right * simd_dot(v, right)
            if simd_length_squared(down) > 0 {
                let facing = simd_length_squared(here.normal) > 0 ? simd_normalize(here.normal) : simd_normalize(simd_cross(right, down))
                view = CameraBasis(eye: here.point + facing * (1000 * size * unit), right: right, up: -simd_normalize(down), forward: -facing)
            }
        }
        var move = SIMD3<Float>.zero
        if slid != .zero, let before = surface(m, center - SIMD2(Float(slid.x), Float(slid.y))), before.island == here.island {
            move = here.point - before.point
        }
        let roll = brushRotation
        defer { brushRotation = roll }
        // The view from outside turns the other way.
        if view != nil { brushRotation = -roll }
        for axes in mirrorSets {
            moved = frame.direction(move, axes)
            stampSphere(center: frame.point(here.point, axes), radius: radius * unit, round: round || view == nil,
                        camera: view?.mirrored(axes, frame), normal: view == nil ? frame.direction(here.normal, axes) : nil,
                        opacity: opacity, nearestOnly: false, mirror: (axes, frame), from: from.map { frame.point($0, axes) })
        }
    }

    /// The size of a smooth stamp. Less than one texel wide, it gets fainter instead.
    private func takeSize(_ mark: BrushDab) -> Float {
        let size = mark.width ?? Float(mark.size)
        ceiling = mark.opacity * min(1, max(0.02, size))
        return max(1, size)
    }

    /// Where a place on the texture is on the model, and how far one texel goes along U and V there.
    private func surface(_ m: Int, _ at: SIMD2<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, owner: Int, island: Int32,
                                                          u: SIMD3<Float>?, v: SIMD3<Float>?)? {
        let pm = doc.positionMap(for: m)
        let x = Int(at.x.rounded(.down)), y = Int(at.y.rounded(.down))
        guard x >= 0, y >= 0, x < pm.width, y < pm.height else { return nil }
        let i = y * pm.width + x
        guard pm.covered[i] else { return nil }
        func step(_ dx: Int, _ dy: Int) -> SIMD3<Float>? {
            for side in [1, -1] {
                let nx = x + dx * side, ny = y + dy * side
                guard nx >= 0, ny >= 0, nx < pm.width, ny < pm.height else { continue }
                let k = ny * pm.width + nx
                if pm.covered[k], pm.islands[k] == pm.islands[i] { return (pm.positions[k] - pm.positions[i]) * Float(side) }
            }
            return nil
        }
        let u = step(1, 0), v = step(0, 1)
        var point = pm.positions[i]
        if let u { point += u * (at.x - Float(x) - 0.5) }
        if let v { point += v * (at.y - Float(y) - 0.5) }
        return (point, pm.normals[i], Int(pm.owners[i]), pm.islands[i], u, v)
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
        let saved = (mirrorSets, stampID), edge = (smoothTip, hardness, ceiling, onSmooth), last = (lastPlace, lastPoint)
        mirrorSets = doc.paintCopies
        takeLimit()
        takeEdge()
        (lastPlace, lastPoint) = (nil, nil)
        previewSink = { m, x, y in out[m, default: []].append(SIMD2(x, y)) }
        body()
        previewSink = nil
        (mirrorSets, stampID) = saved
        (smoothTip, hardness, ceiling, onSmooth) = edge
        (lastPlace, lastPoint) = last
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
        let spot = beginRetouch(hit, x: hx, y: hy, size: size)
        defer { finishRetouch() }
        ceiling = opacity
        onSmooth = isSmooth(hit.material)
        if onSmooth {
            let wide = takeSize(mark), unit = doc.positionMap(for: hit.material).texelWorldSize, round = doc.brushShape == .round
            let close = max(4, 3 * smoothStep(wide)) * unit
            let from = joinsStamps ? lastPoint.flatMap { simd_distance($0, hit.position) <= close ? $0 : nil } : nil
            lastPoint = hit.position
            let painted = stampSphere(center: hit.position, radius: wide / 2 * unit, round: round, camera: camera, normal: nil,
                                      opacity: ceiling, nearestOnly: false, mirror: nil, from: from)
            // Where texels are large, a small brush can fall between them.
            if !painted {
                let weight = smoothTip.map { $0.sample(.zero, $0.level(wide)) } ?? 1
                applyTexel(hit.material, hx, hy, opacity: ceiling * weight, stencilPos: spot, place: spot)
            }
            doc.noteMirrorObject(hit.objectIndex)
            guard !mirrorSets.isEmpty else { return }
            let frame = doc.mirrorFrame(hit.objectIndex), move = moved
            for axes in mirrorSets {
                moved = frame.direction(move, axes)
                stampSphere(center: frame.point(hit.position, axes), radius: wide / 2 * unit, round: round,
                            camera: camera.mirrored(axes, frame), normal: nil, opacity: ceiling, nearestOnly: false,
                            mirror: (axes, frame), from: from.map { frame.point($0, axes) })
            }
            return
        }
        if tip == nil || size == 1 {
            let weight = tip?.sample(0, 0) ?? 1
            if weight > 0 { applyTexel(hit.material, hx, hy, opacity: opacity * weight, stencilPos: spot, place: spot) }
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
        let move = moved
        for axes in mirrorSets {
            moved = frame.direction(move, axes)
            stampSphere(center: frame.point(hit.position, axes),
                        radius: max(radius, 0.5 * tws), round: round,
                        camera: camera.mirrored(axes, frame), normal: nil,
                        opacity: opacity, nearestOnly: size <= 1, mirror: (axes, frame))
        }
    }

    /// Paints texels near a world point on every visible material, object and face. Facing is checked against
    /// the camera when given, otherwise against a reference normal. `from`: where the last stamp was, to draw the line
    /// between them too. Returns whether anything was near.
    @discardableResult
    private func stampSphere(center: SIMD3<Float>, radius: Float, round: Bool, camera: CameraBasis?,
                             normal: SIMD3<Float>?, opacity: Float, nearestOnly: Bool,
                             mirror: (copy: PaintCopy, frame: MirrorFrame)?, from: SIMD3<Float>? = nil) -> Bool {
        copying = mirror
        defer { copying = nil }
        // A rotated square reaches √2 further at its corners.
        let rotated = camera != nil && !round && brushRotation != 0
        let searchRadius = nearestOnly ? radius * 2 : (rotated ? radius * 1.4143 : radius)
        let cosR = cos(brushRotation), sinR = sin(brushRotation)
        let alpha = tip
        let right = (camera?.right ?? .zero) * cosR + (camera?.up ?? .zero) * sinR
        let up = (camera?.up ?? .zero) * cosR - (camera?.right ?? .zero) * sinR
        var best: (mi: Int, idx: Int, d: Float, p: SIMD3<Float>)?
        var painted = false
        // The line back to the last stamp.
        let back = from.map { $0 - center } ?? .zero, backSquared = simd_length_squared(back)
        func fromLine(_ d: SIMD3<Float>) -> SIMD3<Float> {
            backSquared > 0 ? d - back * min(1, max(0, simd_dot(d, back) / backSquared)) : d
        }
        let flatBack = SIMD2(simd_dot(back, right), simd_dot(back, up)), deep = abs(simd_dot(back, camera?.forward ?? .zero))
        for mi in doc.materials.indices {
            if !nearestOnly, previewSink == nil, strokeTargets.indices.contains(mi), strokeTargets[mi].isEmpty { continue }
            let pm = doc.paintMap(for: mi)
            if !nearestOnly, isSmooth(mi) {
                let unit = max(pm.texelWorldSize, 1e-9), edge = brushEdge(radius: radius / unit), flat = camera != nil && !round
                let wide = smoothTip, level = wide?.level(2 * radius / unit) ?? 0
                let reach = edge.outer * unit * (flat ? 1.7321 : 1) + backSquared.squareRoot() / 2
                pm.forEachPlace(near: center + back / 2, radius: reach) { idx, p, n in
                    let d = p - center
                    var weight: Float
                    if flat, let cam = camera {
                        if abs(simd_dot(d, cam.forward)) > radius + unit + deep { return }
                        weight = edge.fade(BrushEdge.side(SIMD2(simd_dot(d, right), simd_dot(d, up)), flatBack) / unit)
                    } else {
                        weight = edge.fade(simd_length(fromLine(d)) / unit)
                    }
                    guard weight > 0 else { return }
                    if simd_length_squared(n) > 0 {
                        if let cam = camera {
                            if simd_dot(n, cam.eye - p) <= 0 { return }
                        } else if let ref = normal, simd_dot(n, ref) < 0.3 {
                            return
                        }
                    }
                    if previewSink != nil, weight < 0.5 { return }
                    if let wide, let cam = camera {
                        let dx = simd_dot(d, cam.right) / radius, dy = -simd_dot(d, cam.up) / radius
                        weight *= wide.sample(SIMD2(dx * cosR - dy * sinR, dy * cosR + dx * sinR), level)
                    }
                    painted = true
                    guard weight > 0.002 else { return }
                    let sp = mirror.map { $0.frame.source(p, $0.copy) } ?? p
                    applyTexel(mi, idx % pm.width, idx / pm.width, opacity: opacity * weight, stencilPos: sp, place: p)
                }
                continue
            }
            pm.forEachPlace(near: center + back / 2, radius: searchRadius + backSquared.squareRoot() / 2) { idx, p, n in
                let d = fromLine(p - center)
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
                let sp = mirror.map { $0.frame.source(p, $0.copy) } ?? p
                var weight: Float = 1
                if let alpha, let cam = camera, radius > 0 {
                    let dx = simd_dot(d, cam.right) / radius
                    let dy = -simd_dot(d, cam.up) / radius
                    weight = alpha.sample(dx*cosR - dy*sinR, dy*cosR + dx*sinR)
                }
                if weight > 0 {
                    painted = true
                    applyTexel(mi, idx % pm.width, idx / pm.width, opacity: opacity * weight, stencilPos: sp, place: p)
                }
            }
        }
        if let b = best {
            let pm = doc.paintMap(for: b.mi)
            let sp = mirror.map { $0.frame.source(b.p, $0.copy) } ?? b.p
            let weight = camera == nil ? 1 : (alpha?.sample(0, 0) ?? 1)
            if weight > 0 { applyTexel(b.mi, b.idx % pm.width, b.idx / pm.width, opacity: opacity * weight, stencilPos: sp, place: b.p) }
            painted = true
        }
        return painted
    }

    /// Paints one texel at full strength, sampling the stencil at world point `p`.
    func projectTexel(material m: Int, x: Int, y: Int, at p: SIMD3<Float>) {
        stampID += 2
        ink.flow = 1
        applyTexel(m, x, y, opacity: 1, stencilPos: p)
    }

    // MARK: Fill

    /// Bucket fill from a texel. Matches the color of the current view's channel (all layers
    /// or just the active one), within the tolerance. Returns false if nothing was filled.
    @discardableResult
    func fill(material m: Int, x: Int, y: Int, hit: PickHit? = nil) -> Bool {
        fillMirrored(m, x, y, hit, soft: doc.fillSoftness, region: fillRegion)
    }

    /// Fills the whole UV island under a texel. Returns false if the texel is on no island.
    @discardableResult
    func fillIsland(material m: Int, x: Int, y: Int, hit: PickHit? = nil) -> Bool {
        fillMirrored(m, x, y, hit, region: islandRegion)
    }

    /// Fills the region at a texel, and the one at each place it mirrors to. `hit` is where the 3D
    /// view was touched, which settles texels that several faces share. Every region is found
    /// before anything is painted, so one fill can't change what the next one matches.
    private func fillMirrored(_ m: Int, _ x: Int, _ y: Int, _ hit: PickHit?, soft: Int = 0,
                              region: (Int, Int, Int) -> [Int]) -> Bool {
        if let hit { doc.noteMirrorObject(hit.objectIndex) }
        var regions = [(material: m, texels: region(m, x, y))]
        guard !regions[0].texels.isEmpty else { return false }
        for seed in mirrorSeeds(m, x, y, hit) {
            let i = seed.y * doc.materials[seed.material].width + seed.x
            if regions.contains(where: { $0.material == seed.material && $0.texels.contains(i) }) { continue }
            regions.append((seed.material, region(seed.material, seed.x, seed.y)))
        }
        for r in regions { _ = paintList(material: r.material, r.texels, width: doc.materials[r.material].width, soft: soft) }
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

    private func paintList(material m: Int, _ list: [Int], width w: Int, soft: Int = 0) -> Bool {
        guard !list.isEmpty else { return false }
        stampID += 2
        if soft > 0, isSmooth(m) {
            // It fades on its own islands. Where they end there's no edge to soften.
            let islands = doc.positionMap(for: m).islands
            var own = Set<Int32>()
            for i in list where islands[i] >= 0 { own.insert(islands[i]) }
            if own.isEmpty { own = [-1] }
            for (i, weight) in SoftEdge.spread(list, width: w, height: doc.materials[m].height, soft: soft, counts: { own.contains(islands[$0]) }) {
                applyTexel(m, i % w, i / w, opacity: weight, stencilPos: nil)
            }
            return true
        }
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
        if isSmooth(m) {
            stampID += 2
            cover(kind, a, b, filled: filled, clip: SIMD2(doc.materials[m].width, doc.materials[m].height))
                .forEach { applyTexel(m, $0, $1, opacity: $2, stencilPos: nil) }
            return
        }
        drawShape(kind, a, b, filled: filled,
                  stroke: { stampShapePoint(m, $0, size) },
                  fill: { applyTexel(m, $0, $1, opacity: 1, stencilPos: nil) })
    }

    /// The same shape as `drawShape`, with smooth edges.
    private func cover(_ kind: ShapeKind, _ a: SIMD2<Int>, _ b: SIMD2<Int>, filled: Bool, clip: SIMD2<Int>?) -> ShapeCover {
        let from = SIMD2(Float(a.x), Float(a.y)), to = SIMD2(Float(b.x), Float(b.y))
        let corner = Float(doc.cornerRadius)
        if filled, kind != .line {
            let low = simd_min(from, to), high = simd_max(from, to) + 1
            return ShapeCover(inside: ShapeCover.corners(kind, middle: (low + high) / 2, half: (high - low) / 2, sides: doc.polygonSides,
                                                         corner: corner), clip: clip)
        }
        // Brushes of an even size have their middle between two texels.
        let shift: Float = doc.brushSize % 2 == 0 ? 1 : 0.5
        let middle = (from + to) / 2 + shift
        let path = kind == .line ? [from + shift, to + shift]
            : ShapeCover.corners(kind, middle: middle, half: simd_abs(to - from) / 2, sides: doc.polygonSides, corner: corner)
        return ShapeCover(path: path, closed: kind != .line, edge: brushEdge(radius: Float(doc.brushSize) / 2),
                          round: doc.brushShape == .round, clip: clip)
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
                        p = frame.source(p, mirrorSets[k])
                        n = frame.sourceDirection(n, mirrorSets[k])
                    }
                    guard simd_length_squared(n) == 0 || simd_dot(n, view.ray(to: p)) < 0,
                          let place = plane.place(p, view), sees(p, pm.texelWorldSize * 3) else { continue }
                    spots.append(ShapeSheet.Spot(material: Int32(mi), index: Int32(i), place: place))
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
        stampID += 2
        let smooth = smoothHere.contains(true) ? cover(kind, a, b, filled: filled, clip: nil) : nil
        for s in sheet.spots {
            if let smooth, smoothHere[Int(s.material)] {
                let w = doc.materials[Int(s.material)].width, weight = smooth.value(at: s.place)
                if weight > 0.002 { applyTexel(Int(s.material), Int(s.index) % w, Int(s.index) / w, opacity: weight, stencilPos: nil) }
                continue
            }
            let x = Int(s.place.x.rounded(.down)) - low.x, y = Int(s.place.y.rounded(.down)) - low.y
            guard x >= 0, y >= 0, x < wide, y < high, marked[y * wide + x] else { continue }
            let w = doc.materials[Int(s.material)].width
            applyTexel(Int(s.material), Int(s.index) % w, Int(s.index) / w, opacity: 1, stencilPos: nil)
        }
        // Past the first face, texels can be larger than the sheet's and slip between its points.
        // Paint the ones the outline runs over too, so it has no gaps.
        for p in path {
            let middle = SIMD2(Float(p.x) + 0.5, Float(p.y) + 0.5)
            guard let hit = pick(sheet.plane.point(middle)), doc.materials.indices.contains(hit.material) else { continue }
            // A smooth edge needs no help, unless the texels here are a lot larger.
            if smoothHere[hit.material], doc.positionMap(for: hit.material).texelWorldSize < 1.5 * doc.positionMap(for: sheet.material).texelWorldSize { continue }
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
        for (m, tiles) in strokeTiles.enumerated() {
            tiles.forEach { tile in
                for (t, target) in strokeTargets[m].enumerated() where !tile.before[t].isEmpty {
                    tile.putBack(t, target.image)
                    markChanged(m, target)
                }
                tile.texels = [StrokeTiles.Texel](repeating: StrokeTiles.Texel(), count: tile.texels.count)
            }
        }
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

    /// `stencilPos` is where the stroke itself was; `place` is where this texel is, on a copy too.
    private func applyTexel(_ m: Int, _ x: Int, _ y: Int, opacity: Float, stencilPos: SIMD3<Float>?,
                            place spot: SIMD3<Float>? = nil) {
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
        var opacity = dither.usesFullOpacity ? 1 : opacity, most = ceiling
        let smooth = smoothHere[m]
        if m == limited, let limit, limit.fade != nil {
            let weight = limit.weight(x, y)
            if smooth {
                opacity *= weight
                most *= weight
            } else if weight < 0.5 { return }
        }

        // Stencil: texels outside the image (or on transparent pixels) get nothing.
        var stencilColor: SIMD4<UInt8>?
        if let project = stencilProject, ink.tool != .eraser {
            guard let p = stencilPos, let s = project(p, smooth) else { return }
            stencilColor = s
            opacity *= Float(s.w) / 255
            most *= Float(s.w) / 255
        }

        let texelKey = (m << 44) | (y << 22) | x

        if ink.tool == .shade {
            if let s = stencilColor, s.w == 0 { return }
            shadeTexel(m, x, y, key: texelKey)
            return
        }

        if ink.tool == .smudge || ink.tool == .blur {
            gathered.append(Gathered(m: m, x: x, y: y, opacity: opacity * ink.strength, place: spot, move: moved))
            return
        }
        let cloning = ink.tool == .clone
        var source = 0
        if cloning {
            guard let found = cloneKey(m, x, y, key: texelKey, stencilPos) else { return }
            source = found
        }

        // Effective opacity for this texel (shared by every channel the brush writes).
        var amount = opacity
        let opacityMode = smooth || (ink.buildsUp && !recordingShape)
        var tile: StrokeTiles.Tile?
        let slot = StrokeTiles.slot(x, y)
        if opacityMode {
            let block = strokeTiles[m].tile(x, y, targets: strokeTargets[m].count)
            var s = block.texels[slot]
            if ink.flow < 1 {
                let weight = min(1, opacity / max(most, 0.001))  // each stamp adds a part of what's missing
                s.committed = max(s.committed, s.committed + ink.flow * weight * (most - s.committed))
                amount = s.committed
            } else {
                if s.lastStamp >= stampID - 1 {
                    s.pass = max(s.pass, opacity)                // still on this texel
                } else {
                    s.committed += s.pass * (1 - s.committed)    // came back: new pass
                    s.pass = opacity
                }
                s.lastStamp = stampID
                amount = s.committed + s.pass * (1 - s.committed)
            }
            // A change too small to see waits for more.
            let waits = (smooth || ink.flow < 1) && amount < 1 && amount > s.written && amount - s.written < 0.0015
            let same = (s.written == amount || waits) && stencilColor == nil
            if !same { s.written = amount }
            block.texels[slot] = s
            if same { return }
            if !cloning { tile = block }
        }

        for (t, target) in strokeTargets[m].enumerated() {
            let image = target.image
            guard image.contains(x, y) else { continue }
            let current = image.get(x, y)
            if target.lockAlpha && (current.w == 0 || ink.tool == .eraser) { continue }
            if !cloning, tile == nil { doc.undo.willModify(image: image, x: x, y: y) }

            var base = current
            if let tile {
                if tile.before[t].isEmpty {
                    doc.undo.willModify(image: image, x: x, y: y)
                    tile.remember(t, image)
                }
                base = tile.before[t][slot]
            } else if recordingShape || cloning {
                let origKey = texelKey | (t << 58)
                if let o = strokeOriginals[origKey] { base = o } else { strokeOriginals[origKey] = current }
                if recordingShape { base = current }
            }

            var src = target.color
            var amount = amount
            if cloning {
                guard let pixel = clonedPixel(source, for: target) else { continue }
                src = pixel
                if !target.isMask { amount *= Float(pixel.w) / 255 }
                if amount <= 0 { continue }
            } else if let s = stencilColor, ink.stencilColors, target.channel == .baseColor {
                src = SIMD4(s.x, s.y, s.z, 255)
            } else if let s = stencilColor, target.channel == .normal, let ways = stencilWays {
                src = stencilNormal(s, ways, m, place)
            }

            if cloning { doc.undo.willModify(image: image, x: x, y: y) }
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

    /// The stencil's normal, turned to how the texture lies at a texel.
    private func stencilNormal(_ s: SIMD4<UInt8>, _ ways: (right: SIMD3<Float>, down: SIMD3<Float>), _ m: Int, _ texel: Int) -> SIMD4<UInt8> {
        guard let frame = doc.positionMap(for: m).frame(texel) else { return NormalMath.flat }
        var ways = ways
        if let copying {
            ways = (copying.frame.direction(ways.right, copying.copy), copying.frame.direction(ways.down, copying.copy))
        }
        let green = ink.greenUp ? NormalMath.flippedGreen(s.y) : s.y
        return NormalMath.pixel(frame.laid(NormalMath.vector(SIMD4(s.x, green, s.z, 255)), right: ways.right, down: ways.down))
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

    // MARK: Clone, smudge and blur

    /// A spot on the model and the texel that shows it.
    private struct Spot { var material: Int, index: Int, position: SIMD3<Float>, normal: SIMD3<Float> }

    /// The texel nearest to a place. With `facing`, how far it lies above or below the surface hardly
    /// counts, up to `slack`, so a flat place can stand for a curved one.
    private func nearestSpot(to goal: SIMD3<Float>, facing: SIMD3<Float> = .zero, slack: Float = 0, only: Int? = nil) -> Spot? {
        var best: Spot?
        var nearest = Float.greatestFiniteMagnitude
        let flat = simd_length_squared(facing) > 0
        for mi in doc.materials.indices where only == nil || only == mi {
            if strokeTargets.indices.contains(mi), strokeTargets[mi].isEmpty { continue }
            let pm = doc.paintMap(for: mi)
            let reach = 1.5 * pm.texelWorldSize
            pm.forEachPlace(near: goal, radius: reach + slack) { i, p, n in
                guard pm.drawn[i] else { return }
                let d = p - goal
                var cost = simd_length_squared(d)
                if flat {
                    let above = simd_dot(d, facing)
                    guard abs(above) <= reach + slack, simd_length_squared(n) == 0 || simd_dot(n, facing) > 0 else { return }
                    cost -= above * above * 0.95
                    guard cost - above * above * 0.05 <= reach * reach else { return }
                } else if cost > reach * reach { return }
                if cost < nearest {
                    nearest = cost
                    best = Spot(material: mi, index: i, position: p, normal: n)
                }
            }
        }
        return best
    }

    private static func key(_ m: Int, _ x: Int, _ y: Int) -> Int { (m << 44) | (y << 22) | x }

    private func beginRetouch(material m: Int, at texel: SIMD2<Float>) {
        guard previewSink == nil, ink.tool.retouches, doc.materials.indices.contains(m) else { return }
        let t = SIMD2(Int(texel.x.rounded(.down)), Int(texel.y.rounded(.down)))
        slid = lastTexel.map { t &- $0 } ?? .zero
        if lastTexel == nil || slid != .zero { lastTexel = t }
        guard ink.tool == .clone, let source = doc.cloneSource else { return }
        cloningTexture = true
        if cloneStart?.material != m { startClone(material: m, texel: t, at: nil) }
        if let start = cloneStart {
            cloneNow = CloneSource(material: source.material, texel: t &- start.texel &+ source.texel)
        }
    }

    /// Gives the middle of the texel that was hit, which is what clones line up by.
    private func beginRetouch(_ hit: PickHit, x: Int, y: Int, size: Int) -> SIMD3<Float> {
        guard previewSink == nil, ink.tool.retouches else { return hit.position }
        let pm = doc.positionMap(for: hit.material), i = y * pm.width + x, unit = pm.texelWorldSize
        moved = lastSpot.map { hit.position - $0 } ?? .zero
        // The stroke went on somewhere else.
        if simd_length(moved) > unit * Self.retouchStep(size) * 8 { moved = .zero }
        lastSpot = hit.position
        var spot = hit.position
        if pm.drawn.indices.contains(i), pm.drawn[i], simd_distance(pm.positions[i], spot) < 2 * unit { spot = pm.positions[i] }
        guard ink.tool == .clone, doc.cloneSource != nil else { return spot }
        cloningTexture = false
        if cloneStart == nil || (cloneStart?.surface == nil && cloneStart?.material != hit.material) {
            startClone(material: hit.material, texel: SIMD2(x, y), at: spot)
        }
        if let k = findSource(hit.material, x, y, spot) {
            cloneNow = CloneSource(material: k >> 44, texel: SIMD2(k & 0x3FFFFF, (k >> 22) & 0x3FFFFF))
            if let m = cloneNow?.material, let t = cloneNow?.texel {
                let map = doc.positionMap(for: m), j = t.y * map.width + t.x
                if map.covered.indices.contains(j), map.covered[j] { cloneNow?.position = map.positions[j] }
            }
        }
        return spot
    }

    private func startClone(material m: Int, texel t: SIMD2<Int>, at place: SIMD3<Float>?) {
        guard let source = doc.cloneSource, doc.materials.indices.contains(source.material) else { return }
        func spot(_ m: Int, _ t: SIMD2<Int>, _ near: SIMD3<Float>?) -> (SIMD3<Float>, SIMD3<Float>)? {
            let pm = doc.positionMap(for: m)
            guard t.x >= 0, t.y >= 0, t.x < pm.width, t.y < pm.height else { return nil }
            let i = t.y * pm.width + t.x
            if pm.covered[i], near.map({ simd_distance($0, pm.positions[i]) < 2 * pm.texelWorldSize }) ?? true {
                return (pm.positions[i], pm.normals[i])
            }
            return near.map { ($0, nearestSpot(to: $0, only: m)?.normal ?? .zero) }
        }
        var start = CloneStart(material: m, texel: t)
        if let here = spot(m, t, place), let there = spot(source.material, source.texel, source.position) {
            start.surface = (here.0, there.0, there.1, CloneStart.turn(from: here.1, to: there.1))
        }
        cloneStart = start
    }

    private func cloneKey(_ m: Int, _ x: Int, _ y: Int, key: Int, _ place: SIMD3<Float>?) -> Int? {
        if let known = cloned[key] { return known < 0 ? nil : known }
        let found = findSource(m, x, y, place)
        cloned[key] = found ?? -1
        return found
    }

    private func findSource(_ m: Int, _ x: Int, _ y: Int, _ place: SIMD3<Float>?) -> Int? {
        guard let start = cloneStart, let source = doc.cloneSource, doc.materials.indices.contains(source.material) else { return nil }
        if !cloningTexture, let surface = start.surface {
            guard let place else { return nil }
            let away = surface.turn.act(place - surface.here)
            let unit = doc.positionMap(for: source.material).texelWorldSize
            guard let spot = nearestSpot(to: surface.source + away, facing: surface.facing,
                                         slack: min(0.35 * simd_length(away), 12 * unit)) else { return nil }
            let w = doc.materials[spot.material].width
            return Self.key(spot.material, spot.index % w, spot.index / w)
        }
        var at = SIMD2(x, y)
        if let place {
            // A mirrored copy takes what the stroke itself takes there.
            guard let spot = nearestSpot(to: place, only: start.material) else { return nil }
            let w = doc.materials[spot.material].width
            at = SIMD2(spot.index % w, spot.index / w)
        } else if m != start.material { return nil }
        let q = at &- start.texel &+ source.texel
        let size = doc.materials[source.material]
        guard q.x >= 0, q.y >= 0, q.x < size.width, q.y < size.height else { return nil }
        return Self.key(source.material, q.x, q.y)
    }

    /// The pixel a clone takes, as it was before the stroke.
    private func clonedPixel(_ source: Int, for target: PaintTarget) -> SIMD4<UInt8>? {
        let m = source >> 44, x = source & 0x3FFFFF, y = (source >> 22) & 0x3FFFFF
        guard strokeTargets.indices.contains(m),
              let t = strokeTargets[m].firstIndex(where: { $0.channel == target.channel && $0.isMask == target.isMask }),
              strokeTargets[m][t].image.contains(x, y) else { return nil }
        return strokeOriginals[source | (t << 58)] ?? strokeTargets[m][t].image.get(x, y)
    }

    /// Works out a whole stamp of smudge or blur, then paints it.
    private func finishRetouch() {
        guard !gathered.isEmpty else { return }
        defer { gathered.removeAll(keepingCapacity: true) }
        var changes: [(m: Int, t: Int, x: Int, y: Int, pixel: SIMD4<UInt8>)] = []
        for g in gathered {
            let from = ink.tool == .blur ? around(g) : dragged(g)
            guard !from.isEmpty else { continue }
            for (t, target) in strokeTargets[g.m].enumerated() where target.image.contains(g.x, g.y) {
                let current = target.image.get(g.x, g.y)
                if target.lockAlpha && current.w == 0 { continue }
                let pixels = from.compactMap { p -> SIMD4<UInt8>? in
                    guard p.m != g.m else { return target.image.get(p.x, p.y) }
                    return strokeTargets[p.m].first { $0.channel == target.channel && $0.isMask == target.isMask }?.image.get(p.x, p.y)
                }
                guard !pixels.isEmpty else { continue }
                var result = Retouch.mix(current, pixels.count == 1 ? pixels[0] : Retouch.average(pixels),
                                         min(1, g.opacity), keepAlpha: target.lockAlpha)
                if let palette = ink.palette, target.channel == .baseColor, result.w > 0 {
                    let near = palette.nearest(to: RGB8(result))
                    result = SIMD4(near.r, near.g, near.b, result.w)
                }
                if result != current { changes.append((g.m, t, g.x, g.y, result)) }
            }
        }
        for c in changes {
            let target = strokeTargets[c.m][c.t]
            doc.undo.willModify(image: target.image, x: c.x, y: c.y)
            target.image.set(c.x, c.y, c.pixel)
            target.image.markDirty(c.x, c.y)
            markChanged(c.m, target)
        }
    }

    /// The texel and its neighbors on the same island.
    private func around(_ g: Gathered) -> [(m: Int, x: Int, y: Int)] {
        let pm = doc.positionMap(for: g.m), island = pm.islands[g.y * pm.width + g.x]
        var out: [(m: Int, x: Int, y: Int)] = []
        for y in max(0, g.y - 1)...min(pm.height - 1, g.y + 1) {
            for x in max(0, g.x - 1)...min(pm.width - 1, g.x + 1) where pm.islands[y * pm.width + x] == island {
                out.append((g.m, x, y))
            }
        }
        return out
    }

    /// The texel the brush brings here from where it was a moment ago.
    private func dragged(_ g: Gathered) -> [(m: Int, x: Int, y: Int)] {
        let pm = doc.positionMap(for: g.m), i = g.y * pm.width + g.x
        guard let place = g.place else {
            let q = SIMD2(g.x, g.y) &- slid
            guard slid != .zero, q.x >= 0, q.y >= 0, q.x < pm.width, q.y < pm.height,
                  pm.islands[q.y * pm.width + q.x] == pm.islands[i] else { return [] }
            return [(g.m, q.x, q.y)]
        }
        guard g.move != .zero,
              let spot = nearestSpot(to: place - g.move, facing: pm.normals[i], slack: simd_length(g.move) * 0.5) else { return [] }
        let w = doc.materials[spot.material].width
        return [(spot.material, spot.index % w, spot.index / w)]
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
