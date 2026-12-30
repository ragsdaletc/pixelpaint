import Foundation
import simd

/// The mask of the Part mask node: 1 where a texel belongs to an object, a material slot or a vertex group.
struct PartMask: Hashable {
    enum Kind: String, CaseIterable { case object, material, vertexGroup }

    let kind: Kind
    /// The object's id, or the name of the slot or group (on any object).
    let part: String

    init(kind: Kind, part: String) {
        self.kind = kind
        self.part = part
    }

    init(_ node: GraphNode) {
        var by = Kind.object
        if case .option(let raw) = node.value("by") { by = Kind(rawValue: raw) ?? .object }
        var name = ""
        if case .option(let text) = node.value("part") { name = text }
        self.init(kind: by, part: name)
    }

    /// What can be chosen, as (stored value, name shown).
    static func choices(_ kind: Kind, in mesh: MeshData) -> [(value: String, title: String)] {
        switch kind {
        case .object:
            return mesh.objects.filter { !$0.group }.map { ($0.id.uuidString, $0.name) }
        case .material:
            return names(mesh.objects.indices.flatMap { mesh.objectSlots($0).map(\.name) })
        case .vertexGroup:
            return names(mesh.objects.flatMap { ($0.vertexGroups ?? []).filter { $0.material == nil }.map(\.name) })
        }
    }

    private static func names(_ all: [String]) -> [(value: String, title: String)] {
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }.map { ($0, $0) }
    }

    /// The triangles that belong to the part. A triangle needs all three corners in the group.
    func triangles(in mesh: MeshData) -> Set<Int> {
        var out = Set<Int>()
        for (i, item) in mesh.objects.enumerated() where !item.group {
            let first = item.indices.lowerBound / 3
            if kind == .object {
                if item.id.uuidString == part { out.formUnion(first..<(item.indices.upperBound / 3)) }
                continue
            }
            let groups = kind == .material ? mesh.objectSlots(i) : (item.vertexGroups ?? []).filter { $0.material == nil }
            guard let group = groups.first(where: { $0.name == part }) else { continue }
            for c in group.corners where c % 3 == 0 && group.covers(c) && c + 2 < item.indices.count { out.insert(first + c / 3) }
        }
        return out
    }

    /// One byte per texel, 255 inside. Nil when the model has no such part.
    /// Texels next to a face that no face covers take that face's value, so edges have no gaps.
    func bake(_ mesh: MeshData, material: Int, width: Int, height: Int) -> [UInt8]? {
        let chosen = triangles(in: mesh)
        guard !chosen.isEmpty, width > 0, height > 0 else { return nil }
        // 0 empty, 1 another part, 2 this part.
        var cells = [UInt8](repeating: 0, count: width * height)
        let size = SIMD2<Float>(Float(width), Float(height))
        for sub in mesh.submeshes where sub.materialIndex == material {
            for t in stride(from: sub.indexStart, to: sub.indexStart + sub.indexCount - 2, by: 3) {
                let mark: UInt8 = chosen.contains(t / 3) ? 2 : 1
                let a = mesh.vertices[Int(mesh.indices[t])].uv * size
                let b = mesh.vertices[Int(mesh.indices[t + 1])].uv * size
                let c = mesh.vertices[Int(mesh.indices[t + 2])].uv * size
                Self.fill(a, b, c, width: width, height: height) { cells[$0] = max(cells[$0], mark) }
            }
        }
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                var mark = cells[i]
                if mark == 0 {
                    search: for ny in max(0, y - 1)...min(height - 1, y + 1) {
                        for nx in max(0, x - 1)...min(width - 1, x + 1) where cells[ny * width + nx] != 0 {
                            mark = cells[ny * width + nx]
                            break search
                        }
                    }
                }
                if mark == 2 { out[i] = 255 }
            }
        }
        return out
    }

    /// Calls `body` with every texel whose middle is in the triangle.
    private static func fill(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, width: Int, height: Int,
                             _ body: (Int) -> Void) {
        let lo = simd_min(a, simd_min(b, c)), hi = simd_max(a, simd_max(b, c))
        guard lo.x.isFinite, lo.y.isFinite, hi.x.isFinite, hi.y.isFinite else { return }
        let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        guard abs(area) > 1e-10 else { return }
        let x0 = Int(max(0, min(Float(width), lo.x.rounded(.down)))), x1 = Int(max(0, min(Float(width), hi.x.rounded(.up))))
        let y0 = Int(max(0, min(Float(height), lo.y.rounded(.down)))), y1 = Int(max(0, min(Float(height), hi.y.rounded(.up))))
        for y in y0..<max(y0, y1) {
            for x in x0..<max(x0, x1) {
                let p = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
                let u = ((b.x - p.x) * (c.y - p.y) - (b.y - p.y) * (c.x - p.x)) / area
                let v = ((c.x - p.x) * (a.y - p.y) - (c.y - p.y) * (a.x - p.x)) / area
                if u >= -1e-4, v >= -1e-4, u + v <= 1.0001 { body(y * width + x) }
            }
        }
    }
}
