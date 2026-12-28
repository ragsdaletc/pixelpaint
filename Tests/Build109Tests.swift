import UIKit
import XCTest
import simd
@testable import PixelPaint

final class Build109Tests: XCTestCase {
    // MARK: Wheel

    func testEveryToolOfAModeIsOnItsWheelOrInASubmenu() {
        let expected: [RingSet: [RingAction]] = [
            .object: [.join,.group,.toMesh,.points,.origin,.isolate,.duplicate,.delete,.curve,.lathe,.byMaterial],
            .vertex: [.merge,.slide,.grow,.shrink,.linked,.delete,.invert],
            .edge: [.extrude,.bevel,.cut,.subdivide,.bridge,.fill,.dissolve,.sharp,.soften,.loop,.ring,.boundary,.linked,.grow,.shrink],
            .face: [.inset,.knife,.separate,.triangulate,.quad,.recalculate,.flip,.flat3D,.smooth,.hideFaces,.unhide,.byNormal],
            .island: [.stack,.pack,.smart,.unwrap,.view,.mark,.unmark,.stitch,.split,.stretchU,.right90,.spaceV,.square,.alignment,.fit],
        ]
        for (page, tools) in expected {
            XCTAssertEqual(tools.filter { !page.choices.contains($0) },[],"\(page)")
        }
        for page in RingSet.uv { XCTAssertEqual(page.defaults,RingSet.island.defaults) }
    }

    func testSubmenusAreSmallAndNeverLoop() {
        for page in RingSet.allCases {
            for action in page.choices {
                let inside = page.children(action)
                XCTAssertLessThanOrEqual(inside.count,10,"\(page) \(action)")
                XCTAssertEqual(Set(inside).count,inside.count)
                XCTAssertFalse(inside.contains(action))
            }
        }
    }

    func testEveryIconExists() {
        for action in RingAction.allCases { XCTAssertNotNil(UIImage(systemName:action.icon),"\(action)") }
        for action in RadialAction.allCases { XCTAssertNotNil(UIImage(systemName:action.icon),"\(action)") }
    }

    func testAddingFillsTheFirstGapOnly() {
        var slots: [RadialAction?] = RadialAction.defaults
        XCTAssertEqual(Wheel.adding(.undo,to:slots),slots,"A full wheel stays as it is")
        slots[2] = nil
        slots[5] = nil
        let next = Wheel.adding(.undo,to:slots)
        XCTAssertEqual(next[2],.undo)
        XCTAssertNil(next[5])
        XCTAssertEqual(Wheel.adding(.brush,to:slots),slots,"A tool is never on the wheel twice")
    }

    func testAnEmptyPlaceDoesNothing() {
        let layout = RadialLayout(center:CGPoint(x:300,y:300),count:8,bounds:CGRect(x:0,y:0,width:600,height:600),radius:102,slot:46)
        var items: [RingButton?] = (0..<8).map { RingButton(title:String($0),icon:"cube",run:{}) }
        items[2] = nil
        let ring = CompactRing(input:RingInput(),layout:layout,items:items,center:RingButton(title:"",icon:"",run:{}),dismiss:{})
        XCTAssertNil(ring.target(layout.slotCenters[2]))
        XCTAssertEqual(ring.target(layout.slotCenters[3])?.title,"3")
    }

    @MainActor func testCustomizerOpensOnTheWheelInUse() {
        let doc = cube()
        let edit = ModelEdit(doc)
        doc.currentEditor = edit
        XCTAssertEqual(RadialEditor.page(.model,doc),.object)
        edit.select(0)
        edit.switchEditing()
        XCTAssertEqual(RadialEditor.page(.model,doc),.vertex)
        XCTAssertNil(RadialEditor.page(.paint,doc))
        withExtendedLifetime(edit) {}
    }

    func testDeletingSeveralObjectsIsOneUndo() {
        let doc = cube()
        doc.changeScene { $0.duplicate(0) }
        doc.changeScene { $0.duplicate(0) }
        let ids = doc.mesh.objects.map(\.id)
        let edit = ModelEdit(doc)
        edit.deleteObjects([0,2])
        XCTAssertEqual(doc.mesh.objects.map(\.id),[ids[1]])
        doc.performUndo()
        XCTAssertEqual(doc.mesh.objects.map(\.id),ids)
    }

    // MARK: Mix node

    func testMixIsNotOfferedButStillWorks() {
        for slice in WheelSlice.allCases {
            let items = NodeWheel.items(slice,hasOutput:true,blocked:[],custom:[],wire:nil)
            XCTAssertFalse(items.contains(.kind(.colorLerp)))
        }
        XCTAssertTrue(NodeLocation.matches("mix",in:WheelItem.kind(.blend).searchTerms))
        var graph = NodeGraph.empty()
        let id = graph.add(.colorLerp,at:.zero)
        XCTAssertEqual(graph.node(id)?.spec.inputs.count,3)
    }

    // MARK: Mirror

