import Foundation

/// Session visibility shared by all workspaces. Offsets stay local to an object so
/// editing another object's topology cannot shift the hidden faces.
struct FaceVisibility {
    private struct Entry {
        let count: Int
        var triangles = IndexSet()
    }
    private var hidden = [UUID: Entry]()
    private(set) var revision = 0
    var isEmpty: Bool { hidden.isEmpty }
    var showHidden = false {
        didSet { if oldValue != showHidden { revision &+= 1 } }
    }

    func visibleRanges(_ sub: Submesh, in mesh: MeshData) -> [Range<Int>] {
        guard !showHidden, !isEmpty, let owner = mesh.owner(sub) else {
            return [sub.indexStart..<(sub.indexStart + sub.indexCount)]
        }
        return ranges(sub, item: mesh.objects[owner])
    }


    var estimatedBytes: Int {
        hidden.values.reduce(0) { $0 + 64 + $1.triangles.count * MemoryLayout<Int>.stride }
    }

    // Keep revisions monotonic even after undo branches or a temporary reveal.
    mutating func restoreHidden(_ snapshot: FaceVisibility) {
        hidden = snapshot.hidden
        revision &+= 1
    }

    mutating func hide(_ faces: Set<Int>, mesh: MeshData, topology: EditTopology) {
        for item in mesh.objects where !item.group && item.liveCurve != true {
            var entry = hidden[item.id] ?? Entry(count: item.indices.count)
            if entry.count != item.indices.count { entry = Entry(count: item.indices.count) }
            for side in stride(from: item.indices.lowerBound, to: item.indices.upperBound, by: 3)
                where faces.contains(topology.faceID[side/3]) {
                entry.triangles.insert((side-item.indices.lowerBound)/3)
            }
            if !entry.triangles.isEmpty { hidden[item.id] = entry }
        }
        revision &+= 1
    }

    mutating func reveal() {
        hidden.removeAll()
        revision &+= 1
    }

    func applies(_ item: SceneItem) -> Bool { !showHidden && hidden[item.id]?.count == item.indices.count }

    func contains(_ side: Int, in item: SceneItem) -> Bool {
        guard !showHidden, let entry = hidden[item.id], entry.count == item.indices.count else { return false }
        return entry.triangles.contains((side-item.indices.lowerBound)/3)
    }

    func ranges(_ sub: Submesh, item: SceneItem) -> [Range<Int>] {
        let end = sub.indexStart + sub.indexCount
        guard !showHidden, let entry = hidden[item.id], entry.count == item.indices.count else { return [sub.indexStart..<end] }
        let base = item.indices.lowerBound
        var shown = IndexSet(integersIn: (sub.indexStart-base)/3..<(end-base)/3)
        shown.subtract(entry.triangles)
        return shown.rangeView.map { (base+3*$0.lowerBound)..<(base+3*$0.upperBound) }
    }
}

extension ModelEdit {
    // Turning the override off should keep any still-visible selection so
    // the user can immediately retry Hide after the warning.
    func retainVisibleSelection() {
        guard !faceVisibility.showHidden, !faceVisibility.isEmpty, mode != .object,
              !selection.isEmpty, !busy else { return }
        var kept = Set<Int>()
        visibleTriangles { t, _, _ in
            if mode == .face {
                let id = topology.faceID[t]
                if selection.contains(id) { kept.insert(id) }
            } else {
                for i in (3*t)..<(3*t+3) {
                    let id = mode == .vertex ? topology.points[i] : topology.sides[i]
                    if selection.contains(id) { kept.insert(id) }
                }
            }
        }
        if kept != selection {
            releaseIdle()
            selection = kept
        }
    }

    func hideSelectedFaces() {
        guard mode == .face, !busy, !selection.isEmpty else { return }
        guard !doc.faceVisibility.showHidden else {
            doc.errorMessage = "Turn off Show Hidden Faces in View before hiding more faces."
            return
        }
        releaseIdle()
        let previous = faceVisibility
        let before = SelectionState(self)
        faceVisibility.hide(selection, mesh: doc.mesh, topology: topology)
        selection = []
        doc.undo.pushVisibility(self, previous, before)
        doc.refreshUndoState()
    }

    func unhideAllFaces() {
        guard !busy, !faceVisibility.isEmpty else { return }
        releaseIdle()
        let previous = faceVisibility
        let before = SelectionState(self)
        faceVisibility.reveal()
        doc.undo.pushVisibility(self, previous, before)
        doc.refreshUndoState()
    }

    var showBaseForHiddenFaces: Bool { doc.showBaseForHiddenFaces }
}

extension PaintDocument {
    var showBaseForHiddenFaces: Bool {
        !faceVisibility.isEmpty && !faceVisibility.showHidden && mesh.objects.contains {
            faceVisibility.applies($0) && $0.modifiers?.contains(where: { $0.enabled }) == true
        }
    }
}
