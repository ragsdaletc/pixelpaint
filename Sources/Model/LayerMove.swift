import Foundation
import CoreGraphics

/// Where a dragged layer lands relative to the row it's dropped on.
enum DropPosition: Equatable {
    case above, below, inside

    /// `fraction` is how far down the target row the drop happened (0 = top edge).
    /// Groups accept drops on their middle third; other rows split at the halfway line.
    static func from(fraction: CGFloat, targetIsGroup: Bool) -> DropPosition {
        if targetIsGroup {
            if fraction < 1.0 / 3.0 { return .above }
            if fraction > 2.0 / 3.0 { return .below }
            return .inside
        }
        return fraction < 0.5 ? .above : .below
    }
}

extension Array where Element == LayerNode {
    /// True if `id` is `ancestor` or anywhere inside it.
    func isSelfOrDescendant(_ id: UUID, of ancestor: UUID) -> Bool {
        guard let a = find(ancestor) else { return false }
        if a.id == id { return true }
        return a.children.find(id) != nil
    }

    /// Moves a layer next to (or into) another. Index 0 is the top of the stack.
    /// Returns false and leaves the tree unchanged if the move isn't allowed.
    @discardableResult
    mutating func move(_ id: UUID, to target: UUID, _ pos: DropPosition) -> Bool {
        guard id != target, let targetNode = find(target), find(id) != nil else { return false }
        if pos == .inside && !targetNode.isGroup { return false }
        if isSelfOrDescendant(target, of: id) { return false }
        if !canMove(id, to: target, pos) { return false }
        var copy = self
        guard let node = copy.removeNode(id), let loc = copy.location(of: target) else { return false }
        switch pos {
        case .above: copy.insertNode(node, parent: loc.parent, at: loc.index)
        case .below: copy.insertNode(node, parent: loc.parent, at: loc.index + 1)
        case .inside: copy.insertNode(node, parent: target, at: 0)
        }
        self = copy
        return true
    }
}