    private func cube(size: Int = 32) -> PaintDocument {
        let doc = PaintDocument()
        doc.load(mesh:.sampleCube(),name:"Cube",width:size,height:size)
        doc.brushSize = 1
        doc.pressureMode = .off
        return doc
    }

    /// Two half-meter-radius cubes side by side: the second moved 3 along X. Same UVs, own material.
    private func twoCubes() -> PaintDocument {
        let one = MeshData.sampleCube()
        var mesh = one
        let n = one.vertices.count, t = one.indices.count
        mesh.vertices += one.vertices.map { var v = $0; v.position.x += 3; return v }
        mesh.indices += one.indices.map { $0 + UInt32(n) }
        mesh.submeshes = [Submesh(indexStart:0,indexCount:t,materialIndex:0),Submesh(indexStart:t,indexCount:t,materialIndex:1)]
        mesh.materialNames = ["a","b"]
        mesh.quads = []
        mesh.objects = [SceneItem(name:"a",vertices:0..<n,indices:0..<t),SceneItem(name:"b",vertices:n..<2*n,indices:t..<2*t)]
        let doc = PaintDocument()
        doc.load(mesh:mesh,name:"Two",width:32,height:32)
        doc.brushSize = 1
        doc.pressureMode = .off
        return doc
    }

