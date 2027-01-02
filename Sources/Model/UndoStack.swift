import Foundation
import simd

struct TileKey: Hashable {
    let image: UInt64
    let tx: Int
    let ty: Int
}

struct TileData {
    let image: PixelImage
    let tile: TileBytes
}

/// What 32 × 32 pixels of an image looked like, the way the image stores them.
final class TileBytes {
    static let side = UndoStack.tileSize
    static let pixels = side * side
    let kind: PixelKind
    /// Nothing for a tile of one color, which is `color`.
    let bytes: UnsafeMutableRawPointer?
    let color: SIMD4<UInt16>

    var size: Int { bytes == nil ? 64 : Self.pixels * kind.bytes }

    init(_ store: BlockStore, _ tx: Int, _ ty: Int) {
        kind = store.kind
        color = store.deepBlank
        guard let block = store.block((ty >> 1) * store.across + (tx >> 1)) else {
            bytes = nil
            return
        }
        let depth = kind.bytes, row = Self.side * depth
        let out = UnsafeMutableRawPointer.allocate(byteCount: Self.pixels * depth, alignment: 16)
        for y in 0..<Self.side { memcpy(out + y * row, block + Self.place(tx, ty, y) * depth, row) }
        bytes = out
    }

    deinit { bytes?.deallocate() }

    /// Where a row of a tile begins in its block.
    private static func place(_ tx: Int, _ ty: Int, _ y: Int) -> Int {
        ((ty & 1) * side + y) * BlockStore.side + (tx & 1) * side
    }

    func paste(into store: BlockStore, _ tx: Int, _ ty: Int) {
        let b = (ty >> 1) * store.across + (tx >> 1)
        if bytes == nil, store.block(b) == nil, color == store.deepBlank { return }
        let block = store.open(b), depth = kind.bytes
        for y in 0..<Self.side {
            let to = Self.place(tx, ty, y)
            if let bytes, kind == store.kind { memcpy(block + to * depth, bytes + y * Self.side * depth, Self.side * depth) } else {
                for x in 0..<Self.side { BlockStore.writeDeep(block, to + x, store.kind, getDeep(y * Self.side + x)) }
            }
        }
        if store.isBlank(b) { store.close(b) }
    }

    /// The pixel at a place in the tile, counted row by row.
    @inline(__always) func get(_ slot: Int) -> SIMD4<UInt8> {
        bytes.map { BlockStore.read($0, slot, kind) } ?? flattened(color)
    }

    @inline(__always) func getDeep(_ slot: Int) -> SIMD4<UInt16> {
        bytes.map { BlockStore.readDeep($0, slot, kind) } ?? color
    }
}

struct LayerSnapshot {
    let material: Int
    let layers: [LayerNode]
    let activeLayerID: UUID?
    let editingMask: Bool
    /// Only for a step that changed it.
    var deep: Bool? = nil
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
            if seen.insert(ObjectIdentifier(image.store)).inserted { bytes += image.store.bytes }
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
                    for tile in tiles.values { bytes += tile.tile.size; count(tile.image) }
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
        let key = TileKey(image: image.id, tx: x / Self.tileSize, ty: y / Self.tileSize)
        if key == lastKey { return }
        lastKey = key
        if current![key] == nil {
            current![key] = TileData(image: image, tile: TileBytes(image.store, key.tx, key.ty))
        }
    }

    /// The same for who has copied the tile already.
    func remember(_ tile: TileBytes, of image: PixelImage, tx: Int, ty: Int) {
        let key = TileKey(image: image.id, tx: tx, ty: ty)
        guard current != nil, current![key] == nil else { return }
        current![key] = TileData(image: image, tile: tile)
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
                                         activeLayerID: m.activeLayerID, editingMask: m.editingMask,
                                         deep: snap.deep.map { _ in m.deep })
            m.layers = snap.layers
            if let deep = snap.deep, deep != m.deep {
                m.deep = deep
                doc.nodes.sizeChanged(material: snap.material)
            }
            m.activeLayerID = snap.activeLayerID
            m.editingMask = snap.editingMask
            return .structure(opposite)
        }
    }

    // MARK: Tiles

    private func swapTiles(_ tiles: [TileKey: TileData]) -> [TileKey: TileData] {
        var opposite: [TileKey: TileData] = [:]
        for (key, data) in tiles {
            let image = data.image
            opposite[key] = TileData(image: image, tile: TileBytes(image.store, key.tx, key.ty))
            image.own()
            data.tile.paste(into: image.store, key.tx, key.ty)
            let x = key.tx * Self.tileSize, y = key.ty * Self.tileSize
            image.markDirtyRect(x, y, min(image.width, x + Self.tileSize) - 1, min(image.height, y + Self.tileSize) - 1)
        }
        return opposite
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
