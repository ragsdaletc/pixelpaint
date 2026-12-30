import SwiftUI
import XCTest
import simd
@testable import PixelPaint

final class Build110Tests: XCTestCase {
    /// The sample cube with every face its own small island, placed by `spots` (one per face).
    private func editor(_ spots: [UVPoint]) -> UVEditor {
        var mesh = MeshData.sampleCube()
        for (face,start) in stride(from:0,to:36,by:6).enumerated() {
            let ids = Set(mesh.indices[start..<start+6].map(Int.init))
            let low = ids.reduce(UVPoint(repeating:.infinity)) { simd_min($0,mesh.vertices[$1].uv) }
            for i in ids { mesh.vertices[i].uv = spots[face]+(mesh.vertices[i].uv-low)*0.4 }
        }
        let doc = PaintDocument()
        doc.load(mesh:mesh,name:"Cube",width:64,height:64)
        let editor = UVEditor(doc)
        editor.mode = .island
        return editor
    }
    private let spots: [UVPoint] = [[0.05,0.1],[0.2,0.3],[0.7,0.15],[0.05,0.8],[0.3,0.8],[0.6,0.8]]

    private func low(_ e: UVEditor, _ face: Int) -> UVPoint {
        (face*6..<face*6+6).reduce(UVPoint(repeating:.infinity)) { simd_min($0,e.uv[$1]) }
    }
    private func size(_ e: UVEditor, _ face: Int) -> UVPoint {
        (face*6..<face*6+6).reduce(UVPoint(repeating:-.infinity)) { simd_max($0,e.uv[$1]) } - low(e,face)
    }
    private func pick(_ e: UVEditor, _ faces: [Int]) {
        e.choose(Set(faces.map { e.key($0*6) }))
        XCTAssertEqual(e.affected.count,faces.count*6)
    }

    func testAlignMovesWholeIslands() {
        let e = editor(spots)
        pick(e,[0,1,2])
        let before = e.uv
        e.align(1)
        for face in 0...2 {
            XCTAssertEqual(low(e,face).y,(0.1+0.3+0.15)/3,accuracy:1e-5)
            XCTAssertEqual(low(e,face).x,spots[face].x,accuracy:1e-5)
            XCTAssertEqual(size(e,face).y,0.1,accuracy:1e-5,"Not squashed")
        }
        XCTAssertEqual(low(e,3).y,0.8,accuracy:1e-5,"Not selected")
        e.history(false)
        XCTAssertEqual(e.uv,before)
    }

    func testAlignLinesUpWithAPinnedIsland() {
        let e = editor(spots)
        pick(e,[1])
        e.commit(pins:e.affected)
        pick(e,[0,1,2])
        e.align(1)
        for face in 0...2 { XCTAssertEqual(low(e,face).y,0.3,accuracy:1e-5) }
    }

    func testDistributeMakesEqualGaps() {
        let e = editor(spots)
        pick(e,[0,1,2])
        e.arrange(.distribute(0))
        XCTAssertEqual(low(e,0).x,0.05,accuracy:1e-5)
        XCTAssertEqual(low(e,2).x,0.7,accuracy:1e-5)
        XCTAssertEqual(low(e,1).x,0.375,accuracy:1e-5)
        XCTAssertEqual(size(e,1).x,0.1,accuracy:1e-5)
        XCTAssertEqual(low(e,1).y,0.3,accuracy:1e-5)
    }

    func testTooFewIslandsAndStraightenChangeNothing() {
        let e = editor(spots)
        pick(e,[0])
        let before = e.uv
        e.align(0)
        XCTAssertEqual(e.uv,before)
        pick(e,[0,1])
        e.arrange(.distribute(0))
        XCTAssertEqual(e.uv,before)
        e.align(nil)
        XCTAssertEqual(e.uv,before)
    }

    // MARK: Selection, view and isolation

    func testAPencilTapThatSlidesIsStillATap() {
        XCTAssertTrue(RegionStroke(tool:.box,radius:0,points:[CGPoint(x:100,y:100),CGPoint(x:112,y:95)]).isTap)
        XCTAssertFalse(RegionStroke(tool:.lasso,radius:0,points:[CGPoint(x:0,y:0),CGPoint(x:60,y:0),CGPoint(x:0,y:2)]).isTap)
    }

