import XCTest
import Metal
import simd
@testable import PixelPaint

final class Build99Tests:XCTestCase {
    // Two triangles use identical UVs. A separate set of vertices creates a
    // UV seam on the left edge where an optional wall meets the first triangle.
    private func fixture(wall:Float? = nil,roof:Bool = false)->MeshData {
        var mesh = MeshData()
        func add(_ x:Float,_ y:Float,_ z:Float,_ uv:SIMD2<Float>) {
            mesh.indices.append(UInt32(mesh.vertices.count))
            mesh.vertices.append(Vertex(position:[x,y,z],normal:[0,0,1],uv:uv))
        }
        for x:Float in [-1,0] {
            add(x,-1,0.5,[0,0])
            add(x+1,-1,0.5,[1,0])
            add(x,1,0.5,[0,1])
        }
        if let wall {
            add(-1,-1,0.5,[1,1])
            add(-1,1,0.5,[1,0])
            add(-1,-1,wall,[0,1])
        }
        mesh.objects = [SceneItem(name:"Pair",vertices:mesh.vertices.indices,indices:mesh.indices.indices)]
        if roof {
            let start = mesh.vertices.count
            add(-1.2,-1.1,0.6,[0,0])
            add(-0.4,-1.1,0.6,[0,0])
            add(-1.2,0,0.6,[0,0])
            add(-0.4,0,0.6,[0,0])
            add(-1.2,0,0.6,[0,0])
            add(-0.4,-1.1,0.6,[0,0])
            mesh.objects.append(SceneItem(name:"Roof",vertices:start..<start+6,indices:start..<start+6))
        }
        mesh.submeshes = mesh.objects.map { Submesh(indexStart:$0.indices.lowerBound,indexCount:$0.indices.count,materialIndex:0) }
        return mesh
    }

    private func scene(_ mesh:MeshData,_ kind:NodeKind)throws -> MTLBuffer {
        let words = SurfaceAnalysis.words(mesh,curvature:kind == .curvature,ao:kind == .ambientOcclusion,resolution:96)
        return try XCTUnwrap(SurfaceAnalysis.buffer(words,device:GPU.shared.device))
    }

    private func sample(_ mesh:MeshData,_ kind:NodeKind,_ socket:String = "Value",radius:Float = 20,strength:Float = 1)throws -> [UInt8] {
        var g = NodeGraph.empty()
        let id = g.add(kind,at:.zero)
        let index = try XCTUnwrap(g.nodes.firstIndex(where:{ $0.id == id }))
        if kind == .curvature { g.nodes[index].params["radius"] = .float(radius) }
        else { g.nodes[index].params["strength"] = .float(strength) }
        let s = try XCTUnwrap(SurfaceGraph(g.expandedForEvaluation(),texture:{ _ in nil }))
        let program = SurfaceProgram()
        try program.inspect(s,NodeInspect(layer:UUID(),node:id,socket:socket))
        XCTAssertEqual(program.analysisKinds,[kind])
        return try renderSurfacePixels(program,mesh:mesh,scene:scene(mesh,kind))
    }

    func testConvexAndConcaveAcrossSeamWithStackedUVs() throws {
        for height:Float in [0,1] {
            let mesh = fixture(wall:height)
            let signed = try sample(mesh,.curvature)
            XCTAssertEqual(Int(signed[3]),128,accuracy:1)
            if height == 0 { XCTAssertGreaterThan(signed[0],160) }
            else { XCTAssertLessThan(signed[0],96) }
            let bright = try sample(mesh,.curvature,height == 0 ? "Convex" : "Concave")
            let dark = try sample(mesh,.curvature,height == 0 ? "Concave" : "Convex")
            XCTAssertGreaterThan(bright[0],100)
            XCTAssertEqual(bright[3],0)
            XCTAssertEqual(dark[0],0)
            let narrow = try sample(mesh,.curvature,radius:1)
            XCTAssertEqual(Int(narrow[0]),128,accuracy:1)
        }
    }

    func testOnlyShelteredSurfaceDarkens() throws {
        var mesh = fixture(roof:true)
        let shaded = try sample(mesh,.ambientOcclusion)
        XCTAssertLessThan(shaded[0],90)
        XCTAssertGreaterThan(shaded[3],220)
        let off = try sample(mesh,.ambientOcclusion,strength:0)
        XCTAssertEqual(off[0],255)
        mesh.objects[1].hidden = true
        let open = try sample(mesh,.ambientOcclusion)
        XCTAssertEqual(open[0],255)
        XCTAssertEqual(open[3],255)
    }

    func testUVComputeUsesSameFieldsAndSecondaryCurvatureSocket() throws {
        let gpu = try XCTUnwrap(NodeGPU.shared)
        for kind in [NodeKind.curvature,.ambientOcclusion] {
            let mesh = kind == .curvature ? fixture(wall:1) : fixture(roof:true)
            var graph = NodeGraph.empty()
            let id = graph.add(kind,at:.zero)
            let index = try XCTUnwrap(graph.nodes.firstIndex { $0.id == id })
            let socket = kind == .curvature ? "Concave" : "Value"
            if kind == .curvature { graph.nodes[index].params["radius"] = .float(20) }
            try graph.connect(NodeLink(from:id,fromSocket:socket,to:XCTUnwrap(graph.outputNode).id,toSocket:"Roughness"))
            let data = ModelMapData(width:1,height:1,positionTexels:[[-1.625,-1.125,1]],normals:[[0,0,1]],
                                    curvature:[0.5],ao:[1],island:[0],covered:[true],unit:0.5,owners:[0])
            var inputs = NodeInputs(maps:try XCTUnwrap(ModelMaps(data:data)))
            inputs.analysis = try scene(mesh,kind)
            let ev = NodeEvaluator(width:1,height:1)
            let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            XCTAssertTrue(ev.evaluate(graph:graph,inputs:inputs,dirty:[],commands:cb))
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertNil(cb.error)
            let done = expectation(description:"readback")
            var byte:UInt8?
            ev.outputBytes { channels,_ in
                byte = channels[.roughness]?.first
                done.fulfill()
            }
            wait(for:[done],timeout:10)
            let preview = try sample(mesh,kind,socket)
            XCTAssertEqual(Int(try XCTUnwrap(byte)),Int(preview[0]),accuracy:1)
        }
    }

    func testOldNodesKeepBakedInputsOnReopen() throws {
        for kind in [NodeKind.curvature,.ambientOcclusion] {
            var graph = NodeGraph.empty()
            let old = graph.add(kind,at:.zero,legacy:true)
            let new = graph.add(kind,at:.zero)
            let read = try JSONDecoder().decode(NodeGraph.self,from:JSONEncoder().encode(graph))
            let original = try XCTUnwrap(read.node(old))
            XCTAssertTrue(original.spec.params.isEmpty)
            XCTAssertEqual(original.spec.outputs.map(\.name),["Value"])
            let current = try XCTUnwrap(read.node(new))
            XCTAssertFalse(current.spec.params.isEmpty)
            let surface = try XCTUnwrap(SurfaceGraph(read.expandedForEvaluation(),texture:{ _ in nil }))
            XCTAssertEqual(surface.dynamic,[new])
        }
    }
}
