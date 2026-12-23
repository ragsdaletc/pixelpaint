import Foundation
import simd

struct CurvePath: Codable, Equatable {
    typealias Point = SIMD2<Float>
    var points: [Point] = []
    var smooth = true
    var closed = false
    var steps = 6
    var plane = 0

    var handleOverrides:Set<Int>?
    func automatic(_ i:Int)->Bool { smooth != (handleOverrides?.contains(i) == true) }
    mutating func shiftHandles(at i:Int,by delta:Int) {
        handleOverrides = handleOverrides.map { Set($0.compactMap { k in
            if delta < 0 && k == i { return nil }
            return k < i ? k : k+delta
        }) }
    }

    /// Switch one point between automatic and linear.
    mutating func toggleHandle(_ i:Int) {
        guard points.indices.contains(i) else { return }
        var overrides = handleOverrides ?? []
        if !overrides.insert(i).inserted { overrides.remove(i) }
        handleOverrides = overrides
    }

    func samples() throws -> [Point] { try sampled().points }

    func sampled() throws -> (points:[Point], segments:[Int]) {
        guard points.count >= (closed ? 3 : 2), points.count <= 128,
              (1...16).contains(steps), (0...2).contains(plane),
              points.allSatisfy({ simd_length_squared($0) <= 1e12 }) else {
            throw ModelingError.invalid("Draw at least two points, or three for a closed path.")
        }
        let n = points.count
        func p(_ i: Int) -> Point {
            points[closed ? (i+n)%n : min(n-1,max(0,i))]
        }
        var result = [Point](), segments = [Int]()
        for i in 0..<(closed ? n : n-1) {
            let a = p(i), b = p(i+1)
            guard simd_distance(a,b) > 0.0001 else {
                throw ModelingError.invalid("Separate adjacent control points.")
            }
            let start = result.count
            result.append(a)
            if automatic(i) || automatic((i+1)%n) {
                let u = automatic(i) ? (b-p(i-1))*0.5 : b-a
                let v = automatic((i+1)%n) ? (p(i+2)-a)*0.5 : b-a
                for k in 1..<steps {
                    let t = Float(k)/Float(steps)
                    let h = t*t*(3-2*t)
                    let chord = a + (b-a)*h
                    let bend = u*(t*(1-t)*(1-t)) - v*(t*t*(1-t))
                    let next = chord + bend
                    if simd_distance(next,result.last!) > 0.00001 && simd_distance(next,b)>0.00001 {
                        result.append(next)
                    }
                }
            }
            segments.append(contentsOf:repeatElement(i,count:result.count-start))
        }
        result.append(closed ? points[0] : points[n-1])
        return (result,segments)
    }

    // Match the drawn polyline, including the closing segment and smooth spans.
    func insertion(near tap:Point, tolerance:Float) -> (index:Int,point:Point)? {
        guard let line = try? sampled() else { return nil }
        var best = tolerance
        var match: (Int,Point)?
        for (i,segment) in line.segments.enumerated() {
            let a = line.points[i], v = line.points[i+1]-a
            let d = simd_length_squared(v)
            guard d > 1e-12 else { continue }
            let point = a + v * min(1,max(0,simd_dot(tap-a,v)/d))
            let gap = simd_distance(point,tap)
            if gap < best { best = gap; match = (segment+1,point) }
        }
        return match
    }

    func world(_ p: Point, depth: Float = 0) -> SIMD3<Float> {
        switch plane {
        case 1: return SIMD3(p.x,depth,-p.y)
        case 2: return SIMD3(depth,p.x,p.y)
        default: return SIMD3(p.x,p.y,depth)
        }
    }

    func locations(_ count: Int) throws -> [(Point,Point)] {
        let path = try samples()
        var lengths: [Float] = [0]
        for i in 1..<path.count { lengths.append(lengths.last! + simd_distance(path[i-1],path[i])) }
        var segment = 1
        return (0..<count).map { k in
            let length = lengths.last! * Float(k)/Float(max(1,closed ? count : count-1))
            while segment < path.count-1 && lengths[segment] < length { segment += 1 }
            let delta = path[segment]-path[segment-1]
            let tangent = simd_normalize(delta)
            // Anchor endpoints exactly. A normalized SIMD vector may be
            // slightly shorter than unit length on the simulator.
            if length >= lengths[segment] || (!closed && count > 1 && k == count-1) {
                return (path[segment],tangent)
            }
            let fraction = (length-lengths[segment-1])/(lengths[segment]-lengths[segment-1])
            return (path[segment-1]+delta*fraction,tangent)
        }
    }
}
