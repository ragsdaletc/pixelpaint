import simd
import Foundation

private typealias ComplexUV = SIMD2<Double>
private func product(_ a: ComplexUV, _ b: ComplexUV) -> ComplexUV {
    ComplexUV(a.x*b.x-a.y*b.y,a.x*b.y+a.y*b.x)
}

private struct ConformalTriangle {
    let ids: SIMD3<Int>
    let x,y,z: ComplexUV
    func accumulate(_ p: [ComplexUV], into q: inout [ComplexUV]) {
        let r = product(x,p[ids.x]) + product(y,p[ids.y]) + product(z,p[ids.z])
        let conjugate = ComplexUV(1,-1)
        q[ids.x] += product(x*conjugate,r)
        q[ids.y] += product(y*conjugate,r)
        q[ids.z] += product(z*conjugate,r)
    }
}

extension UVChart {
    // Least-squares conformal mapping. Anchor two boundary points to remove
    // translation, rotation and scale freedom, then solve the sparse system.
    func flatten(_ ids: [Int], fixed: Set<Int>, into values: inout [UVPoint]) throws {
        let roots = Set(ids.map { vertex[$0] }).sorted()
        let index = Dictionary(uniqueKeysWithValues:roots.enumerated().map { ($1,$0) })
        let count = roots.count
        let bad = ModelingError.invalid("Cannot flatten this island. Check for degenerate faces or add more seams.")
        // Seen from outside, textures count v downward. Pinned corners keep the way they already face.
        var turned: Float = 0
        if Set(ids.filter { fixed.contains($0) }.map { vertex[$0] }).count > 1 {
            for i in ids where i%3 == 0 {
                turned += uvCross(coordinates[i+1]-coordinates[i],coordinates[i+2]-coordinates[i])
            }
        }
        let hand: Double = turned > 0 ? 1 : -1
        var edges = [SIMD2<Int>:Int]()
        var terms = [ConformalTriangle]()
        var diag = [Double](repeating:0,count:count)
        for i in ids where i%3 == 0 {
            let ab = position(i+1)-position(i), ac = position(i+2)-position(i)
            let length = simd_length(ab), area = simd_length(simd_cross(ab,ac))
            guard length > 0, area > 1e-16 else { throw bad }
            let b = ComplexUV(Double(length),0)
            let c = ComplexUV(Double(simd_dot(ab,ac)/length),Double(area/length)*hand)
            let w = 1/sqrt(Double(area))
            let tri = SIMD3(index[vertex[i]]!,index[vertex[i+1]]!,index[vertex[i+2]]!)
            let row = ConformalTriangle(ids:tri,x:(c-b)*w,y: -c*w,z:b*w)
            terms.append(row)
            diag[tri.x] += simd_length_squared(row.x)
            diag[tri.y] += simd_length_squared(row.y)
            diag[tri.z] += simd_length_squared(row.z)
            for k in 0..<3 {
                let a = tri[k], d = tri[(k+1)%3]
                edges[SIMD2(min(a,d),max(a,d)),default:0] += 1
            }
        }
        var boundary = Set<Int>()
        for (e,n) in edges where n == 1 { boundary.insert(e.x); boundary.insert(e.y) }
        guard boundary.count >= 2 else { throw ModelingError.invalid("Closed surface. Mark a seam loop or a longer cut before unwrapping.") }
        var locked = Set(ids.filter { fixed.contains($0) }.map { index[vertex[$0]]! })
        var x = [ComplexUV](repeating:.zero,count:count)
        for i in locked { x[i] = ComplexUV(coordinates[roots[i]]) }
        let rim = boundary.sorted()
        func far(_ k: Int) -> Int {
            let p = position(roots[k])
            return rim.max { simd_distance_squared(position(roots[$0]),p) < simd_distance_squared(position(roots[$1]),p) }!
        }
        if locked.count < 2 {
            let a = locked.first ?? far(rim[0]), b = far(a)
            let span = Double(simd_distance(position(roots[a]),position(roots[b])))
            guard span > 0 else { throw bad }
            let prior = ComplexUV(coordinates[roots[b]]-coordinates[roots[a]])
            x[b] = x[a] + (locked.count == 1 && simd_length_squared(prior) > 1e-14 ? prior : ComplexUV(span,0))
            locked = [a,b]
        }
        let free = roots.indices.filter { !locked.contains($0) }
        let zero = [ComplexUV](repeating:.zero,count:count)
        var r = zero, direction = zero, rho: Double = 0
        for term in terms { term.accumulate(x,into:&r) }
        for i in free {
            r[i] = -r[i]
            direction[i] = r[i]/diag[i]
            rho += simd_dot(r[i],direction[i])
        }
        let tolerance = max(1e-25,rho*1e-16)
        for _ in 0..<min(800,2*count+8) {
            if rho <= tolerance { break }
            var work = zero
            for term in terms { term.accumulate(direction,into:&work) }
            var denom: Double = 0
            for i in free { denom += simd_dot(direction[i],work[i]) }
            guard denom > 0 else { throw bad }
            let alpha = rho/denom
            var next: Double = 0
            for i in free {
                x[i] += direction[i]*alpha
                r[i] -= work[i]*alpha
                next += simd_length_squared(r[i])/diag[i]
            }
            for i in free { direction[i] = r[i]/diag[i] + direction[i]*(next/rho) }
            rho = next
        }
        var area: Double = 0
        for row in terms {
            let a = x[row.ids.y]-x[row.ids.x], b = x[row.ids.z]-x[row.ids.x]
            area += abs(a.x*b.y-a.y*b.x)
        }
        guard area.isFinite && area > 1e-18 else { throw bad }
        for i in ids { values[i] = UVPoint(x[index[vertex[i]]!]) }
    }

