import Foundation
import simd

enum NormalEdit: String, CaseIterable {
    case recalculate = "Recalculate outside", flip = "Flip normals", flat = "Shade flat", smooth = "Shade smooth"
    case sharp = "Mark Sharp", soften = "Clear Sharp"
}

private struct GeometricSide: Hashable {
    let owner: Int
    let ends: Set<SIMD3<Float>>
}

extension ModelEdit {
    // Use geometric edges here because inconsistent winding can break the ordinary seam links.
    private func outwardFlips(_ triangles: Set<Int>) -> Set<Int> {
        let mesh = doc.mesh
        var sides = [GeometricSide:[Int]]()
        var graph = [Int:[(Int,Bool)]]()
        func pos(_ i: Int) -> SIMD3<Float> { mesh.vertices[Int(mesh.indices[i])].position }
        for (o,item) in mesh.objects.enumerated() {
            for i in item.indices where triangles.contains(i/3) {
                let key = GeometricSide(owner:o,ends:[pos(i),pos(EditTopology.next(i))])
                sides[key,default: []].append(i)
            }
        }
        for pair in sides.values where pair.count == 2 {
            let a = pair[0]/3, b = pair[1]/3
            let reverse = pos(pair[0]) == pos(pair[1])
            graph[a,default: []].append((b,reverse))
            graph[b,default: []].append((a,reverse))
        }
        var pending = triangles, result = Set<Int>()
        for seed in triangles.sorted() where pending.remove(seed) != nil {
            var queue = [seed], component = Set<Int>(), flipped = Set<Int>()
            var volume: Float = 0
            let origin = pos(seed*3)
            while let t = queue.popLast() {
                component.insert(t)
                let a = pos(3*t)-origin, b = pos(3*t+1)-origin, c = pos(3*t+2)-origin
                let sign: Float = flipped.contains(t) ? -1 : 1
                volume += sign * simd_dot(a,simd_cross(b,c))
                for (n,reverse) in graph[t] ?? [] where pending.remove(n) != nil {
                    if flipped.contains(t) != reverse { flipped.insert(n) }
                    queue.append(n)
                }
            }
            result.formUnion(volume < 0 ? component.subtracting(flipped) : flipped)
        }
        return result
    }

    func shade(_ operation: NormalEdit) throws -> MeshResult {
        let mesh = doc.mesh, topo = topology
        let objects = selectedObjectsForNormals()
        var faces = Set<Int>(), sharp = Set<Int>()
        if mode == .edge {
            let map = topo.sideMap()
            for edge in selection {
                sharp.insert(topo.edges[edge].x)
                sharp.insert(topo.edges[edge].y)
                for i in map[edge] { faces.insert(topo.faceID[i/3]) }
            }
        } else if mode == .object {
            for o in objects {
                for i in stride(from: mesh.objects[o].indices.lowerBound, to: mesh.objects[o].indices.upperBound, by: 3) {
                    faces.insert(topo.faceID[i/3])
                }
            }
        } else { faces = selection }
        let triangles = Set(faces.flatMap { topo.triangleIDs($0) })
        var flip = Set<Int>()
        if operation == .flip { flip = triangles }
        if operation == .recalculate { flip = outwardFlips(triangles) }
        var smooth = [Int:SIMD3<Float>]()
        if operation == .smooth || operation == .soften {
            for f in faces {
                let n = topo.normal(f,in: mesh)
                for id in Set(topo.faceVertices(f)) { smooth[id,default:.zero] += n }
            }
        }
        var builder = MeshBuilder(mesh,slot:0)
        for f in faces.sorted() {
            let n = simd_normalize(topo.normal(f,in:mesh)) * Float(flip.contains(f) ? -1 : 1)
            var remap = [UInt32:UInt32]()
            for t in topo.triangleIDs(f) {
                for i in 3*t..<(3*t+3) {
                    let original = mesh.indices[i], corner = topo.points[i]
                    if remap[original] == nil {
                        var v = mesh.vertices[Int(original)]
                        if mode != .edge || sharp.contains(corner) {
                            if let sum = smooth[corner], simd_length_squared(sum) > 1e-12 {
                                v.normal = simd_normalize(sum)
                            } else { v.normal = n }
                        }
                        remap[original] = builder.vertex(v)
                    }
                    builder.indices[i] = remap[original]!
                }
                if flip.contains(t) { builder.indices.swapAt(3*t+1,3*t+2) }
            }
        }
        var result = try builder.build()
        // A winding reversal swaps the first and last sides of that triangle.
        for (o,item) in mesh.objects.enumerated() {
            let base = item.indices.lowerBound
            var marks = item.sharpSides ?? []
            if !flip.isEmpty {
                marks = Set(marks.map { k in
                    flip.contains((base+k)/3) ? k - k%3 + (2-k%3) : k
                })
            }
            if mode == .edge && (operation == .sharp || operation == .soften) {
                for i in item.indices where selection.contains(topo.sides[i]) {
                    if operation == .sharp { marks.insert(i-base) }
                    else { marks.remove(i-base) }
                }
            }
            result.mesh.objects[o].sharpSides = marks.isEmpty ? nil : marks
            if !flip.isEmpty { result.mesh.objects[o].flipCornerData(flip) }
        }
        result.mode = mode
        result.selection = mode == .edge ? [] : selection
        return result
    }

    private func selectedObjectsForNormals() -> Set<Int> {
        mode == .object ? selectedObjects : []
    }
}
