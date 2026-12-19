import Foundation
import simd

/// Triangle IDs remain stable for UV painting and Metal. Two opposite half-edges
/// become a private diagonal. The lower triangle ID identifies the editable face.
extension MeshData {
    func diagonal(_ pair: SIMD2<Int>) -> SIMD2<Int>? {
        let a = pair.x, b = pair.y
        guard a >= 0, a < b, b < indices.count/3 else { return nil }
        // Require the same render vertices at the shared edge, so neither a UV seam
        // nor a hard normal split gets swallowed by a manual join.
        for i in 0..<3 {
            let x = indices[3*a+i], y = indices[3*a+(i+1)%3]
            for j in 0..<3 where indices[3*b+j] == y && indices[3*b+(j+1)%3] == x {
                let z = indices[3*a+(i+2)%3], w = indices[3*b+(j+2)%3]
                guard Set([x,y,z,w]).count == 4 else { return nil }
                return SIMD2(3*a+i,3*b+j)
            }
        }
        return nil
    }

    func validQuads() -> Bool {
        if quads.isEmpty { return true }
        var slots = [Int](repeating: -1, count: indices.count/3)
        for (i,sub) in submeshes.enumerated() {
            for t in sub.indexStart/3..<(sub.indexStart+sub.indexCount)/3 { slots[t] = i }
        }
        var seen = Set<Int>()
        for pair in quads {
            guard diagonal(pair) != nil, slots[pair.x] >= 0, slots[pair.x] == slots[pair.y],
                  seen.insert(pair.x).inserted, seen.insert(pair.y).inserted else { return false }
        }
        return true
    }
}

extension EditTopology {
    func triangleIDs(_ face: Int) -> [Int] {
        let first = faceID[face]
        if let second = partners[first] { return [first,second] }
        return [first]
    }

    /// Ordered boundary corners, including the two edges across the picked triangle.
    func boundary(_ face: Int) -> [Int] {
        let first = faceID[face]
        guard let other = partners[first] else { return [3*first,3*first+1,3*first+2] }
        var result = [Int]()
        for t in [first,other] {
            if let d = (0..<3).first(where: { sides[3*t+$0] < 0 }) {
                result.append(3*t+(d+1)%3)
                result.append(3*t+(d+2)%3)
            }
        }
        return result
    }

    func faceVertices(_ face: Int) -> [Int] {
        triangleIDs(face).flatMap { Array(points[3*$0..<(3*$0+3)]) }
    }
}

extension ModelEdit {
    var joinPair: SIMD2<Int>? {
        guard mode == .face, selection.count == 2, let a = selection.min(), let b = selection.max(),
              topology.partners[a] == nil, topology.partners[b] == nil else { return nil }
        let pair = SIMD2(a,b)
        guard let d = doc.mesh.diagonal(pair),
              doc.mesh.submeshes.contains(where: { $0.indexStart <= a*3 && $0.indexStart+$0.indexCount > b*3 }),
              Set(topology.faceVertices(a)+topology.faceVertices(b)).count == 4 else { return nil }
        let edge = topology.sides[d.x]
        guard topology.sides.lazy.filter({ $0 == edge }).prefix(3).count == 2 else { return nil }
        return pair
    }

    var canSplit: Bool { mode == .face && selection.contains { topology.partners[$0] != nil } }

    func changeFaces() {
        guard action == nil, mode == .face else { return }
        let selected = selection
        let isolation = isolated
        if let pair = joinPair {
            sceneChange { $0.mesh.quads.append(pair) }
            selection = [pair.x]
        } else if canSplit {
            let triangles = Set(selected.flatMap { topology.triangleIDs($0) })
            sceneChange { $0.mesh.quads.removeAll { selected.contains($0.x) } }
            selection = triangles
        } else { return }
        mode = .face
        isolated = isolation
    }
}