    private func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ line: UInt = #line) {
        XCTAssertLessThan(simd_length(a-b),1e-4,"\(a) \(b)",line:line)
    }

    func testAxesAreNamedLikeTheModelView() {
        let frame = MirrorFrame(center:.zero)
        close(frame.point(SIMD3(1,2,3),[0]),SIMD3(-1,2,3))
        close(frame.point(SIMD3(1,2,3),[1]),SIMD3(1,2,-3))
        close(frame.point(SIMD3(1,2,3),[2]),SIMD3(1,-2,3))
        close(frame.point(SIMD3(1,2,3),[0,1,2]),SIMD3(-1,-2,-3))
    }

    func testEachObjectMirrorsAroundItself() {
        let doc = twoCubes()
        close(doc.mirrorFrame(0).center,.zero)
        close(doc.mirrorFrame(1).center,SIMD3(3,0,0))
        doc.mirrorOffset = SIMD3(0.5,1,2)
        close(doc.mirrorFrame(1).center,SIMD3(3.5,2,-1))
        doc.mirrorOffset = .zero
        close(doc.mirrorFrame(1).center,SIMD3(3,0,0))
    }

    func testOriginAndRotationComeFromTheObject() {
        let doc = twoCubes()
        let turn = simd_quatf(angle:.pi/2,axis:SIMD3(0,1,0))
        doc.changeScene {
            $0.mesh.objects[1].origin = SIMD3(2.5,0,0)
            $0.mesh.objects[1].orientation = turn.vector
        }
        close(doc.mirrorFrame(1).center,SIMD3(3,0,0))
        doc.mirrorAround = .origin
        close(doc.mirrorFrame(1).center,SIMD3(2.5,0,0))
        close(doc.mirrorFrame(1).axes[0],turn.act(SIMD3(1,0,0)))
        close(doc.mirrorFrame(0).center,.zero)
    }

    private func hit(_ doc: PaintDocument, _ object: Int, _ x: Int, _ y: Int) -> PickHit {
        let pm = doc.positionMap(for:object)
        return PickHit(objectIndex:object,material:object,uv:SIMD2((Float(x)+0.5)/32,(Float(y)+0.5)/32),position:pm.positions[y*32+x])
    }

    func testPaintingInThe3DViewMirrorsOnTheObjectUnderTheBrush() {
        let doc = twoCubes()
        let camera = CameraBasis(eye:SIMD3(1.5,0,20),right:SIMD3(1,0,0),up:SIMD3(0,1,0),forward:SIMD3(0,0,-1))
        // The front face covers texels 8...15 both ways, so x = 9 and x = 14 are a pair.
        doc.mirrorX = true
        XCTAssertEqual(doc.painter.previewStampWorld(hit:hit(doc,1,9,10),camera:camera),[1:[SIMD2(9,10),SIMD2(14,10)]])
        XCTAssertEqual(doc.mirrorObject,doc.mesh.objects[1].id)
        XCTAssertEqual(doc.mirrorTarget,1)
        doc.mirrorX = false
        doc.mirrorZ = true
        XCTAssertEqual(doc.painter.previewStampWorld(hit:hit(doc,0,9,10),camera:camera),[0:[SIMD2(9,10),SIMD2(9,13)]])
        doc.mirrorX = true
        XCTAssertEqual(doc.painter.previewStampWorld(hit:hit(doc,0,9,10),camera:camera)[0]?.count,4)
    }

    private func painted(_ doc: PaintDocument, _ m: Int) -> Set<SIMD2<Int>> {
        guard let image = doc.materials[m].activeLayer?.images[.baseColor] else { return [] }
        var found = Set<SIMD2<Int>>()
        for y in 0..<image.height { for x in 0..<image.width where image.get(x,y).w > 0 { found.insert(SIMD2(x,y)) } }
        return found
    }

    private func stroke(_ doc: PaintDocument, _ body: (Painter) -> Bool) -> Bool {
        for m in doc.materials {
            let layer = LayerNode.paint(name:"P",width:m.width,height:m.height)
            m.layers = [layer]
            m.baseSelected = false
            m.activeLayerID = layer.id
            m.editingMask = false
        }
        doc.painter.beginStroke()
        defer { doc.painter.endStroke() }
        return body(doc.painter)
    }

    func testIslandFillMirrorsToTheOppositeSide() {
        // The sample cube is one connected island; pull every face's UVs in so each is its own.
        var mesh = MeshData.sampleCube()
        for group in Dictionary(grouping:mesh.vertices.indices,by:{ mesh.vertices[$0].normal }).values {
            let middle = group.reduce(SIMD2<Float>.zero) { $0 + mesh.vertices[$1].uv } / Float(group.count)
            for i in group { mesh.vertices[i].uv = middle + (mesh.vertices[i].uv - middle) * 0.75 }
        }
        let doc = PaintDocument()
        doc.load(mesh:mesh,name:"Cube",width:32,height:32)
        doc.tool = .islandFill
        doc.mirrorX = false
        // Left (texels 0...7) and right (16...23) are opposite across X.
        XCTAssertTrue(stroke(doc) { $0.fillIsland(material:0,x:3,y:11) })
        let left = painted(doc,0)
        XCTAssertTrue(left.contains(SIMD2(3,11)))
        XCTAssertFalse(left.contains(SIMD2(20,11)))
        doc.mirrorX = true
        XCTAssertTrue(stroke(doc) { $0.fillIsland(material:0,x:3,y:11) })
        let both = painted(doc,0)
        XCTAssertTrue(both.isSuperset(of:left))
        XCTAssertTrue(both.contains(SIMD2(20,11)))
        XCTAssertFalse(both.contains(SIMD2(11,11)),"Front")
    }

    func testBucketFillMirrors() {
        let doc = twoCubes()
        doc.tool = .fill
        doc.fillAllLayers = false
        doc.fillContiguous = true
        doc.mirrorX = true
        // A wall of paint down the middle of the front face separates its halves.
        XCTAssertTrue(stroke(doc) { painter in
            let image = doc.materials[1].ensureImage(layerID:doc.materials[1].activeLayerID!,channel:.baseColor)!
            for y in 0..<32 { for x in 0..<32 where !((9...10).contains(x) || (13...14).contains(x)) || !(9...14).contains(y) {
                image.set(x,y,SIMD4(1,2,3,255))
            } }
            return painter.fill(material:1,x:9,y:10,hit:self.hit(doc,1,9,10))
        })
        XCTAssertEqual(doc.materials[1].activeLayer?.images[.baseColor]?.get(14,12).w,255)
        XCTAssertTrue(painted(doc,0).isEmpty,"The other cube isn't touched")
    }

    func testTriangleFillMirrorsAndSkipsHiddenOrMissingSides() throws {
        let doc = cube()
        let mesh = doc.paintMesh
        // Triangles 6 and 7 are the left face, 2 and 3 the right one.
        let twin = try XCTUnwrap(TriangleFill.mirrored(6,in:mesh,doc.mirrorFrame(0),[0],among:doc.paintableRanges()))
        XCTAssertTrue([2,3].contains(twin.triangle))
        doc.tool = .triangleFill
        doc.mirrorX = true
        XCTAssertTrue(stroke(doc) { $0.fillTriangles(material:0,[6,7]) })
        XCTAssertTrue(painted(doc,0).contains { $0.x >= 16 && $0.x < 24 })
        doc.mirrorOffset.x = 0.3
        XCTAssertNil(TriangleFill.mirrored(6,in:mesh,doc.mirrorFrame(0),[0],among:doc.paintableRanges()))
        XCTAssertTrue(stroke(doc) { $0.fillTriangles(material:0,[6,7]) },"The touched side still fills")
        XCTAssertFalse(painted(doc,0).contains { $0.x >= 16 && $0.x < 24 })
    }

    func testGuideFollowsTheSurface() {
        let doc = cube()
        let guide = MirrorGuide(doc.paintMesh,object:0,frame:doc.mirrorFrame(0),axis:0)
        XCTAssertFalse(guide.contour.isEmpty)
        XCTAssertTrue(guide.contour.count.isMultiple(of:2))
        XCTAssertTrue(guide.contour.allSatisfy { abs($0.x) < 1e-5 && abs(max(abs($0.y),abs($0.z)) - 0.5) < 1e-5 })
        XCTAssertEqual(guide.outline.count,8)
        XCTAssertEqual(guide.plane.count,6)
        // Off the mesh there is still a plane to see, but no line on the surface.
        doc.mirrorOffset.x = 2
        let outside = MirrorGuide(doc.paintMesh,object:0,frame:doc.mirrorFrame(0),axis:0)
        XCTAssertTrue(outside.contour.isEmpty)
        XCTAssertEqual(outside.plane.count,6)
    }
}
