import simd
import Foundation

enum UVProjection: String, CaseIterable {
    case view = "From view", cube = "Cube", cylinder = "Cylinder", sphere = "Sphere"
}

extension UVChart {
    func projected(_ method: UVProjection, view: simd_float4x4, aspect: Float,
                   faces: Set<Int>, margin: UVPoint) throws -> [UVPoint] {
        let ids = corners.filter { faces.isEmpty || faces.contains(topo.faceID[$0/3]) }
        guard let first = ids.first else { throw ModelingError.invalid("No faces in the active material.") }
        var low = position(first), high = low
        for i in ids { low = simd_min(low,position(i)); high = simd_max(high,position(i)) }
        let center = (low+high)/2
        var values = coordinates
        var directions = [Int:Int]()
        for f in Set(ids.map { topo.faceID[$0/3] }) {
            let n = topo.normal(f,in:mesh)
            let a = simd_abs(n)
            let axis = a.x >= a.y && a.x >= a.z ? 0 : (a.y >= a.z ? 1 : 2)
            let sign: Float = n[axis] < 0 ? -1 : 1
            directions[f] = 2*axis + (sign < 0 ? 1 : 0)
            let path = topo.faceVertices(f)
            let points = path.map { mesh.vertices[$0].position-center }
            let base = points.first { abs($0.x)+abs($0.z) > 1e-8 } ?? SIMD3<Float>(1,0,0)
            let meridian = atan2f(base.z,base.x)
            var k = 0
            for t in topo.triangleIDs(f) {
                for i in 3*t..<(3*t+3) {
                    let p = points[k]
                    k += 1
                    switch method {
                    case .view:
                        let q = view * SIMD4<Float>(position(i),1)
                        guard q.w > 1e-6 else { throw ModelingError.invalid("Frame all selected faces before projecting.") }
                        values[i] = UVPoint(q.x*aspect,-q.y)/q.w
                    case .cube:
                        values[i] = UVPoint(sign*p[(axis+1)%3],-p[(axis+2)%3])
                    case .cylinder, .sphere:
                        var angle = abs(p.x)+abs(p.z) < 1e-8 ? meridian : atan2f(p.z,p.x)
                        if angle-meridian > .pi { angle -= 2 * .pi }
                        if angle-meridian < -.pi { angle += 2 * .pi }
                        let u = angle/(2 * .pi)
                        let v = method == .sphere ? acosf(min(1,max(-1,p.y/max(1e-10,simd_length(p)))))/Float.pi
                            : (high.y-position(i).y)/max(1e-10,high.y-low.y)
                        values[i] = UVPoint(u,v)
                    }
                }
            }
        }
        if method == .cube && faces.isEmpty {
            var cuts = markedEdges
            for (e,list) in pairs.enumerated() where list.count == 2 {
                let a = topo.faceID[list[0]/3], b = topo.faceID[list[1]/3]
                if directions[a] != directions[b] { cuts.insert(e) }
            }
            let box = UVChart(mesh,material:material,topo:topo,seams:cuts,respectUV:false,batches:batches)
            return try box.packed(values,margin:margin,normalize:true,fixed:[])
        }
        var minUV = values[first], maxUV = minUV
        for i in ids { minUV = simd_min(minUV,values[i]); maxUV = simd_max(maxUV,values[i]) }
        let span = maxUV-minUV
        let available = UVPoint(repeating:1)-2*margin
        guard simd_reduce_max(span)>1e-8, simd_reduce_min(available)>0 else {
            throw ModelingError.invalid("Change the projection or reduce the UV margin.")
        }
        let factor = simd_reduce_min(available/simd_max(span,UVPoint(repeating:1e-8)))
        for i in ids { values[i] = UVPoint(repeating:0.5)+(values[i]-(minUV+maxUV)/2)*factor }
        return values
    }
}

extension UVEditor {
    func project(_ method: UVProjection) {
        let faces = mode == .face ? selected : []
        action { try chart.projected(method, view:projectionView, aspect:projectionAspect, faces:faces, margin:paddingUV) }
    }
}
