import Foundation
import simd

/// Curves without a bevel are only a line, so just the modifiers that move or copy points apply.
extension MeshModifier.Kind {
    var worksOnPaths: Bool {
        switch self {
        case .mirror, .array, .curve, .simple: return true
        case .boolean, .remesh, .decimate, .subdivision, .solidify, .bevel: return false
        }
    }
}

extension MeshData {
    /// Replaces the one path in this mesh with these lines.
    private func path(_ lines: [[Vertex]]) -> MeshData {
        var out = self
        var item = objects[0], starts = [Int]()
        out.vertices = []
        for line in lines {
            starts.append(out.vertices.count)
            out.vertices += line
        }
        item.vertices = out.vertices.indices
        item.pathBreaks = starts.count > 1 ? Array(starts.dropFirst()) : nil
        out.objects = [item]
        return out
    }

    private var pathLines: [[Vertex]] { objects[0].pathStrips.map { Array(vertices[$0]) } }

    func mirroredPath(axis: SIMD3<Float>, settings: MeshModifier) throws -> MeshData {
        let plane = modifierOrigin+axis*settings.distance
        let normal = settings.flipSide ? -axis : axis
        let epsilon = settings.weld ? max(0,settings.threshold) : 0
        func side(_ v: Vertex) -> Float { simd_dot(v.position-plane,normal) }
        var lines = pathLines
        if settings.clip {
            var kept = [[Vertex]]()
            for line in lines {
                var run = [Vertex]()
                func flush() {
                    if run.count > 1 { kept.append(run) }
                    run = []
                }
                for (i,v) in line.enumerated() {
                    let d = side(v)
                    if i > 0 {
                        let last = line[i-1], before = side(last)
                        if (before > epsilon && d < -epsilon) || (before < -epsilon && d > epsilon) {
                            var cut = v
                            cut.position = last.position+(v.position-last.position)*(before/(before-d))
                            run.append(cut)
                        }
                    }
                    if d >= -epsilon { run.append(v) } else { flush() }
                }
                flush()
            }
            guard !kept.isEmpty else { throw ModelingError.invalid("The whole curve is on the side Clip removes. Turn on Keep negative side, or turn off Clip.") }
            lines = kept
        }
        if settings.weld {
            for i in lines.indices {
                for j in lines[i].indices where abs(side(lines[i][j])) <= epsilon {
                    lines[i][j].position -= normal*side(lines[i][j])
                }
            }
        }
        let copies = lines.map { line -> [Vertex] in
            line.map { v -> Vertex in
                var copy = v
                copy.position = v.position-normal*(2*side(v))
                copy.normal = v.normal-normal*(2*simd_dot(v.normal,normal))
                return copy
            }
        }
        return path(lines+copies)
    }

    /// A straight line has too few points to bend, so long stretches are split first.
    func densePath() -> MeshData {
        let lines = pathLines
        var total: Float = 0
        for line in lines {
            for (a,b) in zip(line,line.dropFirst()) { total += simd_distance(a.position,b.position) }
        }
        guard total > 1e-7, total.isFinite else { return self }
        let step = total/64
        var dense = [[Vertex]]()
        for line in lines {
            var out = Array(line.prefix(1))
            for (a,b) in zip(line,line.dropFirst()) {
                let pieces = max(1,Int((simd_distance(a.position,b.position)/step).rounded(.up)))
                for k in stride(from:1,to:pieces,by:1) {
                    var v = a
                    v.position = a.position+(b.position-a.position)*(Float(k)/Float(pieces))
                    out.append(v)
                }
                out.append(b)
            }
            dense.append(out)
        }
        return path(dense)
    }
}