    func testEmptyTapClearsInEverySelectionMode() {
        let doc = PaintDocument(), model = ModelEdit(doc), uv = UVEditor(doc)
        for op in SelectionOp.allCases {
            model.selection = [0]
            model.selectionOp = op
            model.tapSelection(nil)
            XCTAssertTrue(model.selection.isEmpty,"\(op)")
            uv.model.selectionOp = .replace
            uv.tap(0)
            XCTAssertFalse(uv.selected.isEmpty)
            uv.model.selectionOp = op
            uv.tap(nil)
            XCTAssertTrue(uv.selected.isEmpty,"\(op)")
        }
    }

    func testIsolateHidesChildrenButAGroupKeepsItsContents() {
        let doc = PaintDocument()
        doc.changeScene { $0.duplicate(0) }
        doc.changeScene { $0.duplicate(0) }
        doc.changeScene { $0.mesh.objects[1].parent = $0.mesh.objects[0].id }
        doc.isolated = [doc.mesh.objects[0].id]
        XCTAssertEqual((0..<3).map(doc.objectVisible),[true,false,false])
        doc.isolated = [doc.mesh.objects[1].id]
        XCTAssertEqual((0..<3).map(doc.objectVisible),[false,true,false])
        doc.isolated = nil
        doc.changeScene { $0.group([0,2]) }
        let group = doc.mesh.objects.firstIndex { $0.group }!
        doc.isolated = [doc.mesh.objects[group].id]
        XCTAssertTrue((0..<3).allSatisfy(doc.objectVisible))
    }

    // MARK: Shapes on the model

