import Foundation

struct TileKey: Hashable {
    let surface: ObjectIdentifier
    let tx: Int
    let ty: Int
}

struct TileData {
    let image: PixelImage
    let bytes: [UInt8]
}

struct LayerSnapshot {
    let material: Int
    let layers: [LayerNode]
    let activeLayerID: UUID?
    let editingMask: Bool
}

enum UndoRecord {
    case visibility(FaceVisibility, SelectionStep, Bool)
    case selection(SelectionStep, Bool)
    // What was selected at the time, so going back brings that back too.
    case scene(SceneState, ModelEdit.SurfaceStep?, ModelEdit.SelectionState?)
    case geometry([Vertex], ModelEdit.SelectionState?)
    case pixels([TileKey: TileData])
    /// Which pixels were picked, with the ones that moved.
    case picked(PixelSelection?, [TileKey: TileData])
    case structure(LayerSnapshot)
    // Sources stay immutable until a structural edit. Regenerate only the affected maps.
    case mapping(Int, UUID, Channel?, TextureMapping?)
    case shader(PaintMaterial, ShaderGraph?)
    case post(ShaderGraph?)
}

/// Undo for strokes (saved 32x32 tiles of the images they touched) and for layer
/// changes (a snapshot of the material's layer tree).
final class UndoStack {
    static let tileSize = 32
    static let maxSteps = 200

    // Bound retained pixel storage across both stacks. Count shared images once.
    var byteBudget = 384 * 1024 * 1024
    private func trim() {
        var seen = Set<ObjectIdentifier>()
        var bytes = 0
        func count(_ image: PixelImage) {
            if seen.insert(ObjectIdentifier(image)).inserted { bytes += image.pixels.count }
        }
        func visit(_ layers: [LayerNode]) {
            for layer in layers {
                layer.images.values.forEach(count)
                layer.processed.values.forEach(count)
                if let mask = layer.processedMask { count(mask) }
                layer.mappingSource?.values.forEach(count)
                layer.sources.values.forEach(count)
                if let mask = layer.mask { count(mask) }
                if let p = layer.procedural { count(p.generated); count(p.corrections) }
                visit(layer.children)
            }
        }
        func keep(_ records: inout [UndoRecord], minimum: Int) {
            for i in records.indices.reversed() {
                switch records[i] {
                case .pixels(let tiles), .picked(_, let tiles):
                    for tile in tiles.values { bytes += tile.bytes.count; count(tile.image) }
                case .structure(let snap): visit(snap.layers)
                case .scene(let state, _, let selection):
                    bytes += selection?.estimatedBytes ?? 0
                    bytes += state.mesh.vertices.count * MemoryLayout<Vertex>.stride + state.mesh.indices.count * 4
                    for item in state.mesh.objects {
                        for map in item.otherUVs ?? [] { bytes += map.coordinates.count * MemoryLayout<UVPoint>.stride }
                        for group in item.vertexGroups ?? [] { bytes += group.corners.count * MemoryLayout<Int>.stride }
                    }
                    for mat in state.materials { visit(mat.layers) }
                case .geometry(let vertices, let selection):
                    bytes += vertices.count * MemoryLayout<Vertex>.stride + (selection?.estimatedBytes ?? 0)
                case .visibility(let state, let step, _):
                    bytes += state.estimatedBytes + step.estimatedBytes
                case .selection(let step, _):
                    bytes += step.estimatedBytes
                case .shader(_, let shader), .post(let shader):
                    for data in (shader?.graph.images ?? [:]).values { bytes += data.count }
                case .mapping: break
                }
                if bytes > byteBudget {
                    records.removeFirst(min(i + 1, records.count - minimum))
                    break
                }
            }
        }
        if !undoRecords.isEmpty { keep(&undoRecords, minimum: 1) }
        if !redoRecords.isEmpty { keep(&redoRecords, minimum: 1) }
    }

    private var undoRecords: [UndoRecord] = []
    private var redoRecords: [UndoRecord] = []
    private var current: [TileKey: TileData]?
    private var lastKey: TileKey?

    var canUndo: Bool { !undoRecords.isEmpty }
    var canRedo: Bool { !redoRecords.isEmpty }

    // MARK: Strokes

    func begin() {
        current = [:]
        lastKey = nil
    }

