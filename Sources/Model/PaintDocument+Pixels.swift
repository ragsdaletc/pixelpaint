import Foundation
import simd

/// Picking pixels on a texture, and moving, copying and turning them.
extension PaintDocument {
    /// The texture painting is limited on, and to what.
    var paintLimit: (material: Int, area: PixelArea)? {
        guard let s = pixelSelection, let m = s.material, m.width == s.width, m.height == s.height,
              let i = materials.firstIndex(where: { $0 === m }) else { return nil }
        return (i, s.area)
    }

    /// The pixels picked on the texture that's showing.
    var selectedPixels: PixelArea? {
        guard let limit = paintLimit, limit.material == activeMaterial else { return nil }
        return limit.area
    }

    /// Changes what's picked, as an undo step of its own.
    func selectPixels(_ area: PixelArea?, _ op: SelectionOp = .replace, on material: Int) {
        guard let m = materials[safe: material] else { return }
        let old = paintLimit.flatMap { $0.material == material ? $0.area : nil }
        let next = PixelArea.combine(old, area, op, width: m.width, height: m.height)?
            .softened(m.smooth ? selectionSoftness : 0, width: m.width, height: m.height)
        guard next != nil || pixelSelection != nil, next != old else { return }
        undo.push(selection: pixelSelection)
        pixelSelection = next.map { PixelSelection(m, $0) }
        refreshUndoState(edited: false)
    }

    /// Gives the selection a softer or harder edge, also the one that's there.
    func setSelectionSoftness(_ soft: Int) {
        selectionSoftness = soft
        guard let limit = paintLimit, let m = materials[safe: limit.material], m.smooth else { return }
        let next = limit.area.softened(soft, width: m.width, height: m.height)
        guard next != limit.area else { return }
        undo.push(selection: pixelSelection)
        pixelSelection = PixelSelection(m, next)
        refreshUndoState(edited: false)
    }

    func deselectPixels() {
        guard pixelSelection != nil else { return }
        undo.push(selection: pixelSelection)
        pixelSelection = nil
        refreshUndoState(edited: false)
    }

    func selectAllPixels(invert: Bool = false) {
        guard let m = materials[safe: activeMaterial] else { return }
        selectPixels(PixelArea.inverted(invert ? selectedPixels : nil, width: m.width, height: m.height), on: activeMaterial)
    }

    /// Picks the pixels a color fill from here would paint.
    func selectColor(material: Int, x: Int, y: Int) {
        guard let m = materials[safe: material], x >= 0, y >= 0, x < m.width, y < m.height else { return }
        selectPixels(PixelArea(width: m.width, height: m.height, pixels: painter.fillRegion(material, x, y)),
                     pixelSelectionOp, on: material)
    }

    // MARK: Moving and turning

    /// Why the selected pixels can't be changed right now, or nil if they can.
    func pixelBlockReason() -> String? {
        if let reason = paintBlockReason(as: .eraser) { return reason }
        let m = activeMaterialObject
        if !m.editingMask, m.activeLayer?.lockAlpha == true {
            return "This layer's transparent pixels are locked, so its pixels can't be moved."
        }
        return nil
    }

    /// The active layer's pictures, or its mask while that's being painted.
    private func pixelTargets() -> [PaintTarget] {
        let m = activeMaterialObject
        guard let layer = m.activeLayer, !layer.isGroup else { return [] }
        func target(_ image: PixelImage, _ channel: Channel?) -> PaintTarget {
            PaintTarget(image: image, isMask: channel == nil, lockAlpha: false, channel: channel, color: .zero,
                        correction: channel == nil && layer.procedural != nil,
                        inverted: channel == nil && layer.procedural?.inverted == true)
        }
        if m.editingMask || layer.isFill || layer.isAdjustment || layer.isNodeLayer {
            return (layer.procedural?.corrections ?? layer.mask).map { [target($0, nil)] } ?? []
        }
        return Channel.allCases.compactMap { ch in
            layer.enabledChannels.contains(ch) ? layer.images[ch].map { target($0, ch) } : nil
        }
    }

    /// Runs one change to the pixels as one undo step, which also brings back what was picked.
    private func changePixels(_ change: () -> Void) {
        beginPixelMove()
        change()
        endPixelMove()
    }

    func beginPixelMove() {
        pixelsBefore = pixelSelection
        strokeBegan()
        undo.begin()
    }

