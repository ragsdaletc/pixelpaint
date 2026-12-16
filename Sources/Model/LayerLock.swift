import Foundation

/// Full layer lock rules. A locked layer or group can't be painted, moved, deleted,
/// regrouped, renamed or have its settings changed; everything inside a locked group is
/// locked too. Selecting, hiding/showing and duplicating stay allowed.
extension Array where Element == LayerNode {
    /// True if the node or any group it sits in is locked.
    func isLocked(_ id: UUID) -> Bool {
        for n in self {
            if n.id == id { return n.locked }
            if n.children.find(id) != nil {
                return n.locked || n.children.isLocked(id)
            }
        }
        return false
    }

    /// True if any node in this tree (at any depth) is locked.
    func containsLock() -> Bool {
        contains { $0.locked || $0.children.containsLock() }
    }

    /// False if a lock forbids the move: the moved node is locked (itself or by its group,
    /// so it can't leave a locked group either), or it would land in a locked group.
    /// Only lock rules; `move` checks the rest.
    func canMove(_ id: UUID, to target: UUID, _ pos: DropPosition) -> Bool {
        guard find(id) != nil, let loc = location(of: target) else { return false }
        if isLocked(id) { return false }
        let destination = pos == .inside ? target : loc.parent
        if let d = destination, isLocked(d) { return false }
        return true
    }
}