    func willModify(image: PixelImage, x: Int, y: Int) {
        guard current != nil else { return }
        let key = TileKey(surface: ObjectIdentifier(image), tx: x / Self.tileSize, ty: y / Self.tileSize)
        if key == lastKey { return }
        lastKey = key
        if current![key] == nil {
            current![key] = TileData(image: image, bytes: Self.copyTile(image, key))
        }
    }

    func end() {
        defer { current = nil; lastKey = nil }
        guard let record = current, !record.isEmpty else { return }
        append(.pixels(record))
    }

    /// Ends a change that also moved the picked pixels; `selection` is where they were.
    func end(selection: PixelSelection?) {
        defer { drop() }
        guard let record = current, !record.isEmpty else { return }
        append(.picked(selection, record))
    }

    /// Forgets a stroke that left everything as it was.
    func drop() {
        current = nil
        lastKey = nil
    }

    func push(selection: PixelSelection?) { append(.picked(selection, [:])) }

    // MARK: Layer changes

    func push(_ snapshot: LayerSnapshot) {
        append(.structure(snapshot))
    }

    func pushMapping(material: Int, layer: LayerNode, channel: Channel?) {
        let value: TextureMapping? = channel == nil ? layer.mapping : channel.flatMap { layer.overrides[$0] }
        append(.mapping(material, layer.id, channel, value))
    }

    func pushShader(_ material: PaintMaterial, _ before: ShaderGraph?) { append(.shader(material, before)) }
    func pushPost(_ before: ShaderGraph?) { append(.post(before)) }

    func pushSelection(_ editor: ModelEdit, from: ModelEdit.SelectionState, to: ModelEdit.SelectionState) {
        append(.selection(SelectionStep(editor, from, to), false))
    }

    func pushVisibility(_ editor: ModelEdit, _ previous: FaceVisibility, _ before: ModelEdit.SelectionState) {
        let selection = SelectionStep(editor, before, ModelEdit.SelectionState(editor))
        append(.visibility(previous, selection, false))
    }

    func isSelection(redo: Bool) -> Bool {
        if case .visibility = (redo ? redoRecords.last : undoRecords.last) { return true }
        if case .selection = (redo ? redoRecords.last : undoRecords.last) { return true }
        if case .picked(_, let tiles) = (redo ? redoRecords.last : undoRecords.last) { return tiles.isEmpty }
        return false
    }

    func discardSelections(for editor: ModelEdit) {
        func expired(_ record: UndoRecord) -> Bool {
            guard case .selection(let step, _) = record else { return false }
            return step.editor == nil || step.editor === editor
        }
        undoRecords.removeAll(where: expired)
        redoRecords.removeAll(where: expired)
    }

    func pushScene(_ state: SceneState, surface: ModelEdit.SurfaceStep? = nil, selection: ModelEdit.SelectionState?) {
        append(.scene(state, surface, selection))
    }

    func surfaceStep(redo: Bool) -> ModelEdit.SurfaceStep? {
        guard case .scene(_, let step, _) = (redo ? redoRecords.last : undoRecords.last) else { return nil }
        return step
    }

    func pushGeometry(_ vertices: [Vertex], selection: ModelEdit.SelectionState?) {
        append(.geometry(vertices, selection))
    }

    private func append(_ record: UndoRecord) {
        undoRecords.append(record)
        if undoRecords.count > Self.maxSteps { undoRecords.removeFirst() }
        redoRecords.removeAll()
        trim()
    }

    // MARK: Undo / redo

    /// What was selected in the state the last undo or redo went to, if the step recorded it.
    private(set) var landed: ModelEdit.SelectionState?

    func undo(_ doc: PaintDocument) -> Bool {
        guard let record = undoRecords.popLast() else { return false }
        landed = nil
        redoRecords.append(apply(record, doc))
        trim()
        return true
    }

    func redo(_ doc: PaintDocument) -> Bool {
        guard let record = redoRecords.popLast() else { return false }
        landed = nil
        undoRecords.append(apply(record, doc))
        trim()
        return true
    }

    func clear() {
        undoRecords.removeAll()
        redoRecords.removeAll()
        current = nil
        lastKey = nil
    }

