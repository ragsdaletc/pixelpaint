import UIKit
import simd

enum RegionTool: String, CaseIterable { case tap = "Tap", box = "Box", brush = "Brush", lasso = "Lasso" }
enum SelectionOp: String, CaseIterable {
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
    func visibleTriangles(_ visit: (Int, Int, Int) -> Void) {
        let mesh = mode == .object ? doc.paintMesh : doc.mesh
        for sub in mesh.submeshes where !doc.hiddenMaterials.contains(sub.materialIndex) {
            guard let owner = mesh.owner(sub), visible(owner) else { continue }
            if mode != .object && mesh.objects[owner].liveCurve == true { continue }
            for t in stride(from: sub.indexStart, to: sub.indexStart+sub.indexCount, by: 3) {
                visit(t/3, owner, sub.materialIndex)
            }
        }
    }

    // Sample actual mesh positions so visibility uses the same camera and depth as tapping.
    func regionHits(interior: (SIMD3<Float>,SIMD3<Float>,SIMD3<Float>) -> Bool,
                    edgeHit: (SIMD3<Float>,SIMD3<Float>) -> Bool,
                    _ matches: (SIMD3<Float>) -> Bool) -> Set<Int> {
        let vertices = (mode == .object ? doc.paintMesh : doc.mesh).vertices
        let topo = mode == .object ? (doc.generated?.topology ?? topology) : topology
        var result = Set<Int>(), seen = Set<Int>()
        visibleTriangles { t, owner, _ in
            let start = t*3
            if mode == .object || mode == .face {
                let id = mode == .object ? owner : topo.faceID[t]
                if result.contains(id) { return }
                let a = vertices[topo.points[start]].position
                let b = vertices[topo.points[start+1]].position
                let c = vertices[topo.points[start+2]].position
                if matches((a+b+c)/3) || interior(a,b,c) { result.insert(id) }
                return
            }
            for i in start..<(start+3) {
                let id = mode == .vertex ? topo.points[i] : topo.sides[i]
                guard id >= 0, seen.insert(id).inserted else { continue }
                if mode == .vertex {
                    if matches(vertices[id].position) { result.insert(id) }
                } else {
                    let edge = topo.edges[id]
                    let a = vertices[edge.x].position, b = vertices[edge.y].position
                    if matches((a+b)/2) || edgeHit(a,b) { result.insert(id) }
                }
            }
        }
        return result
    }
}
