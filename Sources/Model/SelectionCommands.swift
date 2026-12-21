import Foundation

enum SelectionCommand: String, CaseIterable {
    case all = "Select all", none = "Select none", invert = "Invert"
    case linked = "Select linked", grow = "Grow", shrink = "Shrink"
    case boundary = "Boundary edges", material = "Active material"

    func available(_ mode: MeshMode, empty: Bool) -> Bool {
        switch self {
        case .boundary: return mode == .edge
        case .grow, .shrink, .linked: return mode != .object && !empty
        case .none: return !empty
        default: return true
        }
    }
}

extension ModelEdit {
    func selectUsing(_ command: SelectionCommand) {
        guard !busy, command.available(mode, empty: selection.isEmpty) else { return }
        beginSelection()
        defer { endSelection() }
        releaseIdle()
        if command == .none { selection = []; return }
        let topo = topology
        var candidates = Set<Int>()
        var neighbors = [Int:Set<Int>]()
        var buckets = [Int:Set<Int>]()
        let expand = command == .grow || command == .shrink || command == .linked
        visibleTriangles { t, object, material in
            if command == .material && material != doc.activeMaterial { return }
            if mode == .object { candidates.insert(object); return }
            let face = topo.faceID[t]
            if mode == .face { candidates.insert(face) }
            for i in (3*t)..<(3*t+3) {
                let edge = topo.sides[i]
                guard edge >= 0 else { continue } // exclude internal quad diagonals
                let a = topo.edges[edge].x, b = topo.edges[edge].y
                switch mode {
                case .vertex:
                    candidates.insert(a)
                    candidates.insert(b)
                    if expand {
                        neighbors[a,default: []].insert(b)
                        neighbors[b,default: []].insert(a)
                    }
                case .edge:
                    candidates.insert(edge)
                    if expand {
                        buckets[a,default: []].insert(edge)
                        buckets[b,default: []].insert(edge)
                    }
                case .face:
                    if expand { buckets[edge,default: []].insert(face) }
                case .object: break
                }
            }
        }
        if mode == .object && command != .material {
            for (i,item) in doc.mesh.objects.enumerated() where item.isPath && visible(i) { candidates.insert(i) }
        }
        let current = candidates.intersection(selection)
        switch command {
        case .all, .material: selection = candidates
        case .none: selection = []
        case .invert: selection = candidates.subtracting(mode == .object ? selectedObjects : selection)
        case .boundary:
            let map = topo.sideMap()
            selection = candidates.filter { map[$0].count == 1 }
        case .grow, .shrink, .linked:
            // Edges meet at vertices. Faces meet along an edge.
            for group in buckets.values {
                for id in group { neighbors[id, default: []].formUnion(group) }
            }
            if command == .shrink {
                selection = current.filter { (neighbors[$0] ?? []).isSubset(of: current) }
                return
            }
            var result = current
            var queue = Array(current)
            while let id = queue.popLast() {
                for next in neighbors[id] ?? [] where result.insert(next).inserted {
                    if command == .linked { queue.append(next) }
                }
            }
            selection = result
        }
    }
}