    func endPixelMove() {
        undo.end(selection: pixelsBefore)
        pixelsBefore = nil
        strokeEnded()
        noteChange()
        requestRedraw()
    }

    private func liftedPixels() -> PixelLift? {
        guard let selection = pixelSelection, let area = selectedPixels else { return nil }
        let targets = pixelTargets()
        if let lift = pixelLift, lift.fits(selection, targets) { return lift }
        let lift = PixelLift(area: area, targets: targets, pixels: targets.map { PixelLift.read($0.image, area, faded: true) })
        lift.cut(undo)
        pixelLift = lift
        return lift
    }

    private func drop(_ lift: PixelLift, at area: PixelArea) {
        lift.show(at: area, undo)
        let selection = PixelSelection(activeMaterialObject, area)
        pixelSelection = selection
        lift.settle(selection)
        noteTouched(lift)
    }

    private func noteTouched(_ lift: PixelLift) {
        for target in lift.targets { painter.markChanged(activeMaterial, target) }
        requestRedraw()
    }

    /// Between `beginPixelMove` and `endPixelMove`.
    func movePixels(to area: PixelArea) {
        guard let lift = liftedPixels() else { return }
        drop(lift, at: area)
    }

    func turnPixels(_ turn: PixelTurn) {
        guard selectedPixels != nil else { return }
        if let reason = pixelBlockReason() { flash(reason); return }
        changePixels {
            guard let lift = liftedPixels() else { return }
            let old = lift.area
            lift.hide(undo)
            lift.pixels = lift.pixels.map { PixelArea.turned($0, width: old.width, height: old.height, turn) }
            for (k, target) in lift.targets.enumerated() where target.channel == .normal {
                lift.pixels[k] = lift.pixels[k].map { turn.normal($0) }
            }
            drop(lift, at: old.turned(turn))
        }
    }

    func deletePixels() {
        guard selectedPixels != nil else { return }
        if let reason = pixelBlockReason() { flash(reason); return }
        changePixels {
            guard let lift = liftedPixels() else { return }
            lift.hide(undo)
            noteTouched(lift)
            pixelLift = nil
        }
    }

    // MARK: Copy and paste

    func copyPixels() {
        guard let selection = pixelSelection, let area = selectedPixels else { return }
        let targets = pixelTargets(), lift = pixelLift.flatMap { $0.fits(selection, targets) ? $0 : nil }
        guard !targets.isEmpty else { flash("Select a layer to copy from."); return }
        pixelClip = PixelClip(area: area, width: selection.width, height: selection.height, pieces: targets.enumerated().map { k, target in
            (target.channel, target.inverted, lift?.pixels[k] ?? PixelLift.read(target.image, area, faded: true))
        })
        flash("Copied.")
    }

    /// Puts the copied pixels on the active layer, picked and ready to move.
    func pastePixels() {
        guard let clip = pixelClip else { return }
        if let reason = pixelBlockReason() { flash(reason); return }
        let m = activeMaterialObject
        guard let layer = m.activeLayer else { return }
        var targets = [PaintTarget](), pixels = [[SIMD4<UInt16>]]()
        if let mask = pixelTargets().first, mask.isMask {
            // Colors become the gray a mask can hold.
            guard let piece = clip.pieces.first(where: { $0.channel == nil || $0.channel == .baseColor }) ?? clip.pieces.first else { return }
            let flip = piece.inverted != mask.inverted
            targets = [mask]
            pixels = [piece.pixels.map { c in
                let c = flattened(c), g = Painter.maskGray(c), v = flip ? 255 - g : g
                return deepened(SIMD4(v, v, v, c.w))
            }]
        } else {
            for piece in clip.pieces {
                let channel = piece.channel ?? .baseColor
                guard layer.enabledChannels.contains(channel),
                      let image = m.ensureImage(layerID: layer.id, channel: channel) else { continue }
                targets.append(PaintTarget(image: image, isMask: false, lockAlpha: false, channel: channel, color: .zero))
                pixels.append(piece.pixels)
            }
        }
        guard !targets.isEmpty else { flash("This layer has those channels turned off."); return }
        var place = clip.area
        if clip.width != m.width || clip.height != m.height {
            place = place.moved(SIMD2((m.width - place.width) / 2 - place.x, (m.height - place.height) / 2 - place.y))
        }
        tool = .select
        changePixels {
            let lift = PixelLift(area: place, targets: targets, pixels: pixels)
            pixelLift = lift
            drop(lift, at: place)
        }
    }
}
