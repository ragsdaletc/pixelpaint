import XCTest
import Foundation
@testable import PixelPaint

/// Full layer lock: locked layers (and everything in a locked group) refuse edits.
final class LayerLockTests: XCTestCase {
    private func paint(_ name: String, locked: Bool = false) -> LayerNode {
        var n = LayerNode.paint(name: name, width: 4, height: 4)
        n.locked = locked
        return n
    }

    private func group(_ name: String, _ children: [LayerNode], locked: Bool = false) -> LayerNode {
        var g = LayerNode.group(name: name, children: children)
        g.locked = locked
        return g
    }

    /// A fresh document whose active material holds `layers`, with no undo steps.
    private func doc(_ layers: [LayerNode], active: UUID?) -> PaintDocument {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject
        m.layers = layers
        m.baseSelected = false
        m.activeLayerID = active
        m.editingMask = false
        doc.tool = .brush
        doc.undo.clear()
        doc.refreshUndoState()
        doc.toast = nil
        return doc
    }

    private func names(_ nodes: [LayerNode]) -> [String] {
        nodes.map { $0.isGroup ? "\($0.name)[\(names($0.children).joined(separator: ","))]" : $0.name }
    }

    // MARK: Paint

    func testPaintBlockedOnLockedLayer() {
        let a = paint("A", locked: true)
        let d = doc([a], active: a.id)
        XCTAssertEqual(d.paintBlockReason(), "This layer is locked.")
        XCTAssertEqual(PaintDocument.lockedMessage, "This layer is locked.")
        d.toggleLock(a.id)
        XCTAssertNotEqual(d.paintBlockReason(), "This layer is locked.")
    }

    func testPaintBlockedInsideLockedGroup() {
        let x = paint("x")
        let g = group("G", [x], locked: true)
        let d = doc([g], active: x.id)
        XCTAssertTrue(d.activeMaterialObject.layers.isLocked(x.id))
        XCTAssertEqual(d.paintBlockReason(), "This layer is locked.")
    }

    // MARK: Other materials

    /// Two 8×8 materials on the sample cube, each with one paint layer filled grey;
    /// material 0 is active and material 1's layer is locked.
    private func twoMaterialDoc() -> (PaintDocument, PixelImage, PixelImage) {
        let doc = PaintDocument()
        let mats = [PaintMaterial(name: "A", width: 8, height: 8), PaintMaterial(name: "B", width: 8, height: 8)]
        doc.load(mesh: .sampleCube(), name: "Cube", width: 8, height: 8, materials: mats)
        let grey = SIMD4<UInt8>(80, 80, 80, 255)
        var images: [PixelImage] = []
        for (i, m) in doc.materials.enumerated() {
            var layer = LayerNode.paint(name: "L\(i)", width: 8, height: 8)
            let image = PixelImage(width: 8, height: 8, fill: grey)
            layer.images[.baseColor] = image
            layer.enabledChannels = [.baseColor]
            layer.locked = i == 1
            m.layers = [layer]
            m.baseSelected = false
            m.activeLayerID = layer.id
            m.editingMask = false
            images.append(image)
        }
        doc.activeMaterial = 0
        doc.tool = .brush
        doc.brush.channels = [.baseColor]
        doc.brushSize = 1
        doc.brushShape = .square
        doc.pressureMode = .size
        doc.dither = .off
        doc.mirrorX = false
        doc.mirrorY = false
        doc.mirrorZ = false
        doc.fillAllLayers = false
        doc.restrictToPalette = false
        doc.fillContiguous = true
        doc.fillTolerance = 0
        return (doc, images[0], images[1])
    }

