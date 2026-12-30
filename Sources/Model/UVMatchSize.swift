import Foundation
import simd

extension UVChart {
    /// Resizes islands so each covers the sheet in proportion to its size on the model. Every island
    /// keeps its center, turn and shape; nothing is packed. Pinned islands stay, and when some are
    /// chosen the others are matched to them. A single island is matched to the rest of `shown`;
    /// otherwise the chosen islands keep their total size. Nil when there is nothing to compare with.
    /// `pixels` is how many pixels the texture of a triangle has, so objects with textures of
    /// different sizes end up with pixels of the same size.
    func matchingSize(_ values: [UVPoint], islands chosen: Set<Int>, shown: Set<Int>,
                      pixels: (Int) -> Float = { _ in 1 }) -> [UVPoint]? {
        let groups = self.groups
        var areas = [Int: UVPoint]()
        for (key, corners) in groups {
            var area = UVPoint.zero
            for i in corners where i % 3 == 0 { area += self.areas(i / 3, values) * UVPoint(1, pixels(i / 3)) }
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

extension PaintDocument {
    /// How many squares the checker has across a material's texture. The largest texture has 16, and
    /// a smaller one has fewer, so a square always stands for the same number of pixels.
    func checkerSquares(_ material: Int) -> SIMD2<Float> {
        guard let m = materials[safe: material], let side = materials.map({ max($0.width, $0.height) }).max() else { return SIMD2(16, 16) }
        return SIMD2(Float(m.width), Float(m.height)) * 16 / Float(side)
    }
}

extension UVEditor {
    /// Match 3D size: the islands with something selected, or everything shown.
    func matchSize() {
        let shown = Set(visibleTriangles.map { chart.island[$0] })
        let picked = Set(affected.map { chart.island[$0 / 3] })
        var sizes = [Int: Float]()
        for sub in chart.mesh.submeshes {
            guard let m = doc.materials[safe: sub.materialIndex] else { continue }
            for t in sub.indexStart / 3..<(sub.indexStart + sub.indexCount) / 3 { sizes[t] = Float(m.width * m.height) }
        }
        // Without a material there's no texture yet; it counts as the largest one.
        let largest = sizes.values.max() ?? 1
        guard let values = chart.matchingSize(uv, islands: picked.isEmpty ? shown : picked, shown: shown,
                                              pixels: { sizes[$0] ?? largest }) else {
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