    /// Restores a record and returns its opposite (for the other stack).
    private func apply(_ record: UndoRecord, _ doc: PaintDocument) -> UndoRecord {
        let materials = doc.materials
        switch record {
        case .visibility(let state, let step, let forward):
            let inverse = doc.faceVisibility
            doc.faceVisibility.restoreHidden(state)
            step.editor?.restoreSelection(forward ? step.after : step.before)
            return .visibility(inverse, step, !forward)
        case .selection(let step, let forward):
            step.editor?.restoreSelection(forward ? step.after : step.before)
            return .selection(step, !forward)
        case .scene(let state, let step, let selection):
            let old = SceneState(doc), now = doc.currentEditor?.selectionForUndo
            landed = selection
            doc.installScene(state)
            return .scene(old, step, now)
        case .geometry(let vertices, let selection):
            let old = doc.mesh.vertices, now = doc.currentEditor?.selectionForUndo
            landed = selection
            doc.replaceGeometry(vertices)
            return .geometry(old, now)
        case .mapping(let index, let id, let channel, let value):
            guard materials.indices.contains(index), var layer = materials[index].layers.find(id) else { return record }
            let old: TextureMapping?
            if let channel {
                old = layer.overrides[channel]
                layer.overrides[channel] = value
            } else {
                old = layer.mapping
                layer.mapping = value ?? TextureMapping()
            }
            guard doc.refreshSources(&layer, channel: channel, material: index) else { return record }
            materials[index].layers.update(id) { $0 = layer }
            return .mapping(index, id, channel, old)
        case .shader(let material, let shader):
            let old = material.shader
            material.shader = shader
            return .shader(material, old)
        case .post(let shader):
            let old = doc.postProcess
            doc.postProcess = shader
            return .post(old)
        case .pixels(let tiles):
            return .pixels(swapTiles(tiles))
        case .picked(let selection, let tiles):
            let now = doc.pixelSelection
            doc.pixelSelection = selection
            return .picked(now, swapTiles(tiles))
        case .structure(let snap):
            guard snap.material < materials.count else { return record }
            let m = materials[snap.material]
            let opposite = LayerSnapshot(material: snap.material, layers: m.layers,
                                         activeLayerID: m.activeLayerID, editingMask: m.editingMask)
            m.layers = snap.layers
            m.activeLayerID = snap.activeLayerID
            m.editingMask = snap.editingMask
            return .structure(opposite)
        }
    }

    // MARK: Tiles

    private func swapTiles(_ tiles: [TileKey: TileData]) -> [TileKey: TileData] {
        var opposite: [TileKey: TileData] = [:]
        for (key, data) in tiles {
            opposite[key] = TileData(image: data.image, bytes: Self.copyTile(data.image, key))
            Self.pasteTile(data.bytes, into: data.image, key)
        }
        return opposite
    }

    private static func tileRect(_ image: PixelImage, _ key: TileKey) -> (x0: Int, y0: Int, w: Int, h: Int) {
        let x0 = key.tx * tileSize, y0 = key.ty * tileSize
        return (x0, y0, max(0, min(tileSize, image.width - x0)), max(0, min(tileSize, image.height - y0)))
    }

    private static func copyTile(_ image: PixelImage, _ key: TileKey) -> [UInt8] {
        let r = tileRect(image, key)
        var out = [UInt8]()
        out.reserveCapacity(r.w * r.h * 4)
        for y in r.y0..<(r.y0 + r.h) {
            let start = (y * image.width + r.x0) * 4
            out.append(contentsOf: image.pixels[start..<(start + r.w * 4)])
        }
        return out
    }

    private static func pasteTile(_ bytes: [UInt8], into image: PixelImage, _ key: TileKey) {
        let r = tileRect(image, key)
        guard bytes.count == r.w * r.h * 4, r.w > 0, r.h > 0 else { return }
        for row in 0..<r.h {
            let dst = ((r.y0 + row) * image.width + r.x0) * 4
            let src = row * r.w * 4
            image.pixels.replaceSubrange(dst..<(dst + r.w * 4), with: bytes[src..<(src + r.w * 4)])
        }
        image.markDirtyRect(r.x0, r.y0, r.x0 + r.w - 1, r.y0 + r.h - 1)
    }
}

final class SelectionStep {
    weak var editor: ModelEdit?
    let before, after: ModelEdit.SelectionState

    init(_ editor: ModelEdit, _ before: ModelEdit.SelectionState, _ after: ModelEdit.SelectionState) {
        self.editor = editor
        self.before = before
        self.after = after
    }

    var estimatedBytes: Int {
        before.estimatedBytes + after.estimatedBytes
    }
}
