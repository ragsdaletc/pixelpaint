import Foundation
import simd

func uvCross(_ a: UVPoint, _ b: UVPoint) -> Float { a.x*b.y-a.y*b.x }

private struct UVBox {
    let ids: [Int]
    let low: UVPoint
    let size: UVPoint
    let scale: Float
    var extent: UVPoint { size*scale }
}

extension UVChart {
    func areas(_ t: Int, _ values: [UVPoint]) -> UVPoint {
        let i = t*3
        let a = position(i), b = position(i+1), c = position(i+2)
        let area = simd_length(simd_cross(b-a,c-a))
        let flat = abs(uvCross(values[i+1]-values[i],values[i+2]-values[i]))
        return UVPoint(area,flat)*0.5
    }

    func packed(_ values: [UVPoint], margin: UVPoint, normalize: Bool, fixed: Set<Int>,
                ignoring skipped: Set<Int> = []) throws -> [UVPoint] {
        var movable = [UVBox]()
        var obstacles = [(UVPoint,UVPoint)]()
        for (key,ids) in groups where !skipped.contains(key) {
            var low = values[ids[0]], high = low, area = UVPoint.zero
            for i in ids {
                low = simd_min(low,values[i])
                high = simd_max(high,values[i])
                if i%3 == 0 { area += areas(i/3,values) }
            }
            if !fixed.isDisjoint(with:ids) { obstacles.append((low,high)); continue }
            guard area.x > 0, area.y > 0 else { throw ModelingError.invalid("Unwrap or project zero-area islands before packing.") }
            let scale = normalize ? sqrt(area.x/area.y) : 1
            movable.append(UVBox(ids:ids,low:low,size:high-low,scale:scale))
        }
        movable.sort {
            if $0.extent.y != $1.extent.y { return $0.extent.y > $1.extent.y }
            return $0.ids[0] < $1.ids[0]
        }
        guard let first = movable.first else { return values }
        let maxX = 1-margin.x, maxY = 1-margin.y
        func place(_ factor: Float) -> [UVPoint]? {
            var cursor = margin, bottom = cursor.y
            var origins = [UVPoint]()
            for box in movable {
                let size = box.extent*factor
                if size.x+margin.x > maxX { return nil }
                while true {
                    if cursor.x+size.x > maxX {
                        cursor = UVPoint(margin.x,bottom+margin.y)
                        bottom = cursor.y
                    }
                    let end = cursor+size
                    if end.y > maxY { return nil }
                    if let hit = obstacles.first(where: { obstacle in
                        let (a,b) = obstacle
                        return end.x+margin.x > a.x && cursor.x < b.x+margin.x &&
                            end.y+margin.y > a.y && cursor.y < b.y+margin.y
                    }) {
                        cursor.x = hit.1.x+margin.x
                        bottom = max(bottom,hit.1.y)
                        continue
                    }
                    origins.append(cursor)
                    cursor.x = end.x+margin.x
                    bottom = max(bottom,end.y)
                    break
                }
            }
            return origins
        }
        var lo: Float = 0, hi = 1/first.extent.y
        for _ in 0..<28 {
            let mid = (lo+hi)*0.5
            if place(mid) == nil { hi = mid } else { lo = mid }
        }
        guard lo > 0, let offsets = place(lo) else { throw ModelingError.invalid("Reduce the margin or unpin islands to make room.") }
        var output = values
        for (k,box) in movable.enumerated() {
            for i in box.ids { output[i] = offsets[k]+(values[i]-box.low)*(lo*box.scale) }
        }
        return output
    }
}

extension UVEditor {
    var paddingUV: UVPoint {
        let m = doc.activeMaterialObject
        return UVPoint(Float(margin)/Float(m.width),Float(margin)/Float(m.height))
    }
}
