import simd
import Foundation

extension MeshData {
    func solidified(_ settings: MeshModifier) throws -> MeshData {
        try checkGrowth(6)
        guard settings.distance > 0, (-1...1).contains(settings.profile) else {
            throw ModelingError.invalid("Thickness must be positive.")
        }
        let topo = EditTopology(self)
        let map = topo.sideMap()
        guard !map.contains(where: { $0.count > 2 }) else {
            throw ModelingError.invalid("Solidify needs a manifold surface.")
        }
        var normals = [SIMD3<Float>](repeating:.zero,count:vertices.count)
        for f in topo.faceID.indices where topo.faceID[f] == f {
            let n = topo.normal(f,in:self)
            guard simd_length_squared(n) > 0 else { throw ModelingError.invalid("Remove degenerate faces first.") }
            for i in topo.boundary(f) { normals[topo.points[i]] += simd_normalize(n) }
        }
        // Offset a single corner position for every UV split at a welded vertex.
        var outer = self, inner = self
        let top = settings.distance*(1+settings.profile)/2
        let bottom = top-settings.distance
        for i in vertices.indices {
            let n = normals[topo.corner[i]]
            guard simd_length_squared(n) > 0 else { continue }
            let direction = simd_normalize(n)
            outer.vertices[i].position += direction*top
            inner.vertices[i].position += direction*bottom
            inner.vertices[i].normal = -vertices[i].normal
        }
        for i in stride(from:0,to:indices.count,by:3) { inner.indices.swapAt(i+1,i+2) }
        outer.appendItem(inner.objects[0],from:inner)
        outer.collapseCopies()
        guard settings.caps else { return outer }
        var builder = MeshBuilder(outer)
        for side in map where side.count == 1 {
            let i = side[0], a = topo.points[i], b = topo.points[EditTopology.next(i)]
            let ua = builder.grownUV(i), ub = builder.grownUV(EditTopology.next(i))
            try builder.surface([outer.vertices[b].position,outer.vertices[a].position,
                                 inner.vertices[a].position,inner.vertices[b].position],object:0,uvs:[ub,ua,ua,ub],from:i)
        }
        return try builder.build().mesh
    }

    func beveled(_ settings: MeshModifier) throws -> MeshData {
        guard (1...12).contains(settings.segments), (0.05...0.8).contains(settings.profile) else {
            throw ModelingError.invalid("Invalid bevel settings.")
        }
        try checkGrowth(3 + settings.segments*3)
        let topo = EditTopology(self), threshold = cosf(settings.angle * .pi/180)
        var selected = Set<Int>()
        for (edge,uses) in topo.sideMap().enumerated() where uses.count == 2 {
            let a = simd_normalize(topo.normal(uses[0]/3,in:self))
            let b = simd_normalize(topo.normal(uses[1]/3,in:self))
            if simd_dot(a,b) < threshold { selected.insert(edge) }
        }
        if selected.isEmpty { return self }
        return try topo.bevel(self,selected:selected,width:settings.distance,segments:settings.segments,
                              profile:settings.profile).mesh
    }
}