    func testStrokeSkipsLockedLayerInOtherMaterial() {
        let (d, a, b) = twoMaterialDoc()
        XCTAssertNil(d.paintBlockReason()) // the active material's layer is unlocked
        let before = b.get(2, 2)
        let untouchedA = a.get(2, 2)
        XCTAssertTrue(Painter.targets(for: d.materials[1], brush: d.brush, erasing: false).isEmpty)
        XCTAssertTrue(Painter.targets(for: d.materials[1], brush: d.brush, erasing: true).isEmpty)
        XCTAssertTrue(Painter.shadeTargets(for: d.materials[1]).isEmpty)

        d.painter.beginStroke()
        d.painter.stampUV(material: 1, at: SIMD2(2.5, 2.5), pressure: 1)
        d.painter.endStroke()
        XCTAssertEqual(b.get(2, 2), before)

        d.painter.beginStroke()
        d.painter.fill(material: 1, x: 2, y: 2)
        d.painter.endStroke()
        for y in 0..<8 { for x in 0..<8 { XCTAssertEqual(b.get(x, y), before) } }

        // Control: the active material's unlocked layer does take paint.
        d.painter.beginStroke()
        d.painter.stampUV(material: 0, at: SIMD2(2.5, 2.5), pressure: 1)
        d.painter.endStroke()
        XCTAssertNotEqual(a.get(2, 2), untouchedA)
    }

    func testStrokeSkipsNodeLayerInOtherMaterial() {
        let (d, _, _) = twoMaterialDoc()
        let m1 = d.materials[1]
        var n = LayerNode.nodeLayer(name: "N", graph: NodeGraph.empty(), width: 8, height: 8)
        let image = PixelImage(width: 8, height: 8, fill: SIMD4<UInt8>(80, 80, 80, 255))
        n.images[.baseColor] = image
        n.enabledChannels = [.baseColor]
        m1.layers = [n]
        m1.activeLayerID = n.id
        m1.editingMask = false
        XCTAssertNil(d.paintBlockReason()) // material 0 is active and paintable
        XCTAssertTrue(Painter.targets(for: m1, brush: d.brush, erasing: false).isEmpty)
        XCTAssertTrue(Painter.targets(for: m1, brush: d.brush, erasing: true).isEmpty)
        let before = image.get(2, 2)

        d.painter.beginStroke()
        d.painter.stampUV(material: 1, at: SIMD2(2.5, 2.5), pressure: 1)
        d.painter.endStroke()
        d.tool = .eraser
        d.painter.beginStroke()
        d.painter.stampUV(material: 1, at: SIMD2(2.5, 2.5), pressure: 1)
        d.painter.endStroke()
        for y in 0..<8 { for x in 0..<8 { XCTAssertEqual(image.get(x, y), before) } }

        // Editing the node layer's mask still targets the mask.
        m1.layers[0].mask = PixelImage(width: 8, height: 8, fill: SIMD4<UInt8>(255, 255, 255, 255))
        m1.editingMask = true
        let targets = Painter.targets(for: m1, brush: d.brush, erasing: false)
        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(targets.first?.isMask, true)
    }

    func testShadeSkipsNodeLayerInAnyMaterial() {
        let m = PaintMaterial(name: "N", width: 4, height: 4)
        var n = LayerNode.nodeLayer(name: "N", graph: NodeGraph.empty(), width: 4, height: 4)
        n.enabledChannels = [.baseColor]
        m.layers = [n]
        m.activeLayerID = n.id
        m.editingMask = false
        XCTAssertTrue(Painter.shadeTargets(for: m).isEmpty)
        // A plain paint layer in the same spot is still a shade target.
        let p = paint("P")
        m.layers = [p]
        m.activeLayerID = p.id
        XCTAssertEqual(Painter.shadeTargets(for: m).count, 1)
    }

    func testRefusedOutlineKeepsShadeTool() {
        let a = paint("A", locked: true)
        let d = doc([a], active: a.id)
        d.tool = .shade
        d.outlineActiveLayer()
        XCTAssertEqual(d.tool, .shade)
        XCTAssertEqual(d.toast, PaintDocument.lockedMessage)
        // Checking as the brush doesn't switch tools either.
        XCTAssertEqual(d.paintBlockReason(as: .brush), PaintDocument.lockedMessage)
        XCTAssertEqual(d.tool, .shade)
    }

    // MARK: Move

    func testLockedLayerCannotMove() {
        let a = paint("A", locked: true), b = paint("B")
        let d = doc([a, b], active: a.id)
        d.moveLayer(a.id, to: b.id, .below)
        XCTAssertEqual(names(d.activeMaterialObject.layers), ["A", "B"])
        XCTAssertFalse(d.canUndo)
        XCTAssertEqual(d.toast, PaintDocument.lockedMessage)
        // Unlocked layers still move around it (it isn't the moved one).
        d.toast = nil
        d.moveLayer(b.id, to: a.id, .above)
        XCTAssertEqual(names(d.activeMaterialObject.layers), ["B", "A"])
        XCTAssertNil(d.toast)
    }

