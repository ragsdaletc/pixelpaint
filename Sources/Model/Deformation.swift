import Foundation
import simd

enum DeformStyle:String, Codable, CaseIterable {
    case bend = "Bend", twist = "Twist", taper = "Taper", stretch = "Stretch"
}

private struct DeformPath {
    typealias V = SIMD3<Float>
    let frames:[CurveSurface.Ring]
    let closed:Bool
    var distances:[Float] = [0]
    var length:Float { distances.last! }

    init(_ path:CurvePath, controls:[V]) throws {
        frames = try CurveSurface(path:path).rings(controls)
        closed = path.closed
        for i in 1..<frames.count {
            let step = simd_distance(frames[i].center,frames[i-1].center)
            guard step > 1e-7 else { throw ModelingError.invalid("Separate adjacent curve points.") }
            distances.append(distances[i-1]+step)
        }
    }

    func sample(_ distance:Float, _ x:Float, _ y:Float) -> V {
        var s = distance
        if closed {
            s = distance.truncatingRemainder(dividingBy:length)
            if s < 0 { s += length }
        }
        if s <= 0 || s >= length {
            let a = frames[s <= 0 ? 0 : frames.count-1]
            return a.center + a.tangent*(s <= 0 ? s : s-length) + a.x*x + a.y*y
        }
        var l = 0, h = frames.count-1
        while h-l > 1 {
            let mid = (l+h)/2
            if distances[mid] <= s { l = mid } else { h = mid }
        }
        let a = frames[l], b = frames[h]
        let t = (s-distances[l])/(distances[h]-distances[l])
        let qa = simd_quatf(simd_float3x3(columns:(a.x,a.y,a.tangent)))
        let qb = simd_quatf(simd_float3x3(columns:(b.x,b.y,b.tangent)))
        let center = a.center + (b.center-a.center)*t
        return center + simd_slerp(qa,qb,t).act(V(x,y,0))
    }
}

extension MeshData {
    func deformed(_ m:MeshModifier) throws -> MeshData {
        typealias V = SIMD3<Float>
        guard let item = objects.first, !vertices.isEmpty else { return self }
        let origin = modifierOrigin
        let axis = item.rotation.act(TransformGizmo.axes[m.axis]) * (m.flipSide ? Float(-1) : 1)
        let u = item.rotation.act(TransformGizmo.axes[(m.axis+1)%3])
        let v = simd_cross(axis,u)
        var selected:Set<Int>?
        if let name = m.groupName {
            guard let group = item.vertexGroups?.first(where:{$0.name == name}) else { return self }
            let ids = group.corners.filter { indices.indices.contains($0) }
            let positions = Set(ids.map { vertices[Int(indices[$0])].position })
            selected = Set(vertices.indices.filter { positions.contains(vertices[$0].position) })
        }
        var lo = Float.infinity, hi = -Float.infinity
        for i in vertices.indices {
            let d = simd_dot(vertices[i].position-origin,axis)
            lo = min(d,lo)
            hi = max(d,hi)
        }
        let span = hi-lo
        guard span > 1e-7, span.isFinite else { return self }
        let mid = (hi+lo)*0.5
        let path:DeformPath?
        if m.kind == .curve {
            guard let recipe = m.arrayPath, let controls = m.arrayControls else { return self }
            path = try DeformPath(recipe,controls:controls)
        } else { path = nil }
        // Keep the mesh's roll on a straight path. The curve's profile frame
        // can start with a different up vector from the object's local axes.
        var cosine:Float = 1, sine:Float = 0
        if let first = path?.frames.first {
            let initial = simd_quatf(from:axis,to:first.tangent).act(u)
            cosine = simd_dot(initial,first.x)
            sine = simd_dot(initial,first.y)
        }
        let radians = m.angle * (.pi/180)
        func warp(_ p:V)->V {
            let delta = p-origin
            let d = simd_dot(delta,axis), x = simd_dot(delta,u), y = simd_dot(delta,v)
            if let path {
                let s = (d-lo)*(m.fitPath == false ? 1 : path.length/span)
                return path.sample(s+m.distance,x*cosine-y*sine,x*sine+y*cosine)
            }
            let t = (d-mid)/span
            switch m.style ?? .bend {
            case .twist:
                return origin + axis*d + simd_quatf(angle:radians*t,axis:axis).act(u*x+v*y)
            case .bend:
                if abs(radians) < 0.00001 { return p }
                let a = radians*t, radius = span/radians
                let along = mid + (radius-x)*sinf(a)
                let side = x*cosf(a) + 2*radius*powf(sinf(a*0.5),2)
                return origin + axis*along + u*side + v*y
            case .taper:
                return origin + axis*d + (u*x+v*y)*max(0.001,1+t*m.distance)
            case .stretch:
                let k = max(0.01,1+m.distance)
                return origin + axis*(mid+(d-mid)*k) + (u*x+v*y)/sqrtf(k)
            }
        }
        var result = self
        let eps = max(span*0.0005,0.000001)
        for i in vertices.indices where selected?.contains(i) != false {
            let p = vertices[i].position, n = vertices[i].normal
            let q = warp(p)
            guard simd_length(q).isFinite else { throw ModelingError.invalid("Reduce deformation.") }
            result.vertices[i].position = q
            // Transform the original shading normal with the local surface derivatives.
            let a = simd_normalize(simd_cross(n,abs(n.x)<0.9 ? V(1,0,0) : V(0,1,0)))
            let b = simd_cross(n,a)
            let da = (warp(p+a*eps)-warp(p-a*eps))/(2*eps)
            let db = (warp(p+b*eps)-warp(p-b*eps))/(2*eps)
            let normal = simd_cross(da,db)
            if simd_length_squared(normal)>1e-12 { result.vertices[i].normal = simd_normalize(normal) }
        }
        return result
    }
}
