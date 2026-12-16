import CoreGraphics

/// Sizing rules for floating panels and the channel chip grid.
enum PanelFit {
    /// A panel shows its whole content when it fits inside `available` minus a margin on
    /// each side; otherwise it takes that maximum height and scrolls.
    /// `minimum` (one list row) only guards against a degenerate measurement, such as insets
    /// read before any rows exist; a genuinely short panel keeps its own height. The
    /// available limit still wins.
    static func height(content: CGFloat, available: CGFloat, margin: CGFloat = 16,
                       minimum: CGFloat = 44) -> (height: CGFloat, scrolls: Bool) {
        let limit = available - 2 * margin
        let wanted = max(content, minimum)
        if wanted <= limit { return (wanted, false) }
        return (limit, true)
    }

    /// Splits items into rows of at most `perRow` (7 items -> 4 and 3).
    static func chipRows<T>(_ items: [T], perRow: Int = 4) -> [[T]] {
        guard perRow > 0, !items.isEmpty else { return [] }
        var rows: [[T]] = []
        var i = 0
        while i < items.count {
            rows.append(Array(items[i..<min(i + perRow, items.count)]))
            i += perRow
        }
        return rows
    }
}