    func testChildOfLockedGroupCannotMove() {
        let x = paint("x"), y = paint("y"), a = paint("A")
        let g = group("G", [x, y], locked: true)
        var t = [g, a]
        XCTAssertFalse(t.canMove(x.id, to: a.id, .below))
        XCTAssertFalse(t.move(x.id, to: a.id, .below))
        XCTAssertFalse(t.move(y.id, to: x.id, .above)) // not even within the group
        XCTAssertEqual(names(t), ["G[x,y]", "A"])
        let d = doc([g, a], active: x.id)
        d.moveLayer(x.id, to: a.id, .below)
        XCTAssertEqual(names(d.activeMaterialObject.layers), ["G[x,y]", "A"])
        XCTAssertFalse(d.canUndo)
        XCTAssertEqual(d.toast, PaintDocument.lockedMessage)
    }

    func testCannotDropIntoLockedGroup() {
        let x = paint("x"), a = paint("A")
        let g = group("G", [x], locked: true)
        var t = [g, a]
        XCTAssertFalse(t.canMove(a.id, to: g.id, .inside))
        XCTAssertFalse(t.canMove(a.id, to: x.id, .above))
        XCTAssertFalse(t.move(a.id, to: g.id, .inside))
        XCTAssertFalse(t.move(a.id, to: x.id, .above))
        XCTAssertFalse(t.move(a.id, to: x.id, .below))
        XCTAssertEqual(names(t), ["G[x]", "A"])
        // Next to the locked group (outside it) is fine; the locked group itself can't move.
        XCTAssertTrue(t.canMove(a.id, to: g.id, .above))
        XCTAssertFalse(t.canMove(g.id, to: a.id, .below))
        XCTAssertTrue(t.move(a.id, to: g.id, .above))
        XCTAssertEqual(names(t), ["A", "G[x]"])
    }

    // MARK: Delete, group, rename

    func testDeleteRefused() {
        let a = paint("A", locked: true), b = paint("B")
        let x = paint("x", locked: true)
        let g = group("G", [x])
        let d = doc([a, b, g], active: a.id)
        d.deleteActive()
        d.deleteLayer(a.id)
        // A group holding a locked layer can't be deleted either.
        d.deleteLayer(g.id)
        XCTAssertEqual(names(d.activeMaterialObject.layers), ["A", "B", "G[x]"])
        XCTAssertFalse(d.canUndo)
        XCTAssertEqual(d.toast, PaintDocument.lockedMessage)
        // An unlocked layer deletes by id; the selection stays.
        d.deleteLayer(b.id)
        XCTAssertEqual(names(d.activeMaterialObject.layers), ["A", "G[x]"])
        XCTAssertEqual(d.activeMaterialObject.activeLayerID, a.id)
        XCTAssertTrue(d.canUndo)
    }

    func testGroupUngroupRefused() {
        let a = paint("A", locked: true)
        let x = paint("x")
        let g = group("G", [x], locked: true)
        let d = doc([a, g], active: a.id)
        d.groupLayer(a.id)
        d.groupLayer(x.id)
        d.ungroup(g.id)
        XCTAssertEqual(names(d.activeMaterialObject.layers), ["A", "G[x]"])
        XCTAssertFalse(d.canUndo)
        XCTAssertEqual(d.toast, PaintDocument.lockedMessage)
    }

    func testRenameRefused() {
        let a = paint("A", locked: true)
        let x = paint("x")
        let g = group("G", [x], locked: true)
        let d = doc([a, g], active: a.id)
        d.renameLayer(a.id, "New")
        d.renameLayer(x.id, "New")
        XCTAssertEqual(names(d.activeMaterialObject.layers), ["A", "G[x]"])
        XCTAssertFalse(d.canUndo)
        XCTAssertEqual(d.toast, PaintDocument.lockedMessage)
    }

