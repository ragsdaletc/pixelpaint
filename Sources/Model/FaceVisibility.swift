import Foundation

/// Temporary Model workspace visibility. Offsets stay local to an object so
/// editing another object's topology cannot shift the hidden faces.
struct FaceVisibility {
    private struct Entry {
        let count: Int
        var triangles = IndexSet()
    }
    private var hidden = [UUID: Entry]()
    private(set) var revision = 0
    var isEmpty: Bool { hidden.isEmpty }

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

    func applies(_ item: SceneItem) -> Bool { hidden[item.id]?.count == item.indices.count }

    func contains(_ side: Int, in item: SceneItem) -> Bool {
        guard let entry = hidden[item.id], entry.count == item.indices.count else { return false }
        return entry.triangles.contains((side-item.indices.lowerBound)/3)
    }

    func ranges(_ sub: Submesh, item: SceneItem) -> [Range<Int>] {
        let end = sub.indexStart + sub.indexCount
        guard let entry = hidden[item.id], entry.count == item.indices.count else { return [sub.indexStart..<end] }
        let base = item.indices.lowerBound
        var shown = IndexSet(integersIn: (sub.indexStart-base)/3..<(end-base)/3)
        shown.subtract(entry.triangles)
        return shown.rangeView.map { (base+3*$0.lowerBound)..<(base+3*$0.upperBound) }
    }
}

extension ModelEdit {
    func hideSelectedFaces() {
        guard mode == .face, !busy, !selection.isEmpty else { return }
        releaseIdle()
        faceVisibility.hide(selection, mesh: doc.mesh, topology: topology)
        selection = []
    }

    var showBaseForHiddenFaces: Bool {
        !faceVisibility.isEmpty && doc.mesh.objects.contains {
            faceVisibility.applies($0) && $0.modifiers?.contains(where: { $0.enabled }) == true
        }
    }
}