    /// Turns a flattened island upright: the way it looks from in front, or for one that wraps
    /// all the way around, the way its largest face does.
    private func straighten(_ ids: [Int], into values: inout [UVPoint]) {
        var sum = SIMD3<Float>.zero, total: Float = 0, largest: Float = -1, face = topo.faceID[ids[0]/3]
        for i in ids where i%3 == 0 {
            let n = simd_cross(position(i+1)-position(i),position(i+2)-position(i)), size = simd_length(n)
            sum += n
            total += size
            if size > largest { largest = size; face = topo.faceID[i/3] }
        }
        var guide = ids
        if simd_length(sum) < 0.3*total {
            guide = ids.filter { topo.faceID[$0/3] == face }
            sum = topo.normal(face,in:mesh)
        }
        guard simd_length(sum) > 0 else { return }
        let c = Self.turn(guide.map { values[$0] },onto:front(guide,facing:simd_normalize(sum)))
        for i in ids {
            let p = values[i]
            values[i] = UVPoint(p.x*c.x-p.y*c.y,p.x*c.y+p.y*c.x)
        }
    }

    func unwrapped(pins: Set<Int>, margin: UVPoint = UVPoint(repeating:0.01)) throws -> [UVPoint] {
        let flat = UVChart(mesh,material:material,topo:topo,respectUV:false,batches:batches)
        let charts = flat.groups.sorted { $0.key < $1.key }
        var result = coordinates
        for entry in charts {
            try flat.flatten(entry.value,fixed:pins,into:&result)
            if pins.isDisjoint(with:entry.value) { flat.straighten(entry.value,into:&result) }
        }
        return try flat.packed(result,margin:margin,normalize:true,fixed:pins)
    }
}

extension UVEditor {
    func layout(unwrap: Bool) {
        guard !processing else { return }
        let source = chart, gap = paddingUV, normalize = equalDensity
        let rotate = packRotates, scale = packScales
        let revision = doc.geometryRevision
        processing = true
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result { () throws -> [UVPoint] in
                if unwrap { return try source.unwrapped(pins:source.pinned,margin:gap) }
                return try source.packed(source.coordinates,margin:gap,normalize:normalize,rotate:rotate,scale:scale,
                                         fixed:source.pinned)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.processing = false
                guard self.doc.geometryRevision == revision, self.chart.material == source.material else { return }
                self.action { try result.get() }
            }
        }
    }

    func action(_ operation: () throws -> [UVPoint]) {
        do { commit(try operation()) }
        catch ModelingError.invalid(let reason) { doc.errorMessage = reason }
        catch { doc.errorMessage = "UV edit failed." }
    }
}