    func testSettingsRefused() {
        let a = paint("A", locked: true)
        let d = doc([a], active: a.id)
        d.setLayerOpacity(0.3)
        d.setChannelBlend(nil, ChannelBlend(mode: .multiply))
        d.setLayerChannel(.baseColor, false)
        d.addMask(white: true)
        let after = d.activeMaterialObject.layers[0]
        XCTAssertEqual(after.opacity, 1)
        XCTAssertTrue(after.channelBlend.isEmpty)
        XCTAssertTrue(after.enabledChannels.contains(.baseColor))
        XCTAssertNil(after.mask)
        XCTAssertFalse(d.canUndo)
    }

    // MARK: Allowed

    func testDuplicateAllowedAndUnlocked() {
        let x = paint("x", locked: true)
        let g = group("G", [x], locked: true)
        let d = doc([g], active: x.id)
        d.duplicateLayer(x.id)
        let layers = d.activeMaterialObject.layers
        // The copy can't go inside the locked group, so it lands above it.
        XCTAssertEqual(names(layers), ["x copy", "G[x]"])
        XCTAssertFalse(layers[0].locked)
        XCTAssertEqual(d.activeMaterialObject.activeLayerID, layers[0].id)
        XCTAssertTrue(d.canUndo)

        // A duplicated locked group is unlocked all the way down.
        d.duplicateLayer(g.id)
        let copy = d.activeMaterialObject.layers[1]
        XCTAssertEqual(copy.name, "G copy")
        XCTAssertFalse(copy.locked)
        XCTAssertFalse(copy.children.containsLock())
    }

    func testVisibilityToggleAllowed() {
        let a = paint("A", locked: true)
        let d = doc([a], active: a.id)
        d.setLayerVisible(a.id, false)
        XCTAssertFalse(d.activeMaterialObject.layers[0].visible)
        XCTAssertNil(d.toast)
        d.selectLayer(a.id)
        XCTAssertEqual(d.activeMaterialObject.activeLayerID, a.id)
    }

    // MARK: Undo and saving

    func testLockIsUndoable() {
        let a = paint("A")
        let x = paint("x")
        let g = group("G", [x], locked: true)
        let d = doc([a, g], active: a.id)
        d.toggleLock(a.id)
        XCTAssertTrue(d.activeMaterialObject.layers[0].locked)
        XCTAssertTrue(d.canUndo)
        d.performUndo()
        XCTAssertFalse(d.activeMaterialObject.layers[0].locked)
        d.performRedo()
        XCTAssertTrue(d.activeMaterialObject.layers[0].locked)

        // A child of a locked group can't be locked or unlocked on its own.
        d.undo.clear()
        d.refreshUndoState()
        d.toggleLock(x.id)
        XCTAssertFalse(d.activeMaterialObject.layers.find(x.id)?.locked ?? true)
        XCTAssertFalse(d.canUndo)
        XCTAssertEqual(d.toast, PaintDocument.lockedMessage)
        // The group itself unlocks.
        d.toggleLock(g.id)
        XCTAssertFalse(d.activeMaterialObject.layers.isLocked(x.id))
    }

    func testLockSavedAndOldFilesUnlocked() throws {
        let d = PaintDocument()
        let m = d.activeMaterialObject
        var a = LayerNode.paint(name: "A", width: m.width, height: m.height)
        a.locked = true
        let b = LayerNode.paint(name: "B", width: m.width, height: m.height)
        m.layers = [a, b]

        let snap = ProjectFile.snapshot(d)
        let recs = snap.manifest.materials[d.activeMaterial].layers
        XCTAssertEqual(recs[0].locked, true)
        XCTAssertNil(recs[1].locked)

        let back = try ProjectFile.decode(ProjectFile.encode(snap))
        let loaded = back.materials[d.activeMaterial].layers
        XCTAssertTrue(loaded[0].locked)
        XCTAssertFalse(loaded[1].locked)

        // A layer record from before the lock existed loads unlocked.
        let json = #"{"id":"\#(UUID().uuidString)","name":"L","isGroup":false,"children":[],"images":{},"visible":true,"opacity":1,"lockAlpha":false,"enabledChannels":["baseColor"],"isExpanded":true}"#
        let r = try JSONDecoder().decode(ProjectFile.LayerRec.self, from: Data(json.utf8))
        XCTAssertNil(r.locked)
        XCTAssertEqual(ProjectFile.version, 4)
    }
}
