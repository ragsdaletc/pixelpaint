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

    /// What the stroke has done so far in each material: how strongly each texel was painted, and what was there before.
    /// While the brush stays on a texel, its opacity rises to the strongest pressure seen
    /// (no runaway build-up from the many stamps per pass). When the brush leaves and comes
    /// back, that's a new pass, which adds on top of the earlier ones.
    private var canvases: [StrokeCanvas] = []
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
    /// Each material's paint targets for this stroke: one per brush channel, or the mask.
    private(set) var strokeTargets: [[PaintTarget]] = []
    /// The gradient being dragged out, if any.
    var gradient: GradientFill?
    /// Painting on this material stays inside the picked pixels.
    private var limited = -1
    private var limit: PixelArea?
    /// The same for the cores that paint.
    private var strokeLimit: StrokeLimit?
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

    /// Shading brush: the palette ramp and direction for this stroke.
    private var shadeRamp: [RGB8] = []
    private var shadeDirection: ShadeDirection = .lighten

    /// Everywhere else this stroke appears: across the mirrors, and around the axis it's repeated on.
    private var mirrorSets: [PaintCopy] = []

    // Clone, smudge and blur.
    /// Set by the first stroke after the source is picked.
    var cloneStart: CloneStart?
    /// Where the clone brush is copying from at this moment.
    private(set) var cloneNow: CloneSource?
    private var cloningTexture = false
    /// What smudge and blur will work on, by block.
    private var gathered: [(material: Int, block: Int, texels: [GatheredTexel])] = []
    private var lastSpot: SIMD3<Float>?
    private var lastTexel: SIMD2<Int>?
    /// How far the brush moved since its last stamp, on the model and on the texture.
    private var moved = SIMD3<Float>.zero
    private var slid = SIMD2<Int>.zero
    /// The last footprint, which mostly stays the same.
    private var footprint: (size: Int, rotation: Float, round: Bool, top: Int, rows: [Range<Int>])?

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
        canvases = doc.materials.map { StrokeCanvas(width: $0.width, height: $0.height) }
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
        (lastSpot, lastTexel) = (nil, nil)
        if !doc.cloneAligned { cloneStart = nil }
        recordingShape = false
        takeLimit()
        strokeLimit = limit.map(StrokeLimit.init)
        (paintedInside, keptOut) = (false, false)
        let brush = doc.brush
        let erasing = doc.tool == .eraser
        let shading = doc.tool == .shade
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
        for (m, canvas) in canvases.enumerated() {
            for (t, target) in strokeTargets[m].enumerated() {
                var changed = Set<Int>()
                for case let block? in canvas.blocks where block.changed >> UInt64(t * 4) & 15 != 0 { changed.insert(block.index) }
                guard !changed.isEmpty else { continue }
                target.image.dropBlank(changed)
                target.image.own()
                target.image.store.trim()
            }
        }
        canvases = canvases.map { StrokeCanvas(width: $0.width, height: $0.height) }
        strokeLimit = nil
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
        guard let (p, n) = pm.spot(idx) else { return }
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
            let showing = previewSink != nil, across = (material.width + 63) / 64
            let blocks = (y0 >> 6...y1 >> 6).flatMap { by in (x0 >> 6...x1 >> 6).map { by * across + $0 } }
            paint(m, blocks, texels: (x1 - x0 + 1) * (y1 - y0 + 1)) { brush in
                for y in brush.rows.clamped(to: y0..<y1 + 1) {
                    for x in brush.columns.clamped(to: x0..<x1 + 1) where !brush.isSettled(x, y) {
                        let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - center
                        var weight = edge.fade(round ? BrushEdge.distance(p, back) : BrushEdge.side(turned(p), turnedBack))
                        guard weight > 0 else { continue }
                        if showing, weight < 0.5 { continue }
                        if let tip { weight *= tip.sample(turned(p) / radius, level) }
                        if weight > 0.002 { brush.apply(x, y, opacity * weight) }
                    }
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
        guard let material = doc.materials[safe: m] else { return }
        let half = Float(size) / 2
        func corner(_ p: SIMD2<Float>) -> SIMD2<Int> {
            SIMD2(Int((p.x - half + 0.5).rounded(.down)), Int((p.y - half + 0.5).rounded(.down)))
        }
        let rows = Footprint.rows(size: size, rotation: 0, round: true).rows
        let end = corner(texel), corners = passed.map(corner)
        let low = corners.reduce(end.y) { min($0, $1.y) }, high = corners.reduce(end.y) { max($0, $1.y) } + rows.count
        var out = TexelRows(lines: (low..<high).clamped(to: 0..<material.height), columns: 0..<material.width)
        var last = end
        for at in corners {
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
                if row.lowerBound < from { out.add(at.y + j, at.x + row.lowerBound..<at.x + from) }
                if to < row.upperBound { out.add(at.y + j, at.x + to..<at.x + row.upperBound) }
            }
        }
        paintRows(m, out, opacity: opacity)
    }

    private func footprintRows(_ size: Int) -> (top: Int, rows: [Range<Int>]) {
        let round = doc.brushShape == .round
        if let f = footprint, f.size == size, f.rotation == brushRotation, f.round == round { return (f.top, f.rows) }
        let made = Footprint.rows(size: size, rotation: brushRotation, round: round)
        footprint = (size, brushRotation, round, made.top, made.rows)
        return made
    }

    private func stampSquare(material m: Int, at texel: SIMD2<Float>, size: Int, opacity: Float) {
        let half = Float(size) / 2
        let ox = Int((texel.x - half + 0.5).rounded(.down))
        let oy = Int((texel.y - half + 0.5).rounded(.down))
        let c = cos(brushRotation), s = sin(brushRotation)
        let alpha = tip
        guard alpha != nil, !mirrorSets.isEmpty, m < doc.materials.count else {
            guard let material = doc.materials[safe: m] else { return }
            let (top, rows) = footprintRows(size), first = oy + top
            var out = TexelRows(lines: (first..<first + rows.count).clamped(to: 0..<material.height), columns: 0..<material.width)
            for (j, row) in rows.enumerated() where !row.isEmpty { out.add(first + j, ox + row.lowerBound..<ox + row.upperBound) }
            guard let alpha else { paintRows(m, out, opacity: opacity); return }
            paintRows(m, out, opacity: opacity) { px, py in
                let x = (Float(px - ox) + 0.5 - half) / half, y = (Float(py - oy) + 0.5 - half) / half
                return alpha.sample(c*x + s*y, c*y - s*x)
            }
            return
        }
        // With a tip, every texel is mirrored by itself.
        for o in Footprint.square(size: size, rotation: brushRotation, round: doc.brushShape == .round) {
            let x = (Float(o.x) + 0.5 - half) / half
            let y = (Float(o.y) + 0.5 - half) / half
            let weight = alpha?.sample(c*x + s*y, c*y - s*x) ?? 1
            guard weight > 0 else { continue }
            applyTexel(m, ox + o.x, oy + o.y, opacity: opacity * weight, stencilPos: nil)
            let point = SIMD2(Float(ox + o.x) + 0.5, Float(oy + o.y) + 0.5)
            mirrorUV(m, at: point, size: 1, opacity: opacity * weight)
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
            let pm = doc.paintMap(for: mi), width = pm.width
            /// Whether the surface at `p` faces the brush.
            func faces(_ p: SIMD3<Float>, _ n: SIMD3<Float>) -> Bool {
                guard simd_length_squared(n) > 0 else { return true }
                if let cam = camera { return simd_dot(n, cam.eye - p) > 0 }
                if let ref = normal { return simd_dot(n, ref) >= 0.3 }
                return true
            }
            if nearestOnly {
                pm.forEachPlace(near: center + back / 2, radius: searchRadius + backSquared.squareRoot() / 2) { idx, p, n in
                    let d2 = simd_length_squared(fromLine(p - center))
                    guard d2 <= searchRadius * searchRadius, faces(p, n) else { return }
                    if let b = best {
                        if d2 > b.d { return }
                        if d2 == b.d, b.mi != mi || !pm.comes(p, idx, before: b.p, b.idx) { return }
                    }
                    best = (mi, idx, d2, p)
                }
                continue
            }
            // Large brushes pass the same texels again and again. Where that changes nothing, they needn't be found.
            let large = radius > 2 * pm.texelWorldSize, middle = center + back / 2
            if isSmooth(mi) {
                let unit = max(pm.texelWorldSize, 1e-9), edge = brushEdge(radius: radius / unit), flat = camera != nil && !round
                let wide = smoothTip, level = wide?.level(2 * radius / unit) ?? 0, showing = previewSink != nil
                let reach = edge.outer * unit * (flat ? 1.7321 : 1) + backSquared.squareRoot() / 2
                let hit = paint(mi, pm.blocks(near: middle, radius: reach), texels: Self.estimate(reach, unit)) { brush in
                    pm.forEachPlace(inBlock: brush.index, near: middle, radius: reach, skip: { x, y in
                        guard large, brush.isSettled(x, y) else { return false }
                        brush.near = true
                        return true
                    }) { idx, p, n in
                        let d = p - center
                        var weight: Float
                        if flat, let cam = camera {
                            if abs(simd_dot(d, cam.forward)) > radius + unit + deep { return }
                            weight = edge.fade(BrushEdge.side(SIMD2(simd_dot(d, right), simd_dot(d, up)), flatBack) / unit)
                        } else {
                            weight = edge.fade(simd_length(fromLine(d)) / unit)
                        }
                        guard weight > 0, faces(p, n) else { return }
                        if showing, weight < 0.5 { return }
                        if let wide, let cam = camera {
                            let dx = simd_dot(d, cam.right) / radius, dy = -simd_dot(d, cam.up) / radius
                            weight *= wide.sample(SIMD2(dx * cosR - dy * sinR, dy * cosR + dx * sinR), level)
                        }
                        brush.near = true
                        guard weight > 0.002 else { return }
                        let sp = mirror.map { $0.frame.source(p, $0.copy) } ?? p
                        brush.apply(idx % width, idx / width, opacity * weight, spot: sp, place: p)
                    }
                }
                if hit { painted = true }
                continue
            }
            let reach = searchRadius + backSquared.squareRoot() / 2
            let hit = paint(mi, pm.blocks(near: middle, radius: reach), texels: Self.estimate(reach, pm.texelWorldSize)) { brush in
                pm.forEachPlace(inBlock: brush.index, near: middle, radius: reach, skip: { x, y in
                    guard large, brush.isSettled(x, y) else { return false }
                    brush.near = true
                    return true
                }) { idx, p, n in
                    let d = fromLine(p - center)
                    if let cam = camera, !round {
                        if abs(simd_dot(d, right)) > radius || abs(simd_dot(d, up)) > radius
                            || abs(simd_dot(d, cam.forward)) > radius { return }
                    } else if simd_length_squared(d) > searchRadius * searchRadius {
                        return
                    }
                    guard faces(p, n) else { return }
                    let sp = mirror.map { $0.frame.source(p, $0.copy) } ?? p
                    var weight: Float = 1
                    if let alpha, let cam = camera, radius > 0 {
                        let dx = simd_dot(d, cam.right) / radius
                        let dy = -simd_dot(d, cam.up) / radius
                        weight = alpha.sample(dx*cosR - dy*sinR, dy*cosR + dx*sinR)
                    }
                    if weight > 0 {
                        brush.near = true
                        brush.apply(idx % width, idx / width, opacity * weight, spot: sp, place: p)
                    }
                }
            }
            if hit { painted = true }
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

    /// About how many texels a ball touches.
    private static func estimate(_ radius: Float, _ unit: Float) -> Int {
        let r = min(8192, radius / max(unit, 1e-9))
        return Int(3.2 * r * r)
    }

    /// Paints texels at full strength, sampling the stencil at each one's world point.
    func project(material m: Int, _ texels: [(index: Int32, place: SIMD3<Float>)]) {
        ink.flow = 1
        stampID += 2
        paintTexels(m, texels.count, { Int(texels[$0].index) }) { brush, k, x, y in
            // Every spot that shows a texel counts as a pass of its own.
            brush.nextPass()
            brush.apply(x, y, 1, spot: texels[k].place)
        }
        stampID += 2 * (texels.count + 1)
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
        guard let here = source.spot(i) else { return [] }
        let p = hit?.position ?? here.position, n = here.normal
        let frame = doc.mirrorFrame(hit?.objectIndex ?? Int(source.owners[i]))
        return mirrorSets.compactMap { axes in
            let goal = frame.point(p, axes), facing = frame.direction(n, axes)
            var best: (material: Int, index: Int, distance: Float, place: SIMD3<Float>)?
            for mi in doc.materials.indices {
                let pm = doc.paintMap(for: mi)
                let radius = 3 * max(source.texelWorldSize, pm.texelWorldSize)
                pm.forEachPlace(near: goal, radius: radius) { j, place, normal in
                    let d = simd_length_squared(place - goal)
                    guard d <= radius * radius, d <= best?.distance ?? .greatestFiniteMagnitude,
                          simd_dot(normal, facing) >= 0.3 || simd_length_squared(n) == 0 else { return }
                    if let b = best, d == b.distance, b.material != mi || !pm.comes(place, j, before: b.place, b.index) { return }
                    best = (mi, j, d, place)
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
        let id = pm.island(y * pm.width + x)
        guard id >= 0 else { return [] }
        return (0..<pm.width * pm.height).filter { pm.island($0) == id }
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
            let map = doc.positionMap(for: m)
            var own = Set<Int32>()
            for i in list where map.isCovered(i) { own.insert(map.island(i)) }
            if own.isEmpty { own = [-1] }
            let spread = SoftEdge.spread(list, width: w, height: doc.materials[m].height, soft: soft, counts: { own.contains(map.island($0)) })
            paintTexels(m, spread.count, { spread[$0].texel }) { brush, k, x, y in brush.apply(x, y, spread[k].weight) }
            return true
        }
        paintTexels(m, list.count, { list[$0] }) { brush, _, x, y in brush.apply(x, y, 1) }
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
            let size = SIMD2(doc.materials[m].width, doc.materials[m].height), across = (size.x + 63) / 64
            let shape = cover(kind, a, b, filled: filled, clip: size)
            guard shape.width > 0, shape.height > 0 else { return }
            let columns = shape.low.x >> 6...(shape.low.x + shape.width - 1) >> 6
            let blocks = (shape.low.y >> 6...(shape.low.y + shape.height - 1) >> 6).flatMap { by in columns.map { by * across + $0 } }
            paint(m, blocks, texels: shape.width * shape.height) { brush in
                shape.forEach(brush.columns, brush.rows) { brush.apply($0, $1, $2) }
            }
            return
        }
        guard let material = doc.materials[safe: m] else { return }
        var inside = TexelRows(lines: 0..<material.height, columns: 0..<material.width)
        let half = Float(size) / 2, whole = tip == nil, (top, rows) = footprintRows(size)
        drawShape(kind, a, b, filled: filled, stroke: { p in
            guard whole else { stampShapePoint(m, p, size); return }
            // Stamps in full strength only have to be made once where they overlap.
            let x = Int((Float(p.x) + 1 - half).rounded(.down)), y = Int((Float(p.y) + 1 - half).rounded(.down)) + top
            for (j, row) in rows.enumerated() where !row.isEmpty { inside.add(y + j, x + row.lowerBound..<x + row.upperBound) }
        }, fill: { inside.add($0, $1) })
        stampID += 2
        paintRows(m, inside, opacity: 1)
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

    /// Calls `stroke` for every point the brush draws along the outline, or `fill` for every row inside.
    private func drawShape(_ kind: ShapeKind, _ a: SIMD2<Int>, _ b: SIMD2<Int>, filled: Bool,
                           stroke: (SIMD2<Int>) -> Void, fill: (Int, Range<Int>) -> Void) {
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
            for (y,span) in spans { fill(y, span.lowerBound..<span.upperBound + 1) }
        case .rect:
            let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
            if filled {
                for y in y0...y1 { fill(y, x0..<x1 + 1) }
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
            let mirrors = mirrorSets, frames = mirrors.isEmpty ? [] : doc.paintMesh.objects.indices.map(doc.mirrorFrame)
            let noObject = doc.mirrorFrame(-1)
            let found: [ShapeSheet.Spot] = pm.collect { i, position, normal, owner, out in
                // Each texel counts where it is, and again wherever a mirror puts it.
                for k in -1..<mirrors.count {
                    var p = position, n = normal
                    if k >= 0 {
                        let frame = frames.indices.contains(owner) ? frames[owner] : noObject
                        p = frame.source(p, mirrors[k])
                        n = frame.sourceDirection(n, mirrors[k])
                    }
                    guard simd_length_squared(n) == 0 || simd_dot(n, view.ray(to: p)) < 0,
                          let place = plane.place(p, view), sees(p, pm.texelWorldSize * 3) else { continue }
                    out.append(ShapeSheet.Spot(material: Int32(mi), index: Int32(i), place: place))
                }
            }
            spots += found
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
            let far = SIMD2<Float>(repeating: 4096), start = SIMD2<Float>(Float(sheet.start.x), Float(sheet.start.y))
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
        var marked = TexelRows(lines: low.y..<low.y + high, columns: low.x..<low.x + wide)
        let (top, rows) = footprintRows(size)
        var path = [SIMD2<Int>]()
        drawShape(kind, a, b, filled: filled, stroke: { p in
            path.append(p)
            let x = Int((Float(p.x) + 1 - half).rounded(.down)), y = Int((Float(p.y) + 1 - half).rounded(.down))
            for (j, row) in rows.enumerated() where !row.isEmpty { marked.add(y + top + j, x + row.lowerBound..<x + row.upperBound) }
        }, fill: { marked.add($0, $1) })
        stampID += 2
        let smooth = smoothHere.contains(true) ? cover(kind, a, b, filled: filled, clip: nil) : nil
        let spots = sheet.spots
        var from = 0
        while from < spots.count {
            // They come one material after the other.
            let mi = Int(spots[from].material)
            var to = from
            while to < spots.count, Int(spots[to].material) == mi { to += 1 }
            let first = from, smoothly = smoothHere[mi] ? smooth : nil
            paintTexels(mi, to - from, { Int(spots[first + $0].index) }) { brush, k, x, y in
                let place = spots[first + k].place
                if let smoothly {
                    let weight = smoothly.value(at: place)
                    if weight > 0.002 { brush.apply(x, y, weight) }
                } else if marked.contains(Int(place.x.rounded(.down)), Int(place.y.rounded(.down))) {
                    brush.apply(x, y, 1)
                }
            }
            from = to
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
        for (m, canvas) in canvases.enumerated() {
            let targets = strokeTargets[m]
            for target in targets { target.image.own() }
            for case let block? in canvas.blocks where block.changed != 0 {
                let bx = block.index % canvas.across, by = block.index / canvas.across
                let x = bx * BlockStore.side, y = by * BlockStore.side
                let box = PixelBox(x0: x, y0: y, x1: min(canvas.width, x + BlockStore.side) - 1, y1: min(canvas.height, y + BlockStore.side) - 1)
                for (t, target) in targets.enumerated() where block.changed >> UInt64(t * 4) & 15 != 0 {
                    let store = target.image.store
                    for q in 0..<4 where block.changed >> UInt64(t * 4 + q) & 1 != 0 {
                        block.before[t * 4 + q]?.paste(into: store, bx * 2 + (q & 1), by * 2 + (q >> 1))
                    }
                    target.image.changed(box.x0, box.y0, box.x1, box.y1, in: store)
                    doc.materials[m].painted(target.channel, box)
                }
                block.startOver()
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

    /// Paints one texel. `stencilPos` is where the stroke itself was; `place` is where this texel is, on a copy too.
    private func applyTexel(_ m: Int, _ x: Int, _ y: Int, opacity: Float, stencilPos: SIMD3<Float>?,
                            place spot: SIMD3<Float>? = nil) {
        guard let size = doc.materials[safe: m], x >= 0, y >= 0, x < size.width, y < size.height else { return }
        paint(m, [(y >> 6) * ((size.width + 63) / 64) + x >> 6], texels: 1) { $0.apply(x, y, opacity, spot: stencilPos, place: spot) }
    }

    private func paintRows(_ m: Int, _ rows: TexelRows, opacity: Float, weight: ((Int, Int) -> Float)? = nil) {
        guard rows.count > 0, let size = doc.materials[safe: m] else { return }
        paint(m, rows.blocks(across: (size.width + 63) / 64), texels: rows.count) { brush in
            for y in brush.rows.clamped(to: rows.lines) {
                for row in rows[y] {
                    let part = row.clamped(to: brush.columns)
                    guard let weight else {
                        for x in part { brush.apply(x, y, opacity) }
                        continue
                    }
                    for x in part {
                        let w = weight(x, y)
                        if w > 0 { brush.apply(x, y, opacity * w) }
                    }
                }
            }
        }
    }

    /// Paints a list of texels: `texel` gives the index of each, and `body` paints it.
    private func paintTexels(_ m: Int, _ count: Int, _ texel: (Int) -> Int, _ body: (BlockBrush, Int, Int, Int) -> Void) {
        guard count > 0, let size = doc.materials[safe: m] else { return }
        let w = size.width, h = size.height, across = (w + 63) / 64, all = across * ((h + 63) / 64)
        // Sorted by block. The ones in a block keep their order.
        var start = [Int](repeating: 0, count: all + 1)
        for k in 0..<count {
            let i = texel(k)
            if i >= 0, i < w * h { start[i / w / 64 * across + i % w / 64 + 1] += 1 }
        }
        for b in 0..<all { start[b + 1] += start[b] }
        var next = start, order = [Int32](repeating: 0, count: start[all])
        for k in 0..<count {
            let i = texel(k)
            guard i >= 0, i < w * h else { continue }
            let b = i / w / 64 * across + i % w / 64
            order[next[b]] = Int32(k)
            next[b] += 1
        }
        paint(m, (0..<all).filter { start[$0] < start[$0 + 1] }, texels: count) { brush in
            for place in start[brush.index]..<start[brush.index + 1] {
                let k = Int(order[place]), i = texel(k)
                body(brush, k, i % w, i / w)
            }
        }
    }

    /// What `find` paints in each of these blocks of a material. Several cores work on it at once, so `find` may only
    /// use the brush it's given and things that don't change. Returns whether any brush found something near.
    @discardableResult
    private func paint(_ m: Int, _ blocks: [Int], texels: Int, _ find: (BlockBrush) -> Void) -> Bool {
        guard !blocks.isEmpty, let material = doc.materials[safe: m] else { return false }
        var job = StrokeJob()
        job.material = m
        if let sink = previewSink {
            let inside = m == limited ? limit : nil
            job.sink = { m, x, y in
                if x >= 0, y >= 0, inside?.contains(x, y) != false { sink(m, x, y) }
            }
            let size = (across: (material.width + 63) / 64, width: material.width, height: material.height)
            var near = false
            for b in blocks {
                let brush = BlockBrush(index: b, canvas: size, job: job, state: nil, targets: [], stores: [])
                find(brush)
                if brush.near { near = true }
            }
            return near
        }
        guard m < strokeTargets.count, m < canvases.count, !strokeTargets[m].isEmpty else { return false }
        let targets = strokeTargets[m], canvas = canvases[m]
        job.tool = ink.tool
        job.dither = ink.dither
        job.buildsUp = ink.buildsUp
        job.smooth = smoothHere[m]
        job.recording = recordingShape
        job.stampID = Int32(truncatingIfNeeded: stampID)
        job.ceiling = ceiling
        job.flow = ink.flow
        job.strength = ink.strength
        job.limit = m == limited ? strokeLimit : nil
        job.palette = ink.palette
        job.moved = moved
        if ink.tool == .shade { (job.ramp, job.direction) = (shadeRamp, shadeDirection) }
        if ink.tool != .eraser, let project = stencilProject {
            job.stencil = project
            job.stencilColors = ink.stencilColors
            job.greenUp = ink.greenUp
            if let ways = stencilWays, targets.contains(where: { $0.channel == .normal }) {
                job.map = doc.positionMap(for: m)
                job.ways = ways
                if let c = copying { job.ways = (c.frame.direction(ways.right, c.copy), c.frame.direction(ways.down, c.copy)) }
            }
        }
        // From here on the blocks have to stay where they are.
        for target in targets { target.image.own() }
        let stores = targets.map(\.image.store)
        for store in stores { store.reserve(blocks.reduce(0) { store.block($1) == nil ? $0 + 1 : $0 }) }
        if ink.tool == .clone {
            job.finder = finder()
            job.clone = CloneReader(targets: strokeTargets, canvases: canvases, for: m)
        }
        let size = (across: canvas.across, width: canvas.width, height: canvas.height)
        let brushes = blocks.map {
            BlockBrush(index: $0, canvas: size, job: job, state: canvas.block($0, targets: targets.count), targets: targets, stores: stores)
        }
        func all(_ body: (BlockBrush) -> Void) {
            // Waking the other cores takes longer than painting a few texels.
            if brushes.count == 1 || (texels < 3000 && ink.tool != .clone) { brushes.forEach(body); return }
            DispatchQueue.concurrentPerform(iterations: brushes.count) { body(brushes[$0]) }
        }
        if ink.tool == .clone {
            // First where everything comes from, as the strokes may overlap what they copy.
            all { brush in
                brush.finding = true
                find(brush)
                brush.finding = false
            }
        }
        all(find)
        var near = false
        for brush in brushes {
            if brush.near { near = true }
            if brush.entered { paintedInside = true }
            if brush.keptOut { keptOut = true }
            if !brush.gathered.isEmpty { gathered.append((m, brush.index, brush.gathered)) }
        }
        noteChanges(m, brushes, stores)
        return near
    }

    /// Tells undo and the images what the brushes changed.
    private func noteChanges(_ m: Int, _ brushes: [BlockBrush], _ stores: [BlockStore]) {
        let targets = strokeTargets[m], canvas = canvases[m], material = doc.materials[m]
        var whole = [PixelBox?](repeating: nil, count: targets.count)
        for brush in brushes where brush.touched != 0 {
            let box = brush.box
            for t in targets.indices where brush.touched >> UInt32(t) & 1 != 0 {
                targets[t].image.changed(box.x0, box.y0, box.x1, box.y1, in: stores[t])
                whole[t] = box.union(whole[t])
            }
            guard let state = canvas.blocks[brush.index] else { continue }
            let new = state.changed & ~state.known
            guard new != 0 else { continue }
            state.known |= new
            for k in 0..<targets.count * 4 where new >> UInt64(k) & 1 != 0 {
                guard let tile = state.before[k] else { continue }
                doc.undo.remember(tile, of: targets[k / 4].image, tx: brush.index % canvas.across * 2 + (k & 1),
                                  ty: brush.index / canvas.across * 2 + (k >> 1 & 1))
            }
        }
        for (t, box) in whole.enumerated() { if let box { material.painted(targets[t].channel, box) } }
    }

    /// What a target's pixel becomes when `src` is put over `base`.
    static func mixed(_ target: PaintWay, base: SIMD4<UInt8>, src: SIMD4<UInt8>, amount: Float, erasing: Bool,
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

    // MARK: Clone, smudge and blur

    /// Finds places on the model. It keeps what it needs, so several cores can use it.
    private func finder() -> SpotFinder {
        let maps = doc.materials.indices.map { mi -> PositionMap? in
            strokeTargets.indices.contains(mi) && strokeTargets[mi].isEmpty ? nil : doc.paintMap(for: mi)
        }
        let source = doc.cloneSource.flatMap { doc.materials.indices.contains($0.material) ? $0 : nil }
        return SpotFinder(maps: maps, sizes: doc.materials.map { ($0.width, $0.height) },
                          unit: source.map { doc.positionMap(for: $0.material).texelWorldSize } ?? 0,
                          start: cloneStart, from: source, onTexture: cloningTexture)
    }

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
        if pm.drawn.indices.contains(i), pm.isDrawn(i), let middle = pm.spot(i)?.position, simd_distance(middle, spot) < 2 * unit { spot = middle }
        guard ink.tool == .clone, doc.cloneSource != nil else { return spot }
        cloningTexture = false
        if cloneStart == nil || (cloneStart?.surface == nil && cloneStart?.material != hit.material) {
            startClone(material: hit.material, texel: SIMD2(x, y), at: spot)
        }
        if let k = finder().source(hit.material, x, y, spot) {
            cloneNow = CloneSource(material: k >> 44, texel: SIMD2(k & 0x3FFFFF, (k >> 22) & 0x3FFFFF))
            if let m = cloneNow?.material, let t = cloneNow?.texel {
                let map = doc.positionMap(for: m), j = t.y * map.width + t.x
                if map.covered.indices.contains(j), let place = map.spot(j)?.position { cloneNow?.position = place }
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
            if let here = pm.spot(i), near.map({ simd_distance($0, here.position) < 2 * pm.texelWorldSize }) ?? true { return here }
            return near.map { ($0, finder().nearest(to: $0, only: m)?.normal ?? .zero) }
        }
        var start = CloneStart(material: m, texel: t)
        if let here = spot(m, t, place), let there = spot(source.material, source.texel, source.position) {
            start.surface = (here.0, there.0, there.1, CloneStart.turn(from: here.1, to: there.1))
        }
        cloneStart = start
    }

    /// Works out a whole stamp of smudge or blur, then paints it.
    private func finishRetouch() {
        guard !gathered.isEmpty else { return }
        let groups = gathered, finder = self.finder(), blurs = ink.tool == .blur, slid = self.slid, palette = ink.palette
        gathered.removeAll(keepingCapacity: true)
        struct Change { var t: Int, x: Int, y: Int, pixel: SIMD4<UInt8> }
        let targets = strokeTargets
        let maps = targets.indices.map { mi -> PositionMap? in targets[mi].isEmpty ? nil : doc.positionMap(for: mi) }
        func changes(_ m: Int, _ texels: [GatheredTexel]) -> [Change] {
            var out: [Change] = []
            guard let pm = maps[m] else { return out }
            for g in texels {
                let from = blurs ? Self.around(g, m, pm) : Self.dragged(g, m, pm, finder, slid)
                guard !from.isEmpty else { continue }
                for (t, target) in targets[m].enumerated() where target.image.contains(g.x, g.y) {
                    let current = target.image.get(g.x, g.y)
                    if target.lockAlpha && current.w == 0 { continue }
                    let pixels = from.compactMap { p -> SIMD4<UInt8>? in
                        guard p.m != m else { return target.image.get(p.x, p.y) }
                        return targets[p.m].first { $0.channel == target.channel && $0.isMask == target.isMask }?.image.get(p.x, p.y)
                    }
                    guard !pixels.isEmpty else { continue }
                    var result = Retouch.mix(current, pixels.count == 1 ? pixels[0] : Retouch.average(pixels),
                                             min(1, g.opacity), keepAlpha: target.lockAlpha)
                    if let palette, target.channel == .baseColor, result.w > 0 {
                        let near = palette.nearest(to: RGB8(result))
                        result = SIMD4(near.r, near.g, near.b, result.w)
                    }
                    if result != current { out.append(Change(t: t, x: g.x, y: g.y, pixel: result)) }
                }
            }
            return out
        }
        var found = [[Change]](repeating: [], count: groups.count)
        let texels = groups.reduce(0) { $0 + $1.texels.count }
        found.withUnsafeMutableBufferPointer { found in
            let out = found.baseAddress!
            if texels < 500 { for k in groups.indices { out[k] = changes(groups[k].material, groups[k].texels) } } else {
                DispatchQueue.concurrentPerform(iterations: groups.count) { k in out[k] = changes(groups[k].material, groups[k].texels) }
            }
        }
        for m in targets.indices {
            // A block can have several groups, one for each copy. The last one counts.
            var byBlock: [Int: [Int]] = [:]
            for k in groups.indices where groups[k].material == m && !found[k].isEmpty { byBlock[groups[k].block, default: []].append(k) }
            paint(m, byBlock.keys.sorted(), texels: texels) { brush in
                for k in byBlock[brush.index] ?? [] { for c in found[k] { brush.put(c.t, c.x, c.y, c.pixel) } }
            }
        }
    }

    /// The texel and its neighbors on the same island.
    private static func around(_ g: GatheredTexel, _ m: Int, _ pm: PositionMap) -> [(m: Int, x: Int, y: Int)] {
        let island = pm.island(g.y * pm.width + g.x)
        var out: [(m: Int, x: Int, y: Int)] = []
        for y in max(0, g.y - 1)...min(pm.height - 1, g.y + 1) {
            for x in max(0, g.x - 1)...min(pm.width - 1, g.x + 1) where pm.island(y * pm.width + x) == island {
                out.append((m, x, y))
            }
        }
        return out
    }

    /// The texel the brush brings here from where it was a moment ago.
    private static func dragged(_ g: GatheredTexel, _ m: Int, _ pm: PositionMap, _ finder: SpotFinder,
                                _ slid: SIMD2<Int>) -> [(m: Int, x: Int, y: Int)] {
        let i = g.y * pm.width + g.x
        guard let place = g.place else {
            let q = SIMD2(g.x, g.y) &- slid
            guard slid != .zero, q.x >= 0, q.y >= 0, q.x < pm.width, q.y < pm.height,
                  pm.island(q.y * pm.width + q.x) == pm.island(i) else { return [] }
            return [(m, q.x, q.y)]
        }
        guard g.move != .zero,
              let spot = finder.nearest(to: place - g.move, facing: pm.spot(i)?.normal ?? .zero, slack: simd_length(g.move) * 0.5) else { return [] }
        let w = finder.sizes[spot.material].width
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
