import Foundation
import Metal
import SwiftUI
import simd

extension PaintDocument {
    // MARK: Layers

    /// `refusingLoops`: if the edit would make a node layer read itself, it is undone and a
    /// toast says why.
    func editLayers(undoable: Bool = true, refusingLoops: Bool = false, _ body: (PaintMaterial) -> Void) {
        guard !materials.isEmpty else { return }
        let m = activeMaterialObject
        let before = LayerSnapshot(material: activeMaterial, layers: m.layers,
                                   activeLayerID: m.activeLayerID, editingMask: m.editingMask)
        let baseWasSelected = m.baseSelected
        body(m)
        if refusingLoops, NodeDependencies.introducesCycle(from: before.layers, to: m.layers) {
            m.layers = before.layers
            m.activeLayerID = before.activeLayerID
            m.baseSelected = baseWasSelected
            m.editingMask = before.editingMask
            flash(NodeDependencies.selfReadMessage)
            return
        }
        // Layers from elsewhere get the bits this material has.
        m.fitBits()
        if undoable { undo.push(before) }
        m.compositeDirty = true
        refreshUndoState()
        noteChange()
        requestRedraw()
    }

    func selectBase() {
        editLayers(undoable: false) { m in m.baseSelected = true; m.maskView = false }
    }

    func selectLayer(_ id: UUID) {
        editLayers(undoable: false) { m in
            guard m.baseSelected || m.activeLayerID != id, let layer = m.layers.find(id) else { return }
            m.activeLayerID = id
            m.editingMask = layer.isFill || layer.isAdjustment
            m.maskView = false
        }
    }

    func addLayer() {
        editLayers { m in
            var node = LayerNode.paint(name: m.nextLayerName(), width: m.width, height: m.height)
            node.materializePaintGraph()
            m.insertAboveActive(node)
            m.activeLayerID = node.id
            m.editingMask = false
        }
    }

    func addGroup() {
        editLayers { m in
            let node = LayerNode.group(name: m.nextGroupName(), children: [])
            m.insertAboveActive(node)
            m.activeLayerID = node.id
            m.editingMask = false
        }
    }

    static let lockedMessage = "This layer is locked."

    /// True (after flashing the lock toast) if a lock forbids editing this layer of the
    /// active material. Nil (no layer) is never refused.
    func refusedByLock(_ id: UUID?) -> Bool {
        guard !materials.isEmpty, let id, activeMaterialObject.layers.isLocked(id) else { return false }
        flash(Self.lockedMessage)
        return true
    }

    /// Locks or unlocks a layer or group (one undo step). A layer inside a locked group
    /// can't be changed: only the locked group can be unlocked.
    func toggleLock(_ id: UUID) {
        guard !materials.isEmpty, let node = activeMaterialObject.layers.find(id) else { return }
        let layers = activeMaterialObject.layers
        if let p = layers.location(of: id)?.parent, layers.isLocked(p) {
            flash(Self.lockedMessage)
            return
        }
        let on = !node.locked
        editLayers { m in m.layers.update(id) { n in n.locked = on } }
    }

    func duplicateActive() {
        guard !materials.isEmpty, let id = activeMaterialObject.activeLayerID else { return }
        duplicateLayer(id)
    }

    /// Adds an unlocked copy just above the layer (above its group if that's locked) and
    /// selects it.
    func duplicateLayer(_ id: UUID) {
        guard !materials.isEmpty, let layer = activeMaterialObject.layers.find(id) else { return }
        editLayers { m in
            let copy = layer.duplicated()
            m.insert(copy, above: id)
            m.activeLayerID = copy.id
        }
    }

    func deleteActive() {
        guard !materials.isEmpty, let id = activeMaterialObject.activeLayerID else { return }
        deleteLayer(id)
    }

