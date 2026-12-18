import XCTest
import Foundation
@testable import PixelPaint

final class NodeProjectTests: XCTestCase {
    private func rec(graph: NodeGraph?) -> ProjectFile.LayerRec {
        ProjectFile.LayerRec(id: UUID(), name: "N", isGroup: false, children: [], images: [:], mask: nil,
                             visible: true, opacity: 1, blend: nil, channelBlend: nil, lockAlpha: false,
                             enabledChannels: Channel.allCases.map(\.rawValue), isExpanded: true,
                             fill: nil, adjustment: nil, nodeGraph: graph)
    }

    func testV3RoundTripKeepsGraphAndResultPixels() throws {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: SIMD2<Float>(10, 20))
        let out = g.outputNode!.id
        try g.connect(NodeLink(from: noise, fromSocket: "Value", to: out, toSocket: "Color"))
        g.images[UUID()] = Data([9, 8, 7])

        var r = rec(graph: g)
        r.images = ["baseColor": 3]
        let data = try JSONEncoder().encode(r)
        let back = try JSONDecoder().decode(ProjectFile.LayerRec.self, from: data)
        XCTAssertEqual(back.nodeGraph, g)
        XCTAssertEqual(back.images, ["baseColor": 3])
        XCTAssertEqual(ProjectFile.version, 6)
    }

    func testV2ProjectStillLoads() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"L","isGroup":false,"children":[],"images":{},"visible":true,"opacity":1,"channelBlend":{"roughness":{"mode":3,"opacity":0.6}},"lockAlpha":false,"enabledChannels":["baseColor"],"isExpanded":true}"#
        let r = try JSONDecoder().decode(ProjectFile.LayerRec.self, from: Data(json.utf8))
        XCTAssertNil(r.nodeGraph)
    }

    func testUnknownNodeKindIsDropped() throws {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: .zero)
        let out = g.outputNode!.id
        try g.connect(NodeLink(from: noise, fromSocket: "Value", to: out, toSocket: "Color"))
        let data = try JSONEncoder().encode(g)
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var nodes = obj["nodes"] as! [[String: Any]]
        let futureID = UUID()
        nodes.append(["id": futureID.uuidString, "kind": "futureThing", "position": [0, 0],
                      "params": [String: Any](), "exposed": [String]()])
        obj["nodes"] = nodes
        var links = obj["links"] as! [[String: Any]]
        links.append(["from": futureID.uuidString, "fromSocket": "Value", "to": out.uuidString, "toSocket": "Roughness"])
        obj["links"] = links
        let patched = try JSONSerialization.data(withJSONObject: obj)

        let back = try JSONDecoder().decode(NodeGraph.self, from: patched)
        XCTAssertEqual(back.nodes.count, g.nodes.count)
        XCTAssertNil(back.node(futureID))
        XCTAssertEqual(back.links, g.links)
    }

    func testImagesEncodeAsKeyedObject() throws {
        var g = NodeGraph.empty()
        let id = UUID()
        g.images[id] = Data([1, 2])
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(g)) as! [String: Any]
        let images = obj["images"] as? [String: Any]
        XCTAssertEqual(images?[id.uuidString] as? String, Data([1, 2]).base64EncodedString())
    }

    func testReplacePixelsBumpsRevision() {
        let img = PixelImage(width: 2, height: 2)
        let before = img.revision
        img.replacePixels([1, 2, 3, 4] + [UInt8](repeating: 0, count: 12))
        XCTAssertGreaterThan(img.revision, before)
        XCTAssertEqual(img.get(0, 0), SIMD4<UInt8>(1, 2, 3, 4))
    }

    func testBuild9ProjectKeepsPaintLayersAndEmptiesGraphs() throws {
        var g = NodeGraph.empty()
        let noise = g.add(.noise, at: .zero)
        try g.connect(NodeLink(from: noise, fromSocket: "Value", to: g.outputNode!.id, toSocket: "Color"))
        var r = rec(graph: g)
        r.images = ["baseColor": 3]
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as! [String: Any]
        var graph = obj["nodeGraph"] as! [String: Any]
        graph.removeValue(forKey: "format")
        obj["nodeGraph"] = graph
        let back = try JSONDecoder().decode(ProjectFile.LayerRec.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(back.images, ["baseColor": 3])
        XCTAssertEqual(back.nodeGraph?.nodes.map(\.kind), [.output])
        XCTAssertEqual(back.nodeGraph?.links.count, 0)
    }
}
