import UIKit
import simd

enum RegionTool: String, CaseIterable { case tap = "Tap", box = "Box", brush = "Brush", lasso = "Lasso" }
enum SelectionOp: String, CaseIterable {
    /// The default: each use of a tool starts a new selection.
    case replace = "Replace", add = "Add", subtract = "Subtract"
    func combine(_ old: Set<Int>, _ hits: Set<Int>) -> Set<Int> {
        switch self {
        case .replace: return hits
        case .add: return old.union(hits)
        case .subtract: return old.subtracting(hits)
        }
    }
}

struct RegionStroke {
    let tool: RegionTool
    let radius: CGFloat
    var points: [CGPoint]

    /// So short that it was meant as a tap: the Pencil always slides a little.
    var isTap: Bool {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let a = xs.min(), let b = xs.max(), let c = ys.min(), let d = ys.max() else { return true }
        return b-a <= 24 && d-c <= 24
    }

    var path: CGPath {
        let line = UIBezierPath()
        guard let start = points.first, let end = points.last else { return line.cgPath }
        if tool == .box {
            return UIBezierPath(rect: CGRect(x: start.x, y: start.y, width: end.x-start.x, height: end.y-start.y).standardized).cgPath
        }
        line.move(to: start)
        for p in points.dropFirst() { line.addLine(to: p) }
        if tool == .brush {
            if points.count == 1 {
                return UIBezierPath(ovalIn: CGRect(origin: start, size: .zero).insetBy(dx: -radius, dy: -radius)).cgPath
            }
            return line.cgPath.copy(strokingWithWidth: 2*radius, lineCap: .round, lineJoin: .round, miterLimit: 1)
        }
        line.close()
        return line.cgPath
    }
}

extension ModelEdit {
    var regionSelection: Set<Int> {
        get { uvEditor?.selected ?? selection }
        set {
            if let uvEditor { uvEditor.select(newValue) }
            else { selection = newValue }
        }
    }

    func tapSelection(_ id: Int?) {
        selection = id.map { selectionOp.combine(selection,[$0]) } ?? []
    }

    var selectionMesh: MeshData { mode == .object && !showBaseForHiddenFaces ? doc.paintMesh : doc.mesh }

    func visibleTriangles(_ visit: (Int, Int, Int) -> Void) {
        let mesh = selectionMesh
        for sub in mesh.submeshes where !doc.hiddenMaterials.contains(sub.materialIndex) {
            guard let owner = mesh.owner(sub), visible(owner), canEdit(owner), mesh.objects[owner].selectionLocked != true else { continue }
            if mode != .object && mesh.objects[owner].liveCurve == true { continue }
            for t in stride(from: sub.indexStart, to: sub.indexStart+sub.indexCount, by: 3) {
                if faceVisibility.contains(t, in: mesh.objects[owner]) { continue }
                visit(t/3, owner, sub.materialIndex)
            }
        }
    }

    // Sample actual mesh positions so visibility uses the same camera and depth as tapping.
    func regionHits(interior: (SIMD3<Float>,SIMD3<Float>,SIMD3<Float>) -> Bool,
                    edgeHit: (SIMD3<Float>,SIMD3<Float>) -> Bool,
                    _ matches: (SIMD3<Float>) -> Bool) -> Set<Int> {
        let vertices = selectionMesh.vertices
        let topo = mode == .object && !showBaseForHiddenFaces ? (doc.generated?.topology ?? topology) : topology
        var result = Set<Int>(), seen = Set<Int>()
        let uv = uvEditor
        visibleTriangles { t, owner, material in
            if let uv, !uv.chart.includes(triangle:t) { return }
            let start = t*3
            if mode == .object || mode == .face {
                let id = uv?.key(start) ?? (mode == .object ? owner : topo.faceID[t])
                if result.contains(id) { return }
                let a = vertices[topo.points[start]].position
                let b = vertices[topo.points[start+1]].position
                let c = vertices[topo.points[start+2]].position
                if matches((a+b+c)/3) || interior(a,b,c) { result.insert(id) }
                return
            }
            for i in start..<(start+3) {
                let id = uv?.key(i) ?? (mode == .vertex ? topo.points[i] : topo.sides[i])
                guard id >= 0, seen.insert(id).inserted else { continue }
                if mode == .vertex {
                    if matches(vertices[topo.points[i]].position) { result.insert(id) }
                } else {
                    let edge = topo.edges[id]
                    let a = vertices[edge.x].position, b = vertices[edge.y].position
                    if matches((a+b)/2) || edgeHit(a,b) { result.insert(id) }
                }
            }
        }
        if mode == .object {
            for (i,item) in selectionMesh.objects.enumerated() where item.isPath && visible(i) {
                for v in item.pathStrips.flatMap({ $0.dropFirst() }) {
                    let a = vertices[v-1].position, b = vertices[v].position
                    if matches(a) || matches(b) || edgeHit(a,b) { result.insert(i); break }
                }
            }
        }
        return result
    }
}

/// A swept disc between successive Pencil samples, in UV sheet points.
struct SelectionBrush {
    let start: CGPoint
    let end: CGPoint
    let radius: CGFloat

    private func near(_ p:CGPoint, _ a:CGPoint, _ b:CGPoint) -> Bool {
        let x = b.x-a.x, y = b.y-a.y
        let u = ((p.x-a.x)*x+(p.y-a.y)*y) / max(0.000001,x*x+y*y)
        let t = max(0,min(1,u))
        let dx = p.x-a.x-t*x, dy = p.y-a.y-t*y
        return dx*dx+dy*dy <= radius*radius
    }
    private func side(_ a:CGPoint, _ b:CGPoint, _ p:CGPoint) -> CGFloat {
        (b.x-a.x)*(p.y-a.y) - (b.y-a.y)*(p.x-a.x)
    }
    func contains(_ p:CGPoint) -> Bool { near(p,start,end) }
    func hitsEdge(_ a:CGPoint, _ b:CGPoint) -> Bool {
        if contains(a) || contains(b) || near(start,a,b) || near(end,a,b) { return true }
        return side(start,end,a)*side(start,end,b) < 0 && side(a,b,start)*side(a,b,end) < 0
    }
    func hitsTriangle(_ a:CGPoint, _ b:CGPoint, _ c:CGPoint) -> Bool {
        let u = side(a,b,start), v = side(b,c,start), w = side(c,a,start)
        if (u > 0 && v > 0 && w > 0) || (u < 0 && v < 0 && w < 0) { return true }
        return hitsEdge(a,b) || hitsEdge(b,c) || hitsEdge(c,a)
    }
}
