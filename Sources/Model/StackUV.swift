import simd
import Foundation

// Compare normalized coordinates, then check face connectivity. Quad diagonals
// are internal implementation details and need not match between objects.
struct IslandShape {
    let points:[Int:UVPoint]
    let faces:Set<[Int]>
    let anchor:Int
    init?(_ chart:UVChart,_ corners:[Int],_ uv:[UVPoint]) {
        let ids = Set(corners.map { chart.vertex[$0] }).sorted()
        guard ids.count >= 3 else { return nil }
        let center = ids.reduce(UVPoint.zero) { $0+uv[$1] }/Float(ids.count)
        guard let far = ids.max(by:{ simd_distance_squared(uv[$0],center)<simd_distance_squared(uv[$1],center) }) else { return nil }
        let radius = simd_distance(uv[far],center)
        guard radius.isFinite,radius > 1e-8 else { return nil }
        anchor = far
        points = Dictionary(uniqueKeysWithValues:ids.map { ($0,(uv[$0]-center)/radius) })
        let groups = Dictionary(grouping:corners) { chart.topo.faceID[$0/3] }
        faces = Set(groups.values.map { Set($0.map { chart.vertex[$0] }).sorted() })
    }

    func mapping(to ref:IslandShape,mirror:Bool)->[Int:Int]? {
        guard points.count == ref.points.count,faces.count == ref.faces.count else { return nil }
        func cell(_ p:UVPoint)->SIMD2<Int> { SIMD2(Int(floor(p.x*5000)),Int(floor(p.y*5000))) }
        let bins = Dictionary(grouping:ref.points.keys) { cell(ref.points[$0]!) }
        for sign:Float in mirror ? [1,-1] : [1] {
            let flip = UVPoint(1,sign)
            let a = points[anchor]! * flip
            for j in ref.points.keys.sorted() {
                let b = ref.points[j]!
                if simd_length_squared(b)<0.9996 { continue }
                let c = simd_dot(a,b), s = a.x*b.y-a.y*b.x
                var result = [Int:Int](), used = Set<Int>()
                for (i,p) in points {
                    let v = p*flip
                    let q = UVPoint(c*v.x-s*v.y,s*v.x+c*v.y)
                    let key = cell(q)
                    var best:Int?, distance:Float = 4e-8
                    for x in -1...1 {
                        for y in -1...1 {
                            let neighbor = SIMD2(key.x+x,key.y+y)
                            for k in bins[neighbor] ?? [] where !used.contains(k) {
                                let d = simd_distance_squared(q,ref.points[k]!)
                                if d < distance { distance = d; best = k }
                            }
                        }
                    }
                    guard let k = best else { break }
                    result[i] = k
                    used.insert(k)
                }
                if result.count == points.count && faces.allSatisfy({ face in
                    ref.faces.contains(face.map { result[$0]! }.sorted())
                }) { return result }
            }
        }
        return nil
    }
}

extension UVEditor {
    func stackMatching(mirror:Bool) {
        let groups = chart.groups
        let ids = Set(affected.map { chart.island[$0/3] })
        let visible = Set(visibleCorners)
        guard ids.count > 1,let key = lastIsland.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.min(),
              let base = groups[key],affected.isSuperset(of:base),visible.isSuperset(of:base),let reference = IslandShape(chart,base,uv) else {
            doc.flash("Select at least two complete UV islands.")
            return
        }
        var values = uv
        for id in ids where id != key {
            guard let corners = groups[id],visible.isSuperset(of:corners),affected.isSuperset(of:corners),
                  chart.pinned.isDisjoint(with:corners),let shape = IslandShape(chart,corners,uv),
                  let map = shape.mapping(to:reference,mirror:mirror) else { continue }
            for k in corners { values[k] = uv[map[chart.vertex[k]]!] }
        }
        if values != uv { commit(values) }
        else { doc.flash("No matching unpinned islands to move.") }
    }
}