    /// Looks straight at the sample cube's front face, which covers texels 8...15 both ways.
    private func front(_ parallel: Bool) -> ShapeCamera {
        ShapeCamera(camera:CameraBasis(eye:[0,0,4],right:[1,0,0],up:[0,1,0],forward:[0,0,-1]),parallel:parallel)
    }
    private func paintable() -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh:.sampleCube(),name:"Cube",width:32,height:32)
        let m = doc.materials[0], layer = LayerNode.paint(name:"P",width:32,height:32)
        m.layers = [layer]
        m.baseSelected = false
        m.activeLayerID = layer.id
        doc.brushSize = 1
        return doc
    }
    private func painted(_ doc: PaintDocument) -> Set<SIMD2<Int>> {
        guard let image = doc.materials[0].activeLayer?.images[.baseColor] else { return [] }
        var found = Set<SIMD2<Int>>()
        for y in 0..<32 { for x in 0..<32 where image.get(x,y).w > 0 { found.insert(SIMD2(x,y)) } }
        return found
    }
    private func world(_ doc: PaintDocument, _ t: SIMD2<Int>) -> SIMD3<Float> { doc.positionMap(for:0).positions[t.y*32+t.x] }

    private func drawOnModel(_ doc: PaintDocument, _ kind: ShapeKind, _ a: SIMD2<Int>, to targets: [SIMD3<Float>],
                             filled: Bool = false, parallel: Bool = false) {
        let view = front(parallel)
        let hit = PickHit(objectIndex:0,material:0,uv:(SIMD2(Float(a.x),Float(a.y))+0.5)/32,position:world(doc,a))
        // From the front only the front face is in sight.
        XCTAssertTrue(doc.painter.beginShape(on:hit,view:view) { p,_ in p.z > 0.499 })
        for p in targets {
            doc.painter.updateShape(kind:kind,origin:parallel ? SIMD3(p.x,p.y,4) : view.camera.eye,ray:view.ray(to:p),filled:filled) { _ in nil }
        }
        doc.painter.endStroke()
    }

    func testShapesOnAFaceMatchTheUVView() {
        for kind in [ShapeKind.line,.rect,.ellipse,.triangle,.polygon] {
            for filled in [false,true] {
                for parallel in [false,true] {
                    let flat = paintable(), solid = paintable()
                    flat.painter.beginShape()
                    flat.painter.updateShape(material:0,kind:kind,from:SIMD2(9,9),to:SIMD2(14,13),filled:filled)
                    flat.painter.endStroke()
                    drawOnModel(solid,kind,SIMD2(9,9),to:[world(solid,SIMD2(12,15)),world(solid,SIMD2(14,13))],filled:filled,parallel:parallel)
                    XCTAssertFalse(painted(flat).isEmpty)
                    XCTAssertEqual(painted(solid),painted(flat),"\(kind) filled \(filled) parallel \(parallel)")
                }
            }
        }
    }

    func testShapeOnTheModelIsOneUndoAndCanRunOffTheEdge() {
        let doc = paintable()
        drawOnModel(doc,.rect,SIMD2(12,12),to:[SIMD3(3,-3,0.5)],filled:true)
        XCTAssertEqual(painted(doc).filter { $0.x < 16 && $0.y < 16 }.count,16,"The bottom right quarter of the face")
        doc.performUndo()
        XCTAssertTrue(painted(doc).isEmpty)
    }

    func testShapesOnTheModelMirror() {
        let doc = paintable()
        doc.mirrorX = true
        drawOnModel(doc,.line,SIMD2(9,9),to:[world(doc,SIMD2(9,12))])
        XCTAssertEqual(painted(doc),Set((9...12).flatMap { y -> [SIMD2<Int>] in [SIMD2(9,y),SIMD2(14,y)] }))
    }

    func testOutlineReachesTexelsOnOtherFaces() {
        let doc = paintable()
        let hit = PickHit(objectIndex:0,material:0,uv:SIMD2(15.5,10.5)/32,position:world(doc,SIMD2(15,10)))
        let view = front(false)
        XCTAssertTrue(doc.painter.beginShape(on:hit,view:view) { p,_ in p.z > 0.499 })
        // Pretend the camera sees one texel of the right face past the edge.
        doc.painter.updateShape(kind:.line,origin:view.camera.eye,ray:view.ray(to:SIMD3(0.8,world(doc,SIMD2(15,10)).y,0.5)),filled:false) { p in
            p.x > 0.5 ? PickHit(objectIndex:0,material:0,uv:SIMD2(20.5,10.5)/32,position:self.world(doc,SIMD2(20,10))) : nil
        }
        doc.painter.endStroke()
        XCTAssertEqual(painted(doc),[SIMD2(15,10),SIMD2(20,10)])
    }

    func testSheetFollowsSkewedTexels() throws {
        let plane = try XCTUnwrap(ShapePlane([SIMD3(0,0,0),SIMD3(1,0,0),SIMD3(0.5,1,0)],[SIMD2(2,3),SIMD2(6,3),SIMD2(2,7)]))
        let p = plane.point(SIMD2(4,5))
        XCTAssertLessThan(simd_length(p-SIMD3(0.75,0.5,0)),1e-5)
        let back = try XCTUnwrap(plane.texel(SIMD3(p.x,p.y,5),SIMD3(0,0,-1),bothWays:false))
        XCTAssertLessThan(simd_length(back-SIMD2(4,5)),1e-4)
        XCTAssertNil(plane.texel(SIMD3(p.x,p.y,5),SIMD3(0,0,1),bothWays:false),"Behind the eye")
        XCTAssertNil(ShapePlane([.zero,SIMD3(1,0,0),SIMD3(0,1,0)],[.zero,.zero,.zero]))
    }

    // MARK: Top bar

    func testPaintBarFitsAnIPadWithoutScrolling() {
        let doc = paintable()
        for tool in [Tool.brush,.fill,.rect,.polygon] {
            doc.tool = tool
            for width in [1032,1376] as [CGFloat] {
                let bar = ToolbarView(doc:doc,importMode:.constant(nil),onSaveProject:{ _ in },modeling:.constant(.paint))
                let host = UIHostingController(rootView:bar)
                let size = host.sizeThatFits(in:CGSize(width:width,height:100))
                XCTAssertLessThanOrEqual(size.width,width+0.5,"\(tool) \(width)")
            }
        }
    }

    func testVertexModeStillMovesPoints() {
        let e = editor(spots)
        e.mode = .face
        e.choose([e.key(0)])
        e.align(0)
        XCTAssertEqual(size(e,0).x,0,accuracy:1e-5)
    }
}