    /// Deletes a layer or group. Refused if it's locked or holds a locked layer. If the
    /// selection goes with it, the next layer is selected.
    func deleteLayer(_ id: UUID) {
        guard !materials.isEmpty, let node = activeMaterialObject.layers.find(id) else { return }
        if refusedByLock(id) { return }
        if node.children.containsLock() { flash(Self.lockedMessage); return }
        editLayers { m in
            let selectionGoes = m.activeLayerID.map { m.layers.isSelfOrDescendant($0, of: id) } ?? true
            let loc = m.layers.location(of: id)
            m.layers.removeNode(id)
            guard selectionGoes else { return }
            m.editingMask = false
            guard let loc = loc else { m.activeLayerID = m.layers.first?.id; return }
            let sibs = m.layers.siblings(parent: loc.parent)
            if loc.index < sibs.count {
                m.activeLayerID = sibs[loc.index].id
            } else if !sibs.isEmpty {
                m.activeLayerID = sibs[sibs.count - 1].id
            } else {
                m.activeLayerID = loc.parent ?? m.layers.first?.id
            }
        }
    }

    /// Drag and drop: one undo step, nothing happens if the move isn't allowed.
    func moveLayer(_ id: UUID, to target: UUID, _ pos: DropPosition) {
        guard !materials.isEmpty else { return }
        var probe = activeMaterialObject.layers
        if probe.find(id) != nil, probe.find(target) != nil, !probe.canMove(id, to: target, pos) {
            flash(Self.lockedMessage)
            return
        }
        guard probe.move(id, to: target, pos) else { return }
        editLayers(refusingLoops: true) { m in
            m.layers.move(id, to: target, pos)
            if pos == .inside { m.layers.update(target) { $0.isExpanded = true } }
        }
    }

    func setLayerVisible(_ id: UUID, _ visible: Bool) {
        editLayers { m in _ = m.layers.update(id) { n in n.visible = visible } }
    }

    func toggleExpanded(_ id: UUID) {
        editLayers(undoable: false) { m in _ = m.layers.update(id) { n in n.isExpanded.toggle() } }
    }

    func renameLayer(_ id: UUID, _ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !refusedByLock(id) else { return }
        editLayers { m in _ = m.layers.update(id) { n in n.name = trimmed } }
    }

    func groupLayer(_ id: UUID) {
        if refusedByLock(id) { return }
        editLayers(refusingLoops: true) { m in
            guard let loc = m.layers.location(of: id), let node = m.layers.removeNode(id) else { return }
            let group = LayerNode.group(name: m.nextGroupName(), children: [node])
            m.layers.insertNode(group, parent: loc.parent, at: loc.index)
        }
    }

    func ungroup(_ id: UUID) {
        if refusedByLock(id) { return }
        editLayers(refusingLoops: true) { m in
            guard let loc = m.layers.location(of: id), let group = m.layers.find(id), group.isGroup else { return }
            m.layers.removeNode(id)
            for (k, child) in group.children.enumerated() {
                m.layers.insertNode(child, parent: loc.parent, at: loc.index + k)
            }
            if m.activeLayerID == id { m.activeLayerID = group.children.first?.id }
        }
    }

    /// Call when a slider drag starts, so the whole drag is one undo step.
    func beginLayerPropertyEdit() {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { _ in }
    }

