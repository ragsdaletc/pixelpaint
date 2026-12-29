import Foundation
import simd

extension UVChart {
    /// Resizes islands so each covers the sheet in proportion to its size on the model. Every island
    /// keeps its center, turn and shape; nothing is packed. Pinned islands stay, and when some are
    /// chosen the others are matched to them. A single island is matched to the rest of `shown`;
    /// otherwise the chosen islands keep their total size. Nil when there is nothing to compare with.
    func matchingSize(_ values: [UVPoint], islands chosen: Set<Int>, shown: Set<Int>) -> [UVPoint]? {
        let groups = self.groups
        var areas = [Int: UVPoint]()
        for (key, corners) in groups {
            let area = corners.reduce(UVPoint.zero) { $1 % 3 == 0 ? $0 + self.areas($1 / 3, values) : $0 }
            if area.x > 0, area.y > 0 { areas[key] = area }
        }
        let usable = chosen.filter { areas[$0] != nil }
        let fixed = usable.filter { !pinned.isDisjoint(with: groups[$0] ?? []) }
        let moving = usable.subtracting(fixed)
        guard !moving.isEmpty else { return nil }
        let reference = !fixed.isEmpty ? fixed : moving.count == 1 ? shown.subtracting(moving) : moving
        let total = reference.reduce(UVPoint.zero) { $0 + (areas[$1] ?? .zero) }
        guard total.x > 0, total.y > 0 else { return nil }
        var result = values
        for key in moving {
            guard let corners = groups[key], let area = areas[key] else { continue }
            let scale = sqrt(total.y / total.x * area.x / area.y)
            guard scale.isFinite, scale > 0 else { continue }
            var low = UVPoint(repeating: .infinity), high = -low
            for i in corners { low = simd_min(low, values[i]); high = simd_max(high, values[i]) }
            let center = (low + high) / 2
            for i in corners { result[i] = center + (values[i] - center) * scale }
        }
        return result
    }
}

extension UVEditor {
    /// Match 3D size: the islands with something selected, or everything shown.
    func matchSize() {
        let shown = Set(visibleTriangles.map { chart.island[$0] })
        let picked = Set(affected.map { chart.island[$0 / 3] })
        guard let values = chart.matchingSize(uv, islands: picked.isEmpty ? shown : picked, shown: shown) else {
            doc.flash("There is no other island to match.")
            return
        }
        commit(values)
        guard doc.errorMessage == nil else { return }
        let overlapping = Set(chart.overlaps(uv, visible: visibleTriangles).map { chart.island[$0] }).count
        let outside = Set(visibleCorners.filter { uv[$0].min() < -0.0001 || uv[$0].max() > 1.0001 }.map { chart.island[$0 / 3] }).count
        if overlapping > 0 { doc.flash("Sizes matched. \(overlapping) islands overlap now.") }
        else if outside > 0 { doc.flash("Sizes matched. \(outside) \(outside == 1 ? "island leaves" : "islands leave") the sheet.") }
        else { doc.flash("Sizes matched.") }
    }
}
