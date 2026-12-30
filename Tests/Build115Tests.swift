import XCTest
import simd
@testable import PixelPaint

final class Build115Tests: XCTestCase {
    private typealias P = SIMD3<Float>
    private let red = SIMD4<UInt8>(200, 10, 20, 255), green = SIMD4<UInt8>(10, 200, 30, 255)
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        RecentProjects.directoryOverride = folder.appendingPathComponent("Recent")
    }

    override func tearDown() {
        RecentProjects.directoryOverride = nil
        LibraryFavorites.store = .standard
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    /// A cube with a 32 texel texture. Its front face is texels 8 to 15 both ways, the right face is next to it.
    private func paintable() -> (doc: PaintDocument, image: PixelImage) {
        let doc = PaintDocument()
        doc.load(mesh: .sampleCube(), name: "Cube", width: 32, height: 32)
        let m = doc.materials[0], layer = LayerNode.paint(name: "P", width: 32, height: 32)
        m.layers = [layer]
        m.baseSelected = false
        m.activeLayerID = layer.id
        doc.brushSize = 1
        doc.brushShape = .square
        doc.pressureMode = .off
        doc.brush.color = red
        doc.brush.channels = [.baseColor]
        return (doc, m.ensureImage(layerID: layer.id, channel: .baseColor)!)
    }

    private func painted(_ image: PixelImage) -> Set<SIMD2<Int>> {
        var out = Set<SIMD2<Int>>()
        for y in 0..<32 { for x in 0..<32 where image.get(x, y).w > 0 { out.insert(SIMD2(x, y)) } }
        return out
    }

    private func strokeUV(_ doc: PaintDocument, _ texels: [SIMD2<Int>]) {
        doc.painter.beginStroke()
        for t in texels { doc.painter.stampUV(material: 0, at: SIMD2(Float(t.x) + 0.5, Float(t.y) + 0.5), pressure: 1) }
        doc.painter.endStroke()
    }

    private let front = CameraBasis(eye: SIMD3(0, 0, 4), right: SIMD3(1, 0, 0), up: SIMD3(0, 1, 0), forward: SIMD3(0, 0, -1))
    private let side = CameraBasis(eye: SIMD3(4, 0, 0), right: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0), forward: SIMD3(-1, 0, 0))

    private func strokeWorld(_ doc: PaintDocument, _ camera: CameraBasis, _ texels: [SIMD2<Int>]) {
        doc.painter.beginStroke()
        for t in texels {
            let uv = SIMD2((Float(t.x) + 0.5) / 32, (Float(t.y) + 0.5) / 32)
            let p = doc.positionMap(for: 0).positions[t.y * 32 + t.x]
            doc.painter.stampWorld(hit: PickHit(objectIndex: 0, material: 0, uv: uv, position: p), pressure: 1, camera: camera)
        }
        doc.painter.endStroke()
    }

    // MARK: Soft selection

    func testNearestPointAgreesWithLookingAtAll() {
        var seed: UInt32 = 7
        func next() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / Float(1 << 24)
        }
        let points: [P] = (0..<200).map { _ in P(next(), next(), next()) }
        let tree = NearestPoint(points)
        for _ in 0..<100 {
            let p = P(next(), next(), next())
            let best = points.map { simd_distance($0, p) }.min()!
            XCTAssertEqual(tree.distance(p, within: 2) ?? -1, best, accuracy: 1e-5)
            XCTAssertNil(tree.distance(p, within: best * 0.9))
        }
        XCTAssertNil(NearestPoint([]).distance(.zero, within: 5))
    }

    func testFalloffStartsFullAndEndsAtNothing() {
        for shape in SoftSelection.Shape.allCases {
            XCTAssertEqual(shape.weight(0), 1, accuracy: 1e-5)
            XCTAssertEqual(shape.weight(1), 0, accuracy: 1e-5)
            XCTAssertGreaterThan(shape.weight(0.3), shape.weight(0.6))
        }
    }

    func testPointsNearbyMoveLess() {
        let mesh = MeshData.sampleCube(), topo = EditTopology(mesh)
        let point = topo.points[0]
        let soft = topo.falloff(mesh, targets: [point], radius: 1.25, shape: .linear)
        XCTAssertEqual(soft.count, 3, "Only the three corners an edge away are in reach")
        for w in soft.values { XCTAssertEqual(w, 0.2, accuracy: 1e-5) }
        let moved = topo.transform(mesh, targets: [point], action: .move, axes: [2], value: 1, soft: soft)
        for i in mesh.vertices.indices {
            let share = topo.corner[i] == point ? 1 : soft[topo.corner[i]] ?? 0
            XCTAssertLessThan(simd_distance(moved.vertices[i].position, mesh.vertices[i].position + P(0, share, 0)), 1e-5)
        }
        let grown = topo.transform(mesh, targets: [point], action: .scale, axes: [0, 1, 2], value: 2, pivot: .zero, soft: soft)
        for (i, w) in soft {
            XCTAssertLessThan(simd_distance(grown.vertices[i].position, mesh.vertices[i].position * (1 + w)), 1e-5)
        }
    }

    func testSoftSelectionWorksWhileEditing() {
        let doc = PaintDocument(), edit = ModelEdit(doc)
        edit.mode = .vertex
        edit.select(0)
        edit.start(.move)
        XCTAssertTrue(edit.softWeights.isEmpty)
        edit.softSelection.on = true
        XCTAssertNotNil(edit.softSelection.radius, "It begins with a size that fits the model")
        edit.softSelection.radius = edit.span * 3
        XCTAssertFalse(edit.softWeights.isEmpty)
        edit.move(to: P(0, 0.5, 0))
        XCTAssertNotNil(edit.preview)
        edit.finish(true)
        XCTAssertTrue(edit.softWeights.isEmpty)
        doc.performUndo()
        XCTAssertFalse(doc.canUndo, "The whole move is one step")
    }

    // MARK: Snapping

    private func flat(_ p: P) -> SIMD2<Float>? { SIMD2(p.x * 100, p.y * 100) }

    func testMovesLandOnPointsAndEdges() throws {
        let points = MoveSnap(points: [P(1, 0, -3)], edges: [], screen: flat)
        let hit = try XCTUnwrap(points.hit(P(0.95, 0.03, 0), sources: [.zero], free: true, units: 0.01) { $0 })
        XCTAssertEqual(hit, MoveSnap.Hit(offset: P(1, 0, -3), spot: P(1, 0, -3)), "Depth follows what it lands on")
        XCTAssertNil(points.hit(P(0.5, 0, 0), sources: [.zero], free: true, units: 0.01) { $0 })

        let edges = MoveSnap(points: [], edges: [(P(1, -1, 0), P(1, 1, 0))], screen: flat)
        let along = try XCTUnwrap(edges.hit(P(0.97, 0.5, 0), sources: [.zero], free: true, units: 0.01) { $0 })
        XCTAssertLessThan(simd_distance(along.offset, P(1, 0.5, 0)), 1e-5)
    }

    func testAnAxisLinesUpWithThingsBesideIt() throws {
        let snap = MoveSnap(points: [P(1, 5, 0)], edges: [], screen: flat)
        let hit = try XCTUnwrap(snap.hit(P(0.95, 0, 0), sources: [.zero], free: false, units: 0.01) { P($0.x, 0, 0) })
        XCTAssertLessThan(simd_distance(hit.offset, P(1, 0, 0)), 1e-5)
        XCTAssertEqual(hit.spot, P(1, 5, 0))
        let hidden = MoveSnap(points: [P(1, 5, 0)], edges: []) { _ in nil }
        XCTAssertNil(hidden.hit(P(0.95, 0, 0), sources: [.zero], free: false, units: 0.01) { P($0.x, 0, 0) })
    }

    func testMovesLandOnTheGrid() {
        let offset = MoveSnap.grid(P(0.26, 0.4, 0), source: P(0.1, 0, 0), size: 0.25) { P($0.x, 0, 0) }
        XCTAssertLessThan(simd_distance(offset, P(0.15, 0, 0)), 1e-5)
    }

    func testOnlyWhatStaysBehindCanBeLandedOn() throws {
        let doc = PaintDocument(), edit = ModelEdit(doc)
        let old = doc.snapTarget
        defer { doc.snapTarget = old }
        doc.snapTarget = .points
        edit.mode = .vertex
        edit.select(0)
        edit.start(.move)
        let from = try XCTUnwrap(edit.snapSources.first)
        XCTAssertEqual(edit.snapSources.count, 1)
        let field = try XCTUnwrap(edit.snapField(flat))
        XCTAssertNil(field.hit(.zero, sources: [from], free: false, units: 1e-4) { $0 }, "Not on itself")
        doc.snapTarget = .grid
        XCTAssertNil(edit.snapField(flat))
    }

    // MARK: Repeating around an axis

    func testCopiesAroundAnAxis() {
        XCTAssertTrue(PaintCopy.all(mirror: [], around: nil, turns: 6).isEmpty)
        XCTAssertEqual(PaintCopy.all(mirror: [0, 1, 2], around: nil, turns: 6).count, 7)
        XCTAssertEqual(PaintCopy.all(mirror: [], around: 2, turns: 6).count, 5)
        XCTAssertEqual(PaintCopy.all(mirror: [0], around: 1, turns: 6).count, 11)
        XCTAssertEqual(PaintCopy.all(mirror: [0, 2], around: 1, turns: 2).count, 3, "Two mirrors already make the half turn")
    }

    func testCopiesKnowWhereTheyCameFrom() {
        let frame = MirrorFrame(center: P(1, 2, 3), rotation: simd_quatf(angle: 0.7, axis: simd_normalize(P(1, 2, 0.5))))
        let p = P(0.3, -0.8, 2)
        for copy in PaintCopy.all(mirror: [0], around: 2, turns: 5) {
            XCTAssertLessThan(simd_distance(frame.source(frame.point(p, copy), copy), p), 1e-4)
            XCTAssertLessThan(simd_distance(frame.sourceDirection(frame.direction(p, copy), copy), p), 1e-4)
        }
    }

    func testAStampRepeatsAroundTheMiddleOfAFace() {
        let (doc, image) = paintable()
        doc.radialAxis = 1
        doc.radialCount = 4
        strokeUV(doc, [SIMD2(9, 10)])
        XCTAssertEqual(painted(image), [SIMD2(9, 10), SIMD2(13, 9), SIMD2(14, 13), SIMD2(10, 14)])
        doc.performUndo()
        XCTAssertTrue(painted(image).isEmpty)
        strokeWorld(doc, front, [SIMD2(9, 10)])
        XCTAssertEqual(painted(image), [SIMD2(9, 10), SIMD2(13, 9), SIMD2(14, 13), SIMD2(10, 14)])
    }

    func testRadialGuideShowsEveryRepeat() {
        let (doc, _) = paintable()
        XCTAssertFalse(doc.repeatsPaint)
        doc.radialAxis = 2
        XCTAssertTrue(doc.repeatsPaint)
        let lines = RadialGuide.lines(doc.paintMesh, object: 0, frame: doc.mirrorFrame(0), axis: 2, turns: 8)
        XCTAssertEqual(lines.count, 2 + 2 * 8 + 2 * 96)
        doc.newModelProject()
        XCTAssertFalse(doc.repeatsPaint)
    }

    // MARK: Clone

    func testCloneCopiesPixelsOnTheTexture() {
        let (doc, image) = paintable()
        doc.tool = .clone
        XCTAssertTrue(doc.needsCloneSource)
        image.set(9, 9, red)
        image.set(10, 9, green)
        doc.setCloneSource(material: 0, texel: SIMD2(9, 9))
        XCTAssertFalse(doc.needsCloneSource)
        strokeUV(doc, [SIMD2(12, 12), SIMD2(13, 12), SIMD2(14, 12)])
        XCTAssertEqual(image.get(12, 12), red)
        XCTAssertEqual(image.get(13, 12), green)
        XCTAssertEqual(image.get(14, 12).w, 0, "Nothing there to copy")
        XCTAssertEqual(image.get(9, 9), red)
        // The next stroke keeps the distance, or starts at the source again.
        strokeUV(doc, [SIMD2(13, 12)])
        XCTAssertEqual(image.get(13, 12), green)
        doc.cloneAligned = false
        strokeUV(doc, [SIMD2(13, 14)])
        XCTAssertEqual(image.get(13, 14), red)
        doc.performUndo()
        XCTAssertEqual(image.get(13, 14).w, 0)
    }

    func testCloneNeverCopiesItsOwnStroke() {
        let (doc, image) = paintable()
        image.set(9, 9, red)
        doc.tool = .clone
        doc.setCloneSource(material: 0, texel: SIMD2(9, 9))
        strokeUV(doc, [SIMD2(10, 9), SIMD2(11, 9), SIMD2(12, 9)])
        XCTAssertEqual(painted(image), [SIMD2(9, 9), SIMD2(10, 9)])
    }

    func testCloneOntoAnotherSideOfTheModel() {
        let (doc, image) = paintable()
        for y in 9...11 { for x in 9...11 { image.set(x, y, SIMD4(UInt8(x * 20), UInt8(y * 20), 7, 255)) } }
        doc.tool = .clone
        doc.brushSize = 3
        doc.setCloneSource(material: 0, texel: SIMD2(10, 10), position: doc.positionMap(for: 0).positions[10 * 32 + 10])
        strokeWorld(doc, side, [SIMD2(18, 12)])
        for y in 0..<3 { for x in 0..<3 { XCTAssertEqual(image.get(17 + x, 11 + y), image.get(9 + x, 9 + y), "\(x) \(y)") } }
        XCTAssertEqual(painted(image).count, 18)
    }

    func testCloneTurnsFromOneSideToTheOther() {
        let up = CloneStart.turn(from: P(0, 0, -1), to: P(0, 0, 1)).act(P(0, 1, 0))
        XCTAssertLessThan(simd_distance(up, P(0, 1, 0)), 1e-5, "Up stays up from the back to the front")
        let turned = CloneStart.turn(from: P(1, 0, 0), to: P(0, 0, 1)).act(P(1, 0, 0))
        XCTAssertLessThan(simd_distance(turned, P(0, 0, 1)), 1e-5)
    }

    // MARK: Smudge and blur

    func testSmudgeDragsColorAlong() {
        for onModel in [false, true] {
            let (doc, image) = paintable()
            image.set(9, 9, red)
            doc.tool = .smudge
            doc.retouchStrength = 1
            let path = [SIMD2(9, 9), SIMD2(10, 9), SIMD2(11, 9)]
            if onModel { strokeWorld(doc, front, path) } else { strokeUV(doc, path) }
            XCTAssertEqual(painted(image), Set(path), "On the model: \(onModel)")
            XCTAssertEqual(image.get(11, 9), red)
            doc.performUndo()
            XCTAssertEqual(painted(image), [SIMD2(9, 9)])
        }
    }

    func testBlurSpreadsWithoutDarkening() {
        let (doc, image) = paintable()
        image.set(11, 11, red)
        doc.tool = .blur
        doc.retouchStrength = 1
        strokeUV(doc, [SIMD2(11, 11)])
        XCTAssertEqual(image.get(11, 11), SIMD4(200, 10, 20, 28))
        doc.performUndo()
        doc.activeMaterialObject.layers[0].lockAlpha = true
        strokeUV(doc, [SIMD2(11, 11), SIMD2(12, 11)])
        XCTAssertEqual(painted(image), [SIMD2(11, 11)], "Locked transparency stays")
        XCTAssertEqual(image.get(11, 11), red)
    }

    func testRetouchNeedsSomethingPainted() {
        let doc = PaintDocument()
        let m = doc.activeMaterialObject, layer = LayerNode.paint(name: "P", width: m.width, height: m.height)
        m.layers = [layer]
        m.baseSelected = false
        m.activeLayerID = layer.id
        doc.brush.channels = []
        for tool in [Tool.clone, .smudge, .blur] {
            doc.tool = tool
            XCTAssertEqual(doc.lastRetouch, tool)
            m.layers[0].images = [:]
            XCTAssertEqual(doc.paintBlockReason(), "There's nothing painted on this layer yet.")
            m.layers[0].images[.baseColor] = PixelImage(width: m.width, height: m.height)
            XCTAssertNil(doc.paintBlockReason(), "The brush's channels don't matter")
        }
        XCTAssertTrue(RadialAction.retouchFamily.isOn(doc))
        RadialAction.clone.perform(doc)
        XCTAssertEqual(doc.tool, .clone)
    }

    // MARK: Nodes

    func testPartMaskCoversTheChosenObject() throws {
        let (doc, _) = paintable()
        let mesh = doc.paintMesh, item = mesh.objects[0]
        XCTAssertEqual(PartMask.choices(.object, in: mesh).map(\.value), [item.id.uuidString])
        let mask = try XCTUnwrap(PartMask(kind: .object, part: item.id.uuidString).bake(mesh, material: 0, width: 32, height: 32))
        let map = doc.positionMap(for: 0)
        for i in mask.indices where map.drawn[i] { XCTAssertEqual(mask[i], 255) }
        XCTAssertEqual(mask[0], 0)
        XCTAssertNil(PartMask(kind: .object, part: "gone").bake(mesh, material: 0, width: 32, height: 32))
    }

    func testFramesHoldTheirNodes() throws {
        var graph = NodeGraph.empty()
        let a = graph.add(.value, at: SIMD2(1000, 1000)), b = graph.add(.color, at: SIMD2(1400, 1200))
        let made = try XCTUnwrap(NodeFrame.add(around: [a, b], in: graph))
        let frame = try XCTUnwrap(made.graph.node(made.id))
        XCTAssertEqual(NodeFrame.members(frame, in: made.graph), [a, b])
        let title = NodeFrame.titleRect(frame)
        XCTAssertEqual(NodeGeometry.node(at: CGPoint(x: title.midX, y: title.midY), in: made.graph), made.id)
        let box = NodeGeometry.rect(frame)
        XCTAssertNil(NodeGeometry.node(at: CGPoint(x: box.minX + 6, y: box.maxY - 6), in: made.graph), "Inside it's empty canvas")
        XCTAssertNil(NodeFrame.add(around: [], in: graph))
    }

    // MARK: Start screen

    func testProjectPictureShowsTheModel() {
        let (doc, image) = paintable()
        for y in 0..<32 { for x in 0..<32 { image.set(x, y, red) } }
        let spots = ProjectPicture.trace(doc.paintMesh, width: 64, height: 48)
        XCTAssertNil(spots[0])
        XCTAssertNotNil(spots[24 * 64 + 32])
        let bytes = ProjectPicture.bytes(spots, materials: doc.materials)
        XCTAssertEqual(bytes.count, 64 * 48 * 4)
        let i = (24 * 64 + 32) * 4
        XCTAssertGreaterThan(bytes[i], bytes[i + 1], "The paint shows")
        XCTAssertNotNil(ProjectPicture.image(bytes, width: 64, height: 48))
    }

    func testRecentProjectsAreNewestFirst() throws {
        let files = ["One", "Two"].map { folder.appendingPathComponent($0 + ".pxpaint") }
        for f in files { try Data([1]).write(to: f) }
        let one = try XCTUnwrap(RecentProjects.note(files[0]))
        XCTAssertNotNil(RecentProjects.note(files[1]))
        XCTAssertEqual(RecentProjects.load().map(\.name), ["Two", "One"])
        XCTAssertEqual(RecentProjects.note(files[0]), one, "The same file stays the same entry")
        let list = RecentProjects.load()
        XCTAssertEqual(list.map(\.name), ["One", "Two"])
        XCTAssertEqual(RecentProjects.url(list[0])?.lastPathComponent, "One.pxpaint")
        RecentProjects.forget(one)
        XCTAssertEqual(RecentProjects.load().map(\.name), ["Two"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: files[0].path), "The project itself stays")
    }

    // MARK: Reference picture

    private func picture() throws -> Data {
        try XCTUnwrap(ProjectPicture.image([255, 0, 0, 255, 0, 0, 255, 255], width: 2, height: 1)?.pngData())
    }

    func testReferenceIsSavedWithTheProject() throws {
        let (doc, _) = paintable()
        doc.setReference(try picture())
        doc.reference?.place = ReferencePicture.Place(x: 0.7, y: 0.6, width: 200, opacity: 0.5, pinned: true)
        XCTAssertTrue(doc.referenceShown)
        XCTAssertEqual(doc.reference?.color(0.25, 0.5), RGB8(255, 0, 0))
        XCTAssertEqual(doc.reference?.color(0.75, 0.5), RGB8(0, 0, 255))
        XCTAssertNil(doc.reference?.color(1.2, 0.5))
        var snap = ProjectFile.snapshot(doc)
        let id = UUID()
        snap.manifest.session = ProjectFile.SessionRec(project: id, unsaved: true)
        let back = try ProjectFile.decode(ProjectFile.encode(snap))
        XCTAssertEqual(back.reference?.data, doc.reference?.data)
        XCTAssertEqual(back.reference?.place, doc.reference?.place)
        XCTAssertTrue(back.referenceShown)
        XCTAssertEqual(back.session?.project, id)
        XCTAssertEqual(back.session?.unsaved, true)
    }

    func testReferenceCardStaysOnScreen() {
        let room = CGSize(width: 1000, height: 800)
        let place = ReferencePicture.Place(x: 0.5, y: 0.5, width: 300)
        let size = ReferenceCard.size(place, ratio: 0.5, in: room)
        XCTAssertEqual(size, CGSize(width: 300, height: 150))
        let away = ReferenceCard.moved(place, by: CGSize(width: 5000, height: -5000), size: size, in: room)
        XCTAssertLessThan(away.x * room.width + size.width / 2, room.width)
        XCTAssertGreaterThan(away.y * room.height - size.height / 2, 0)
        let pulled = ReferenceCard.pulled(place, by: CGSize(width: 100, height: 50), ratio: 0.5, in: room)
        XCTAssertEqual(pulled.width, 400, accuracy: 0.01)
        XCTAssertEqual(pulled.x * room.width - 200, 350, accuracy: 0.01, "The left edge stays")
    }

    // MARK: Library

    func testLibraryStarsRenamesAndDeletes() throws {
        LibraryFavorites.store = try XCTUnwrap(UserDefaults(suiteName: "library.test." + UUID().uuidString))
        let doc = PaintDocument()
        let old = doc.userPalettes
        defer { PaletteStore.save(old) }
        let mine = Palette(name: "Mine", colors: [RGB8(1, 2, 3)])
        doc.userPalettes = [mine]
        XCTAssertEqual(try doc.libraryItems(.palettes).first?.name, "Mine", "Your own come before the app's")
        let builtIn = try XCTUnwrap(doc.libraryItems(.palettes).last)
        XCTAssertTrue(builtIn.builtIn)
        doc.setFavorite(builtIn, true)
        XCTAssertEqual(try doc.libraryItems(.palettes).first?.name, builtIn.name)
        try doc.rename(builtIn, to: "Other")
        XCTAssertFalse(try doc.libraryItems(.palettes).contains { $0.name == "Other" })
        try doc.rename(.palette(mine), to: "  Yours ")
        XCTAssertEqual(doc.userPalettes.map(\.name), ["Yours"])
        doc.activePaletteID = mine.id
        try doc.delete(.palette(doc.userPalettes[0]))
        XCTAssertTrue(doc.userPalettes.isEmpty)
        XCTAssertNil(doc.activePaletteID)
        for tab in LibraryTab.allCases {
            let ids = try doc.libraryItems(tab).map(\.id)
            XCTAssertEqual(Set(ids).count, ids.count, tab.title)
        }
    }

    func testRenamedMaterialKeepsItsStar() throws {
        let doc = PaintDocument(), m = doc.activeMaterialObject
        let group = LayerNode.group(name: "G", children: [LayerNode.paint(name: "Paint", width: m.width, height: m.height)])
        try SmartMaterial.save(ProjectFile.snapshot(doc, preset: group), named: "Stone", in: folder)
        let saved = try XCTUnwrap(SmartMaterial.list(in: folder).first)
        saved.favorite = true
        try saved.rename(to: "Rock/Moss")
        let list = try SmartMaterial.list(in: folder)
        XCTAssertEqual(list.map(\.name), ["Rock-Moss"])
        XCTAssertTrue(list[0].favorite)
        list[0].favorite = false
    }
}
