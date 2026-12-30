import Foundation
import simd

func uvCross(_ a: UVPoint, _ b: UVPoint) -> Float { a.x*b.y-a.y*b.x }

private struct UVBox {
    let ids: [Int]
    let low: UVPoint
    let size: UVPoint
    let scale: Float
    /// Turned a quarter, so straight edges stay on the pixel grid.
    var turned = false
    var extent: UVPoint { (turned ? UVPoint(size.y,size.x) : size)*scale }

    func place(_ p: UVPoint) -> UVPoint {
        let q = p-low
        return turned ? UVPoint(size.y-q.y,q.x) : q
    }
}

extension UVChart {
    func areas(_ t: Int, _ values: [UVPoint]) -> UVPoint {
        let i = t*3
        let a = position(i), b = position(i+1), c = position(i+2)
        let area = simd_length(simd_cross(b-a,c-a))
        let flat = abs(uvCross(values[i+1]-values[i],values[i+2]-values[i]))
        return UVPoint(area,flat)*0.5
    }

    /// Lays the islands out side by side. `rotate` allows quarter turns where that makes them fit
    /// better. Without `scale` every island keeps its size, whatever `normalize` asks for.
    func packed(_ values: [UVPoint], margin: UVPoint, normalize: Bool, rotate: Bool = false, scale: Bool = true,
                fixed: Set<Int>, ignoring skipped: Set<Int> = []) throws -> [UVPoint] {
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
            guard !scale || (area.x > 0 && area.y > 0) else { throw ModelingError.invalid("Unwrap or project zero-area islands before packing.") }
            let density = normalize && scale ? sqrt(area.x/area.y) : 1
            movable.append(UVBox(ids:ids,low:low,size:high-low,scale:density))
        }
        guard !movable.isEmpty else { return values }
        // Islands packed at this size before fit again, despite rounding.
        let slack: Float = scale ? 0 : 1e-5
        let maxX = 1-margin.x+slack, maxY = 1-margin.y+slack
        func place(_ movable: [UVBox], _ factor: Float) -> [UVPoint]? {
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
        func largest(_ boxes: [UVBox]) -> Float {
            var lo: Float = 0, hi = 1/max(boxes[0].extent.y,1e-9)
            for _ in 0..<28 {
                let mid = (lo+hi)*0.5
                if place(boxes,mid) == nil { hi = mid } else { lo = mid }
            }
            return lo
        }
        // As they are, then all lying down, then all standing up. Whatever fits best wins.
        var layouts = [movable]
        if rotate {
            layouts.append(movable.map { box in var b = box; b.turned = b.size.y > b.size.x; return b })
            layouts.append(movable.map { box in var b = box; b.turned = b.size.x > b.size.y; return b })
        }
        var best: (boxes: [UVBox], offsets: [UVPoint], factor: Float)?
        for layout in layouts {
            let boxes = layout.sorted {
                if $0.extent.y != $1.extent.y { return $0.extent.y > $1.extent.y }
                return $0.ids[0] < $1.ids[0]
            }
            let factor = scale ? largest(boxes) : 1
            // Turning has to be worth it.
            guard factor > (best?.factor ?? 0)*1.0001, let offsets = place(boxes,factor) else { continue }
            best = (boxes,offsets,factor)
        }
        guard let best else {
            throw ModelingError.invalid(scale ? "Reduce the margin or unpin islands to make room."
                                        : "The islands don't fit at their current size. Turn on Scale islands or reduce the margin.")
        }
        var output = values
        for (k,box) in best.boxes.enumerated() {
            for i in box.ids { output[i] = best.offsets[k]+box.place(values[i])*(best.factor*box.scale) }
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
