import Foundation
import simd

extension CurveSurface {
    struct Ring {
        let center, tangent: V
        var x, y: V
    }

    // Transport the profile along the spline without a fixed-up-vector singularity.
    func rings(_ points: [V]) throws -> [Ring] {
        guard (path.closed ? 3 : 2)...128 ~= points.count, (1...16).contains(path.steps),
              points.allSatisfy({ simd_length($0) < 1e6 }) else {
            throw ModelingError.invalid("Add another point to the curve.")
        }
        let n = points.count
        func point(_ i: Int) -> V { points[path.closed ? (i+n)%n : min(n-1,max(0,i))] }
        var centers = [V]()
        for i in 0..<(path.closed ? n : n-1) {
            let a = point(i), b = point(i+1)
            guard simd_distance(a,b)>0.00001 else { throw ModelingError.invalid("Separate adjacent points.") }
            centers.append(a)
            if path.smooth {
                let u = (b-point(i-1))*0.5, v = (point(i+2)-a)*0.5
                for j in 1..<path.steps {
                    let t = Float(j)/Float(path.steps)
                    let chord = a+(b-a)*(t*t*(3-2*t))
                    let bend = u*(t*(1-t)*(1-t))-v*(t*t*(1-t))
                    centers.append(chord+bend)
                }
            }
        }
        centers.append(path.closed ? points[0] : points[n-1])
        var result = [Ring]()
        let last = centers.count-1
        for (i,c) in centers.enumerated() {
            let a = centers[i>0 ? i-1 : (path.closed ? last-1 : 0)]
            let b = centers[i<last ? i+1 : (path.closed ? 1 : last)]
            guard simd_distance(a,b)>1e-7 else { throw ModelingError.invalid("Remove the reversal in the curve.") }
            let t = simd_normalize(b-a)
            let x: V
            if let previous = result.last {
                x = simd_quatf(from:previous.tangent,to:t).act(previous.x)
            } else {
                let up: V = abs(t.z)<0.95 ? [0,0,1] : [0,1,0]
                x = simd_normalize(simd_cross(up,t))
            }
            let y = simd_normalize(simd_cross(t,x))
            result.append(Ring(center:c,tangent:t,x:simd_cross(y,t),y:y))
        }
        if path.closed {
            let a = result[last].x, b = result[0].x
            let roll = atan2f(simd_dot(simd_cross(a,b),result[0].tangent),simd_dot(a,b))
            for i in 1..<last {
                let q = simd_quatf(angle:roll*Float(i)/Float(last),axis:result[i].tangent)
                result[i].x = q.act(result[i].x)
                result[i].y = q.act(result[i].y)
            }
            result[last] = result[0]
        }
        return result
    }
}