    func setLayerOpacity(_ value: Float) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers(undoable: false) { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in n.opacity = value }
        }
    }

    /// Live change of one channel's blend (nil = every channel). Call beginLayerPropertyEdit()
    /// first for undo.
    func setChannelBlend(_ ch: Channel?, _ b: ChannelBlend) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers(undoable: false) { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in
                for c in ch.map({ [$0] }) ?? Channel.allCases {
                    if b.isDefault { n.channelBlend[c] = nil } else { n.channelBlend[c] = b }
                }
            }
            m.dirtyChannels.formUnion(ch.map { [$0] } ?? Set(Channel.allCases))
        }
    }

    func setLayerLockAlpha(_ on: Bool) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in n.lockAlpha = on }
        }
    }

    func setLayerChannel(_ channel: Channel, _ on: Bool) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in
                if on { n.enabledChannels.insert(channel) } else { n.enabledChannels.remove(channel) }
            }
        }
    }

    func addMask(white: Bool) {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            let v: UInt8 = white ? 255 : 0
            let mask = PixelImage(width: m.width, height: m.height, fill: SIMD4(v, v, v, 255), gray: true)
            m.layers.update(id) { n in
                n.mask = mask
                if n.hasPaintSource { n.nodeGraph?.attachPaintMask() }
            }
            m.editingMask = true
        }
    }

    func removeMask() {
        if refusedByLock(activeLayerIDForEdit) { return }
        editLayers { m in
            guard let id = m.activeLayerID else { return }
            m.layers.update(id) { n in
                n.mask = nil
                if n.hasPaintSource, var graph = n.nodeGraph {
                    if let source = graph.maskID { graph.remove(source) }
                    if let output = graph.outputNode { graph.disconnect(to: output.id, socket: "Mask") }
                    n.nodeGraph = graph
                    n.processedMask = nil
                }
                if n.procedural != nil {
                    if !n.hasPaintSource { n.nodeGraph = nil }
                    n.procedural = nil
                }
            }
            m.editingMask = false
        }
    }

    func invertMask() {
        guard let id = activeLayerIDForEdit, !refusedByLock(id),
              let source = activeMaterialObject.activeLayer?.mask else { return }
        if activeMaterialObject.activeLayer?.procedural != nil {
            editLayers { m in m.layers.update(id) { $0.procedural?.inverted.toggle() } }
            return
        }
        // Layer snapshots share images. Replace the image so undo retains the original.
        let blank = source.store.blank, other = 255 - blank.x
        let mask = PixelImage.make(width: source.width, height: source.height, gray: true,
                                   blank: SIMD4(other, other, other, blank.w)) { x, y in
            let c = source.get(x, y), v = 255 - c.x
            return SIMD4(v, v, v, c.w)
        }
        editLayers { m in m.layers.update(id) { $0.mask = mask } }
    }

    func paintLayer(_ id: UUID) {
        editLayers(undoable: false) { m in
            guard let layer = m.layers.find(id) else { return }
            m.activeLayerID = id
            m.editingMask = layer.isFill || layer.isAdjustment
            m.maskView = false
        }
    }

    func paintMask(_ id: UUID) {
        if let layer = activeMaterialObject.layers.find(id), layer.hasPaintSource,
           layer.mask == nil, layer.nodeGraph?.hasMaskOutput == true {
            guard !refusedByLock(id) else { return }
            editLayers { m in
                m.activeLayerID = id
                m.layers.update(id) { n in
                    n.mask = PixelImage(width: m.width, height: m.height, fill: SIMD4(repeating: 255), gray: true)
                    n.procedural = ProceduralMask(generated: n.processedMask ?? PixelImage(width: m.width, height: m.height, gray: true),
                                                  corrections: PixelImage(width: m.width, height: m.height, gray: true))
                    n.nodeGraph?.attachPaintMask(corrections: true)
                }
                m.editingMask = true
                m.maskView = false
            }
            return
        }
        selectMask(id, toggleView: false)
    }
    func toggleMaskView(_ id: UUID) { selectMask(id, toggleView: true) }

    private func selectMask(_ id: UUID, toggleView: Bool) {
        guard !materials.isEmpty, let target = activeMaterialObject.layers.find(id), target.mask != nil || target.resolvedMask != nil else { return }
        editLayers(undoable: false) { m in
            m.activeLayerID = id
            m.editingMask = m.activeLayer?.mask != nil
            m.maskView = toggleView && !m.maskView
        }
    }

    func maskViewLayer(material: Int) -> UUID? {
        guard materials.indices.contains(material) else { return nil }
        let m = materials[material]
        return m.maskView && m.activeLayer?.resolvedMask != nil ? m.activeLayerID : nil
    }

    func maskViewTexture(material: Int) -> MTLTexture? {
        guard maskViewLayer(material: material) != nil else { return nil }
        return materials[material].activeLayer?.resolvedMask?.gpuTexture()
    }

    var paintingMask: Bool {
        guard !materials.isEmpty else { return false }
        let m = activeMaterialObject
        return !m.baseSelected && m.editingMask && m.activeLayer?.mask != nil
    }

    var displayedBrushColor: Color {
        displayedColor(brush.color)
    }

    func displayedColor(_ color: SIMD4<UInt8>) -> Color {
        let c = Self.swatchColor(brush: color, onMask: paintingMask)
        return Color(red: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255)
    }

    static func swatchColor(brush: SIMD4<UInt8>, onMask: Bool) -> SIMD4<UInt8> {
        guard onMask else { return brush }
        let g = Painter.maskGray(brush)
        return SIMD4(g, g, g, 255)
    }

    /// The selected layer, if a layer (not the base) is selected.
    var activeLayerIDForEdit: UUID? {
        guard !materials.isEmpty, !activeMaterialObject.baseSelected else { return nil }
        return activeMaterialObject.activeLayerID
    }
}
