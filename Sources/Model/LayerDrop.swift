import Foundation
import CoreGraphics

/// One row of the layer list as laid out when a row is lifted, in list (content)
/// coordinates. Rows come in list order; a row's descendants follow it with a greater depth.
struct LayerDropRow: Equatable {
    let id: UUID
    let isGroup: Bool
    let minY: CGFloat
    let height: CGFloat
    /// Nesting depth in the flattened list (0 = top level).
    var depth: Int = 0

    var maxY: CGFloat { minY + height }
}

/// Press-and-hold reordering of the layer list: where a lifted row lands.
enum LayerDrop {
    /// Hold this long (finger or Pencil, moving at most `liftSlop`) to lift a row.
    static let liftDelay: TimeInterval = 0.35
    /// Dropping one row inside another: how much of the row counts, and how long to hover there.
    struct Into {
        let middle: ClosedRange<CGFloat>
        let delay: TimeInterval

        static let layers = Into(middle: 1.0 / 3.0...2.0 / 3.0, delay: 0.5)
        /// Any object can hold others, and that's what most moves there are for.
        static let objects = Into(middle: 0.2...0.8, delay: 0.2)
    }
    /// Within this distance of the list's top/bottom edge the list auto-scrolls.
    static let edgeScrollBand: CGFloat = 44
    /// Movement allowed during the hold before it stops counting as a hold.
    static let liftSlop: CGFloat = 10
    /// Auto-scroll speed (points per second) at the very edge.
    static let maxScrollSpeed: CGFloat = 700

    /// Where a row dragged to `y` lands. Rows exclude the dragged row and its descendants.
    /// Above all rows → above the first; below all → below the last top-level row (so not
    /// into an expanded group that ends the list). Over a group's middle
    /// after hovering there (`into`) → inside it (collapsed or not); otherwise
    /// the row splits at its half. Just under an expanded group's header is the top of its
    /// contents. Nil over the dragged row's own place (no move) or with nothing to drop on.
    static func resolve(rows: [LayerDropRow], y: CGFloat, dragged: UUID,
                        hoverOnGroup: TimeInterval, into: Into = .layers) -> (target: UUID, pos: DropPosition)? {
        let kept = keptIndices(rows: rows, dragged: dragged)
        guard let firstI = kept.first, let lastI = kept.last else { return nil }
        if y < rows[firstI].minY { return (rows[firstI].id, .above) }
        if y >= rows[lastI].maxY {
            let lastTop = kept.last { rows[$0].depth == 0 } ?? lastI
            return (rows[lastTop].id, .below)
        }
        guard let i = rowIndex(at: y, rows: rows, kept: kept) else { return nil }
        let row = rows[i]
        let f = fraction(y, in: row)
        if row.isGroup && hoverOnGroup >= into.delay && into.middle.contains(f) {
            return (row.id, .inside)
        }
        if f < 0.5 { return (row.id, .above) }
        if row.isGroup, let next = kept.first(where: { $0 > i }), rows[next].depth > row.depth {
            return (rows[next].id, .above)
        }
        return (row.id, .below)
    }

    /// The group whose middle is under `y` (the hover that can drop inside), if any.
    static func hoveredGroup(rows: [LayerDropRow], y: CGFloat, dragged: UUID, into: Into = .layers) -> UUID? {
        let kept = keptIndices(rows: rows, dragged: dragged)
        guard let i = rowIndex(at: y, rows: rows, kept: kept), rows[i].isGroup,
              into.middle.contains(fraction(y, in: rows[i])) else { return nil }
        return rows[i].id
    }

    /// Indices of the dragged row and the rows nested under it.
    static func excluded(rows: [LayerDropRow], dragged: UUID) -> Range<Int> {
        guard let d = rows.firstIndex(where: { $0.id == dragged }) else { return 0..<0 }
        var end = d + 1
        while end < rows.count && rows[end].depth > rows[d].depth { end += 1 }
        return d..<end
    }

    /// True if moving `id` to the slot would leave it exactly where it is (no undo step
    /// should be made). A refused move is not a no-op: the caller reports it.
    static func isNoOp(_ layers: [LayerNode], moving id: UUID, to target: UUID,
                       _ pos: DropPosition) -> Bool {
        guard id != target, let before = layers.location(of: id) else { return true }
        var probe = layers
        guard probe.move(id, to: target, pos) else { return false }
        guard let after = probe.location(of: id) else { return false }
        return after.parent == before.parent && after.index == before.index
    }

    /// Points per second to scroll while a lifted row is held at `viewportY` (0 = top of
    /// the visible list): negative scrolls up. Zero outside the edge bands; ramps up to
    /// `maxScrollSpeed` at the edge and past it.
    static func autoScrollSpeed(viewportY: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let band = min(edgeScrollBand, viewportHeight / 2)
        guard band > 0 else { return 0 }
        if viewportY < band {
            let depth = min(1, (band - viewportY) / band)
            return -maxScrollSpeed * depth
        }
        let bottom = viewportHeight - band
        if viewportY > bottom {
            let depth = min(1, (viewportY - bottom) / band)
            return maxScrollSpeed * depth
        }
        return 0
    }

    /// A finger y (scroll content coordinates) clamped to the visible part of the list,
    /// `offset ... offset + height` less a hair, so a finger past the list's edge (over the
    /// header or the settings below) drops at the edge row while auto-scroll moves the list.
    static func clampedContentY(y: CGFloat, offset: CGFloat, height: CGFloat) -> CGFloat {
        let top = offset
        let bottom = max(top, offset + height - 0.5)
        return min(bottom, max(top, y))
    }

    // MARK: - Helpers

    private static func keptIndices(rows: [LayerDropRow], dragged: UUID) -> [Int] {
        let skip = excluded(rows: rows, dragged: dragged)
        return rows.indices.filter { !skip.contains($0) }
    }

    private static func rowIndex(at y: CGFloat, rows: [LayerDropRow], kept: [Int]) -> Int? {
        kept.first { y >= rows[$0].minY && y < rows[$0].maxY }
    }

    private static func fraction(_ y: CGFloat, in row: LayerDropRow) -> CGFloat {
        row.height > 0 ? (y - row.minY) / row.height : 0
    }
}
