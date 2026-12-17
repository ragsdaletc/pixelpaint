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

    /// Saves a generated ramp as a new user palette and makes it active.
    func addRampPalette(name: String, colors: [RGB8]) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        addPalette(Palette(name: t.isEmpty ? "Ramp" : t, colors: colors))
    }

    /// Reorders a swatch in the active palette (built-ins are copied first).
    func movePaletteColor(from: Int, to: Int) {
        // A drop on its own slot (or out of range) is no move: don't copy a built-in for it.
        guard from != to, let pal = activePalette,
              pal.colors.indices.contains(from), pal.colors.indices.contains(to) else { return }
        editActivePalette { p in p.moveColor(from: from, to: to) }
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

    static let nodeLayerSwapMessage = "Node layers get their colors from their nodes. Use Snap to palette in the graph."

    /// Recolors base-color pixels from one palette to another (by index or nearest color).
    func paletteSwap(from: Palette?, to: Palette, mode: SwapMode, scope: SwapScope) {
        guard !materials.isEmpty, !to.colors.isEmpty else { return }
        let m = activeMaterialObject
        var images: [PixelImage] = []
        switch scope {
        case .layer:
            if let id = m.activeLayerID, !m.baseSelected, m.layers.isLocked(id) {
                flash(Self.lockedMessage)
                return
            }
            if m.activeLayer?.isNodeLayer == true {
                flash(Self.nodeLayerSwapMessage)
                return
            }
            if let img = m.activeLayer?.images[.baseColor] { images = [img] }
        case .material:
            // Node layers' pixels come from their nodes (the next evaluation would undo it).
            // Locked layers are left alone.
            let layers = m.layers
            images = layers.allPaintLayers.filter { !$0.isNodeLayer && !layers.isLocked($0.id) }
                .compactMap { $0.images[.baseColor] }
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

    // MARK: Fill and adjustment layers

    /// A layer of the current brush material, shown only where you paint (its mask).
    func addFillLayer() {
        let mat = brush
        guard !mat.channels.isEmpty else { flash("Turn on at least one channel in the brush."); return }
        editLayers { m in
            let node = LayerNode.fill(name: "Fill: \(mat.name)", material: mat, width: m.width, height: m.height)
            m.insertAboveActive(node)
            m.activeLayerID = node.id
            m.editingMask = false
        }
        flash("Paint to reveal the fill; erase to hide it.")
    }

    /// Replaces the active fill layer's material with the current brush.
    func setFillFromBrush() {
        if refusedByLock(activeLayerIDForEdit) { return }
        let mat = brush
        editLayers { m in
            guard let id = m.activeLayerID, let layer = m.layers.find(id), layer.isFill else { return }
            let imgs = LayerNode.fillImages(mat, width: m.width, height: m.height)
            m.layers.update(id) { n in
                n.fillMaterial = mat
                n.images = imgs
                if n.name.hasPrefix("Fill: ") { n.name = "Fill: \(mat.name)" }
            }
        }
    }

    /// Fills the active layer's mask with white (show) or black (hide).
    func setMaskEverywhere(show: Bool) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            let v: UInt8 = show ? 255 : 0
            let mask = PixelImage(width: m.width, height: m.height, fill: SIMD4(v, v, v, 255))
            m.layers.update(id) { n in n.mask = mask }
        }
    }

    func addAdjustment(_ kind: Adjustment.Kind) {
        editLayers { m in
            let name = kind == .levels ? "Levels" : "Hue/Saturation"
            let node = LayerNode.adjustment(Adjustment(kind: kind), name: name, width: m.width, height: m.height)
            m.insertAboveActive(node)
            m.activeLayerID = node.id
            m.editingMask = false
        }
    }

    /// Live slider changes; call beginLayerPropertyEdit() when a drag starts for undo.
    func setAdjustment(_ adj: Adjustment) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers(undoable: false) { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in n.adjustment = adj }
        }
    }

    // MARK: Node layers

    /// Adds a node layer above the active layer (nil = an empty graph) and selects it.
    func addNodeLayer(from preset: NodePreset?) {
        guard !materials.isEmpty else { return }
        let graph = preset?.graphForNewLayer() ?? NodeGraph.empty()
        let name = preset?.name ?? "Node layer"
        var added: LayerNode?
        editLayers { m in
            let node = LayerNode.nodeLayer(name: name, graph: graph, width: m.width, height: m.height)
            m.insertAboveActive(node)
            m.activeLayerID = node.id
            m.editingMask = false
            added = node
        }
        guard let node = added else { return }
        nodes.layerAdded(node.id, connected: node.enabledChannels)
        nodes.markGraphChanged(layer: node.id, nodes: Set(graph.nodes.map { $0.id }))
        if !NodeDependencies.unresolvedInputs(graph, in: activeMaterialObject.layers, layer: node.id).isEmpty {
            flash("Some inputs need a layer. Open the node layer to choose them.")
        }
    }

    /// Replaces a node layer's graph; `changed` nodes (and everything downstream) re-evaluate.
    func setNodeGraph(_ graph: NodeGraph, layer: UUID, changed: Set<UUID>, undoable: Bool) {
        guard let i = materials.firstIndex(where: { $0.layers.find(layer)?.isNodeLayer == true }) else { return }
        let m = materials[i]
        if undoable {
            undo.push(LayerSnapshot(material: i, layers: m.layers, activeLayerID: m.activeLayerID,
                                    editingMask: m.editingMask))
        }
        m.layers.update(layer) { n in n.nodeGraph = graph }
        nodes.markGraphChanged(layer: layer, nodes: changed)
        refreshUndoState()
        objectWillChange.send()
        requestRedraw()
    }

    /// Ends the drag; the next change starts a new undo step. Also called when the settings
    /// close, on undo/redo and when a workspace opens, so a stale drag never takes in later edits.
    func endExposedParamDrag() {
        exposedDragEnd?.cancel()
        exposedDragEnd = nil
        exposedDrag = nil
    }

    /// Ends the drag shortly after the last change (controls with no end, like color wells).
    func endExposedParamDragSoon() {
        exposedDragEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endExposedParamDrag() }
        exposedDragEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Changes an exposed parameter from the layer settings. `live` changes are part of a
    /// drag (one undo step, taken at its first change); others are an undo step each.
    func setExposedParam(layer: UUID, path: [UUID] = [], node: UUID, param: String, _ value: NodeValue, live: Bool) {
        guard let graph = materials.lazy.compactMap({ $0.layers.find(layer)?.nodeGraph }).first else { return }
        if let lm = materials.first(where: { $0.layers.find(layer) != nil }), lm.layers.isLocked(layer) {
            flash(Self.lockedMessage)
            return
        }
        let g = graph.updatingSubgraph(at: path) { $0 = GraphEditing.setParam($0, node: node, param: param, value) }
        guard g != graph else { return }
        let flat = NodeGraph.flatID(node, path: path)
        if live {
            exposedDragEnd?.cancel()
            exposedDragEnd = nil
            let key = ExposedDragKey(layer: layer, path: path, node: node, param: param)
            let first = exposedDrag != key
            exposedDrag = key
            setNodeGraph(g, layer: layer, changed: [flat], undoable: first)
        } else {
            endExposedParamDrag()
            setNodeGraph(g, layer: layer, changed: [flat], undoable: true)
        }
    }

    /// Saves a graph as a user preset ("My presets"). The same name as one of yours replaces
    /// it; a starter's name gets a number (" 2"), since starters can't be overwritten.
    func saveNodePreset(named name: String, graph: NodeGraph) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preset = NodePresetStore.preset(named: trimmed, graph: graph, existing: NodePresetStore.load())
        do {
            try NodePresetStore.save(preset)
            flash("Saved preset \u{201C}\(preset.name)\u{201D}.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Custom nodes

    /// Saves a group as a custom node ("My nodes").
    func saveCustomNode(name: String, group: GraphNode, from graph: NodeGraph) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try CustomNodeStore.save(CustomNode.make(name: trimmed, group: group, from: graph))
            customNodes = CustomNodeStore.load()
            flash("Saved node \u{201C}\(trimmed)\u{201D}.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteCustomNode(_ id: UUID) {
        CustomNodeStore.delete(id)
        customNodes = CustomNodeStore.load()
    }

    func renameCustomNode(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try CustomNodeStore.rename(id, to: trimmed)
            customNodes = CustomNodeStore.load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: UVs and texel density

    /// Replaces the model's UVs with packed box projection. Existing paint stays in the
    /// texture but will land in new places, so this clears undo.
    func generateBoxUVs() {
        guard !materials.isEmpty else { return }
        let size = materials.map { max($0.width, $0.height) }.max() ?? 256
        let src = mesh
        let mats = materials
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let newMesh = AutoUV.generate(src, textureSize: size)
            DispatchQueue.main.async {
                for m in mats {
                    m.positionMap = nil
                    m.invalidateModelMaps()
                    m.wireframe = nil
                    m.compositeDirty = true
                }
                self.load(mesh: newMesh, name: self.modelName, width: size, height: size, materials: mats)
                for i in self.materials.indices { self.nodes.sizeChanged(material: i) }
                self.isLoading = false
                self.flash("New UVs made with box projection.")
            }
        }
    }

    /// Texels per world unit on the active material (1 unit is usually 1 meter).
    var texelDensity: Float {
        guard !materials.isEmpty, mesh.hasUVs else { return 0 }
        let tws = positionMap(for: activeMaterial).texelWorldSize
        return tws > 0 ? 1 / tws : 0
    }

    /// The power-of-two texture size closest to a target density, for the active material.
    func suggestedSize(forDensity target: Float) -> (Int, Int)? {
        let d = texelDensity
        guard d > 0, target > 0 else { return nil }
        let m = activeMaterialObject
        func pow2(_ v: Float) -> Int {
            let e = max(4, min(11, Int(log2(max(v, 1)).rounded())))
            return 1 << e
        }
        let k = target / d
        return (pow2(Float(m.width) * k), pow2(Float(m.height) * k))
    }

    // MARK: Helpers

    func outlineActiveLayer() {
        // The outline paints in the brush's channels: check as the brush, and only switch
        // from Shade once it's going ahead (a refused Outline leaves the tool alone).
        let outlineTool: Tool = tool == .shade ? .brush : tool
        if let reason = paintBlockReason(as: outlineTool) { flash(reason); return }
        if tool != outlineTool { tool = outlineTool }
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
                    node.channelBlend = [.ao: ChannelBlend(mode: .multiply), .baseColor: ChannelBlend(mode: .multiply)]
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
