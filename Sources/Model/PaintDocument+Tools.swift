import Foundation
import SwiftUI
import simd

enum SwapScope: String, CaseIterable, Identifiable {
    case layer, material
    var id: Self { self }
    var label: String { self == .layer ? "Active layer" : "Whole material" }
}

enum SwapMode: String, CaseIterable, Identifiable {
    case byIndex, nearest
    var id: Self { self }
    var label: String { self == .byIndex ? "Color 1 → color 1, 2 → 2…" : "Snap to nearest color" }
}

extension PaintDocument {
    // MARK: Palettes

    func addPalette(_ p: Palette) {
        var copy = p
        copy.builtIn = false
        userPalettes.append(copy)
        activePaletteID = copy.id
        PaletteStore.save(userPalettes)
    }

    func newPalette() {
        let p = Palette(name: "Palette \(userPalettes.count + 1)", colors: [RGB8(brush.color)])
        addPalette(p)
    }

    func importPalette(url: URL) {
        do {
            addPalette(try PaletteParser.parse(url: url))
            flash("Palette imported.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Edits a palette you made; built-in ones are copied first.
    private func editActivePalette(_ body: (inout Palette) -> Void) {
        guard let pal = activePalette else { return }
        if pal.builtIn {
            var copy = pal
            copy.id = UUID()
            copy.name = pal.name + " copy"
            body(&copy)
            addPalette(copy)
            return
        }
        guard let i = userPalettes.firstIndex(where: { $0.id == pal.id }) else { return }
        body(&userPalettes[i])
        PaletteStore.save(userPalettes)
    }

    func addColorToPalette() {
        let c = RGB8(brush.color)
        editActivePalette { p in if !p.colors.contains(c) { p.colors.append(c) } }
    }

    func removeColorFromPalette(_ index: Int) {
        editActivePalette { p in if p.colors.indices.contains(index) { p.colors.remove(at: index) } }
    }

    func renameActivePalette(_ name: String) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        editActivePalette { p in p.name = t }
    }

    func deleteActivePalette() {
        guard let pal = activePalette, !pal.builtIn else { return }
        userPalettes.removeAll { $0.id == pal.id }
        activePaletteID = nil
        PaletteStore.save(userPalettes)
    }

    func pickPaletteColor(_ c: RGB8) {
        brush.color = c.simd
        noteRecentColor()
    }

    /// Recolors base-color pixels from one palette to another (by index or nearest color).
    func paletteSwap(from: Palette?, to: Palette, mode: SwapMode, scope: SwapScope) {
        guard !materials.isEmpty, !to.colors.isEmpty else { return }
        let m = activeMaterialObject
        var images: [PixelImage] = []
        switch scope {
        case .layer:
            if let img = m.activeLayer?.images[.baseColor] { images = [img] }
        case .material:
            images = m.layers.allPaintLayers.compactMap { $0.images[.baseColor] }
        }
        guard !images.isEmpty else {
            flash("Nothing painted in base color to recolor.")
            return
        }
        var lookup: [RGB8: Int] = [:]
        if let from = from {
            for (i, c) in from.colors.enumerated() where lookup[c] == nil { lookup[c] = i }
        }
        var changed = 0
        undo.begin()
        for img in images {
            for y in 0..<img.height {
                for x in 0..<img.width {
                    let px = img.get(x, y)
                    guard px.w > 0 else { continue }
                    let c = RGB8(px)
                    let target: RGB8
                    switch mode {
                    case .byIndex:
                        guard let i = lookup[c] else { continue }
                        target = to.colors[i % to.colors.count]
                    case .nearest:
                        target = to.nearest(to: c)
                    }
                    if target == c { continue }
                    undo.willModify(image: img, x: x, y: y)
                    img.set(x, y, SIMD4(target.r, target.g, target.b, px.w))
                    img.markDirty(x, y)
                    changed += 1
                }
            }
        }
        undo.end()
        m.dirtyChannels.insert(.baseColor)
        refreshUndoState()
        requestRedraw()
        flash(changed == 0 ? "No pixels matched." : "Recolored \(changed) pixels.")
    }

    // MARK: Parts

    func setMaterialHidden(_ index: Int, _ hidden: Bool) {
        if hidden { hiddenMaterials.insert(index) } else { hiddenMaterials.remove(index) }
    }

    func isolateActiveMaterial() {
        hiddenMaterials = Set(materials.indices.filter { $0 != activeMaterial })
    }

    func showAllMaterials() {
        hiddenMaterials = []
    }

    // MARK: Helpers

    func outlineActiveLayer() {
        if let reason = paintBlockReason() { flash(reason); return }
        painter.beginStroke()
        let n = painter.outlineActiveLayer(material: activeMaterial)
        painter.endStroke()
        requestRedraw()
        flash(n == 0 ? "Nothing on this layer to outline." : "Outline added.")
    }

    /// Bakes ambient occlusion from the model's shape into a new multiply layer
    /// (AO channel plus a base-color shade), in a few hard steps.
    func bakeQuickAO(levels: Int = 5) {
        guard !materials.isEmpty, !isLoading else { return }
        let mi = activeMaterial
        let m = activeMaterialObject
        let pm = positionMap(for: mi)
        let meshCopy = mesh
        isLoading = true
        flash("Baking AO…")
        DispatchQueue.global(qos: .userInitiated).async {
            let values = AOBaker.bake(mesh: meshCopy, positionMap: pm, levels: levels)
            DispatchQueue.main.async {
                self.isLoading = false
                guard m === self.materials[safe: mi], m.width == pm.width, m.height == pm.height else { return }
                let ao = PixelImage(width: pm.width, height: pm.height)
                let shade = PixelImage(width: pm.width, height: pm.height)
                for i in 0..<(pm.width * pm.height) where pm.covered[i] {
                    let v = values[i]
                    let px = SIMD4<UInt8>(v, v, v, 255)
                    ao.set(i % pm.width, i / pm.width, px)
                    shade.set(i % pm.width, i / pm.width, px)
                }
                ao.markDirtyRect(0, 0, pm.width - 1, pm.height - 1)
                shade.markDirtyRect(0, 0, pm.width - 1, pm.height - 1)
                self.editLayers { mat in
                    var node = LayerNode.paint(name: "Quick AO", width: mat.width, height: mat.height)
                    node.images = [.ao: ao, .baseColor: shade]
                    node.blend = .multiply
                    mat.insertAboveActive(node)
                    mat.activeLayerID = node.id
                    mat.editingMask = false
                }
                self.flash("AO layer added (multiply). Turn off its base color channel to keep only AO.")
            }
        }
    }
}

extension Array where Element == LayerNode {
    /// Every paint layer in the tree, collapsed groups included.
    var allPaintLayers: [LayerNode] {
        flatMap { $0.isGroup ? $0.children.allPaintLayers : [$0] }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
