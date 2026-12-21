import Foundation
import simd

struct CurveSurface: Codable, Equatable {
    typealias P = SIMD2<Float>
    typealias V = SIMD3<Float>
    var path: CurvePath
    var radius: Float = 0.1
    var sides = 16
    var caps = true
    var profile: CurvePath?
    var lathe = false
    var degrees: Float = 360
    var spatial: [V]?
    // Missing in older documents, which always had a swept profile.
    var bevel: Bool?
    var pathOnly: Bool { !lathe && bevel == false }

    func pathGeometry() throws -> MeshData {
        let controls = spatial ?? path.points.map { path.world($0) }
        let samples = try rings(controls)
        var mesh = MeshData()
        mesh.vertices = samples.map { Vertex(position: $0.center, normal: $0.x, uv: .zero) }
        mesh.objects = [SceneItem(name: "Curve", vertices: mesh.vertices.indices, indices: 0..<0,
                                  liveCurve: true, curveRecipe: self)]
        return mesh
    }

    func mesh() throws -> MeshData {
        if pathOnly { return try pathGeometry() }
        let frames = try (lathe ? nil : spatial).map { try rings($0) }
        var rows: [P]
        if let frames { rows = frames.indices.map { P(Float($0),0) } }
        else { rows = try path.samples() }
        if lathe {
            if rows.first!.y > rows.last!.y { rows.reverse() }
            for i in rows.indices {
                if rows[i].x < 0 || (rows[i].x < 0.0001 && (path.closed || (i != 0 && i != rows.count-1))) {
                    throw ModelingError.invalid("Keep the profile right of the axis. Only its ends can touch the axis.")
                }
                if rows[i].x < 0.0001 { rows[i].x = 0 }
            }
            guard rows.contains(where: { $0.x > 0 }) else { throw ModelingError.invalid("Increase the lathe radius.") }
        }
        guard (3...96).contains(sides), radius > 0, radius <= 2, (1...360).contains(degrees) else {
            throw ModelingError.invalid("Check curve dimensions.")
        }
        let section: [P]
        if !lathe, var custom = profile {
            custom.closed = true
            var shape = try custom.samples()
            var area: Float = 0
            for i in 1..<shape.count { area += uvCross(shape[i-1],shape[i]) }
            guard abs(area)>0.0001 else { throw ModelingError.invalid("Draw a profile with some width and height.") }
            if area < 0 { shape.reverse() }
            section = shape
        } else {
            let arc = (lathe ? degrees : 360) * (Float.pi/180)
            section = (0...sides).map { j in
                let a = j == sides && (!lathe || degrees == 360) ? 0 : arc*Float(j)/Float(sides)
                return P(cosf(a),sinf(a))
            }
        }
        let width = section.count
        guard width*rows.count <= 150000 else { throw ModelingError.invalid("Reduce curve resolution.") }
        var out = MeshData()
        var lengths: [Float] = [0]
        for i in 1..<rows.count { let distance = frames.map { simd_distance($0[i-1].center,$0[i].center) } ?? simd_distance(rows[i-1],rows[i])
            lengths.append(lengths.last! + distance) }
        let closeEnds = caps && !path.closed && (lathe ? degrees == 360 : profile == nil)
        let last = rows.count-1
        for (i,p) in rows.enumerated() {
            let before = rows[i == 0 ? (path.closed ? last-1 : 0) : i-1]
            let after = rows[i == last ? (path.closed ? 1 : last) : i+1]
            guard simd_distance(before,after)>0.000001 else { throw ModelingError.invalid("Remove the reversal in the curve.") }
            let t = simd_normalize(after-before)
            let left = P(-t.y,t.x)
            for (j,s) in section.enumerated() {
                let pos: V, normal: V
                if lathe {
                    pos = path.world(P(p.x*s.x,p.y),depth:-p.x*s.y)
                    normal = path.world(P(t.y*s.x,-t.x),depth:-t.y*s.y)
                } else {

                    var n = s
                    if profile != nil {
                        let d = section[(j+1)%(width-1)]-section[(j+width-2)%(width-1)]
                        guard simd_length(d)>0.000001 else { throw ModelingError.invalid("Check the profile corners.") }
                        n = simd_normalize(P(d.y,-d.x))
                    }
                    if let r = frames?[i] {
                        pos = r.center+(r.x*s.x+r.y*s.y)*radius
                        normal = r.x*n.x+r.y*n.y
                    } else {
                        pos = path.world(p+left*(radius*s.x),depth:radius*s.y)
                        normal = path.world(left*n.x,depth:n.y)
                    }
                }
                let v = lengths[i]/lengths.last!
                let uv = P(Float(j)/Float(width-1),v*(closeEnds ? 0.66 : 1))
                out.vertices.append(Vertex(position:pos,normal:normal,uv:uv))
                if i>0 && j>0 {
                    let a = UInt32((i-1)*width+j-1), b = a+UInt32(width)
                    if lathe && rows[i-1].x == 0 { out.indices += [a,b+1,b]; continue }
                    if lathe && p.x == 0 { out.indices += [a,a+1,b+1]; continue }
                    let f = out.indices.count/3
                    out.indices += [a,a+1,b+1,a,b+1,b]
                    out.quads.append(SIMD2(f,f+1))
                }
            }
        }
        if closeEnds {
            for end in 0...1 {
                let i = end*last
                if lathe && rows[i].x == 0 { continue }
                let direction = simd_normalize(rows[i]-rows[end == 0 ? 1 : last-1])
                let n = frames.map { $0[i].tangent * (end == 0 ? -1 : 1) } ?? path.world(lathe ? P(0,end == 0 ? -1 : 1) : direction)
                let center = frames?[i].center ?? path.world(lathe ? P(0,rows[i].y) : rows[i])
                let start = UInt32(out.vertices.count)
                let uv = P(end == 0 ? 0.25 : 0.75,0.83)
                out.vertices.append(Vertex(position:center,normal:n,uv:uv))
                for j in 0..<width {
                    let pos = out.vertices[i*width+j].position
                    out.vertices.append(Vertex(position:pos,normal:n,uv:uv+section[j]*0.15))
                    if j>0 {
                        let k = start+UInt32(j)
                        out.indices += end == 0 ? [start,k+1,k] : [start,k,k+1]
                    }
                }
            }
        }
        let name = lathe ? "Lathe" : "Curve"
        out.materialNames = [name]
        out.submeshes = [Submesh(indexStart:0,indexCount:out.indices.count,materialIndex:0)]
        out.ensureScene(name)
        out.objects[0].curveRecipe = self
        out.computeTangents()
        return out
    }
}

extension ModelEdit {
    func addCurve(_ part: MeshData) {
        guard action == nil, let item = part.objects.first else { return }
        sceneChange { state in
            let slot = state.newMaterial(item.name)
            var object = item
            object.origin = .zero
            state.mesh.appendItem(object,from:part,material:slot)
        }
        selection = [doc.mesh.objects.count-1]
        doc.requestFrame()
    }
}
