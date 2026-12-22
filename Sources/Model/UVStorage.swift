import Foundation
import simd

struct UVMarks: Codable, Equatable {
    var count: Int
    var cuts: Set<Int> = []
    var pins: Set<Int> = []
}

extension UVChart {
    var markedEdges: Set<Int> {
        var edges = Set<Int>()
        for item in mesh.objects {
            guard let m = item.uvMarks, m.count == item.indices.count else { continue }
            for offset in m.cuts where (0..<m.count).contains(offset) {
                let e = topo.sides[item.indices.lowerBound+offset]
                if e >= 0 && !pairs[e].isEmpty { edges.insert(e) }
            }
        }
        return edges
    }

    var pinned: Set<Int> {
        var roots = Set<Int>()
        for item in mesh.objects {
            guard let m = item.uvMarks, m.count == item.indices.count else { continue }
            for offset in m.pins where (0..<m.count).contains(offset) {
                roots.insert(vertex[item.indices.lowerBound+offset])
            }
        }
        return Set(corners.filter { roots.contains(vertex[$0]) })
    }

    func updating(_ values: [UVPoint]?, seams: Set<Int>, pins: Set<Int>) throws -> MeshData {
        var result = mesh
        let active = Set(corners)
        if let values {
            guard values.count == mesh.indices.count, values.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                throw ModelingError.invalid("Invalid UV coordinates.")
            }
            // Reuse original render vertices until a UV corner actually diverges.
            struct Variant: Hashable { let index: UInt32; let uv: UVPoint }
            result.vertices.removeAll(keepingCapacity:true)
            for (o,item) in mesh.objects.enumerated() {
                let start = result.vertices.count
                if item.isPath {
                    result.vertices.append(contentsOf:mesh.vertices[item.vertices])
                    result.objects[o].vertices = start..<result.vertices.count
                    continue
                }
                var remap = [Variant:UInt32]()
                for i in item.indices {
                    let old = mesh.indices[i]
                    var v = mesh.vertices[Int(old)]
                    if active.contains(i) { v.uv = values[i] }
                    let key = Variant(index:old,uv:v.uv)
                    if let id = remap[key] { result.indices[i] = id }
                    else {
                        let id = UInt32(result.vertices.count)
                        remap[key] = id
                        result.indices[i] = id
                        result.vertices.append(v)
                    }
                }
                result.objects[o].vertices = start..<result.vertices.count
            }
            result.hasUVs = true
            result.computeTangents()
        }
        for (o,item) in mesh.objects.enumerated() {
            var marks = item.uvMarks ?? UVMarks(count:item.indices.count)
            if marks.count != item.indices.count { marks = UVMarks(count:item.indices.count) }
            for i in item.indices where active.contains(i) {
                let local = i-item.indices.lowerBound
                if seams.contains(topo.sides[i]) { marks.cuts.insert(local) } else { marks.cuts.remove(local) }
                if pins.contains(i) { marks.pins.insert(local) } else { marks.pins.remove(local) }
            }
            result.objects[o].uvMarks = marks.cuts.isEmpty && marks.pins.isEmpty ? nil : marks
        }
        guard result.validQuads(), result.validScene() else { throw ModelingError.invalid("UV edit would split a quad diagonal.") }
        return result
    }
}

extension UVEditor {
    func commit(_ values: [UVPoint]? = nil, seams: Set<Int>? = nil, pins: Set<Int>? = nil) {
        let reference = activeFace
        let chosen = chart.corners.filter { selected.contains(key($0)) }
        do {
            let mesh = try chart.updating(values,seams:seams ?? chart.markedEdges,pins:pins ?? chart.pinned)
            doc.changeScene { $0.mesh = mesh }
            reload()
            select(Set(chosen.map(key)).subtracting([-1]))
            if mode == .face, let reference, selected.contains(reference) { activeFace = reference }
        } catch ModelingError.invalid(let reason) { cancelPreview(); doc.errorMessage = reason }
        catch { cancelPreview(); doc.errorMessage = "Unable to update UVs." }
    }
}
