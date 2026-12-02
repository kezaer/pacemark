import SwiftUI
import PacemarkCore

/// KTD3: places the popover's card fragments into the columns `PopoverPlanModel` resolved.
/// Ledger renders the fixed placement directly. Compatibility cards stack measured subviews
/// in the columns carried on their layout values.
struct PopoverColumnsLayout: Layout {
    var columnCount: Int
    var metrics: AccountColumnsMetrics = .popover
    var fixedFragments: [PopoverCardFragment]?

    /// Every card is measured at the one card width whatever the proposal, so one stacking
    /// serves the whole pass; SwiftUI rebuilds the cache when the subviews change.
    struct Cache {
        var columnCount: Int?
        var metrics: AccountColumnsMetrics?
        var columns: [Column]?
        var fixedFragments: [PopoverCardFragment]?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let columns = stacked(subviews, cache: &cache)
        return CGSize(
            width: metrics.gridWidth(columns: columnCount),
            height: columns.map(\.height).max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let card = ProposedViewSize(width: metrics.columnWidth, height: nil)
        for column in stacked(subviews, cache: &cache) {
            for (index, y) in column.tops {
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + metrics.columnX(column.index), y: bounds.minY + y),
                    anchor: .topLeading,
                    proposal: card
                )
            }
        }
    }

    private func stacked(_ subviews: Subviews, cache: inout Cache) -> [Column] {
        if let columns = cache.columns, cache.fixedFragments == fixedFragments,
           cache.columnCount == columnCount, cache.metrics == metrics { return columns }
        let columns = fixedFragments.flatMap { fixedColumns($0, subviewCount: subviews.count) } ?? stack(subviews)
        cache.columnCount = columnCount
        cache.metrics = metrics
        cache.columns = columns
        cache.fixedFragments = fixedFragments
        return columns
    }

    struct Column {
        let index: Int
        var tops: [(Int, CGFloat)] = []
        var height: CGFloat = 0
    }

    private func fixedColumns(_ fragments: [PopoverCardFragment], subviewCount: Int) -> [Column]? {
        guard !fragments.isEmpty, fragments.count == subviewCount else { return nil }
        var columns = (0..<columnCount).map { Column(index: $0) }
        for (index, fragment) in fragments.enumerated() {
            guard let bounds = fragment.fixedBounds else { return nil }
            columns[fragment.column].tops.append((index, CGFloat(bounds.lowerBound)))
            columns[fragment.column].height = CGFloat(bounds.upperBound)
        }
        return columns
    }

    /// Each column top to bottom, using the card gaps from the planner. A subview with no height (the spend card
    /// when no API surface is on) takes no gap.
    private func stack(_ subviews: Subviews) -> [Column] {
        let count = max(columnCount, 1)
        var columns = (0..<count).map { Column(index: $0) }
        let card = ProposedViewSize(width: metrics.columnWidth, height: nil)
        for (index, subview) in subviews.enumerated() {
            let height = subview.sizeThatFits(card).height
            guard height > 0 else { continue }
            let column = min(max(subview[PopoverColumn.self], 0), count - 1)
            let gap = metrics.gap(beforeSpend: subview[PopoverSpendCard.self])
            let y = columns[column].tops.isEmpty ? 0 : columns[column].height + gap
            columns[column].tops.append((index, y))
            columns[column].height = y + height
        }
        return columns
    }
}

struct PopoverColumn: LayoutValueKey {
    static let defaultValue = 0
}

struct PopoverSpendCard: LayoutValueKey {
    static let defaultValue = false
}

/// KTD3 / KTD10: a provider card's account stack — a leading-aligned `VStack` — that reports
/// each account's height to the popover's plan as it places it. The sizes are ones layout
/// already computed, so measuring costs nothing extra; a geometry reader on every account cost
/// about 90ms per open at the 20-account envelope.
struct ColumnItemsStack: Layout {
    var spacing: CGFloat
    var report: (@Sendable (String, CGFloat) -> Void)?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        guard !sizes.isEmpty else { return .zero }
        return CGSize(
            width: proposal.width ?? sizes.map(\.width).max() ?? 0,
            height: sizes.map(\.height).reduce(0, +) + spacing * CGFloat(sizes.count - 1)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = ProposedViewSize(width: bounds.width, height: nil)
        var y = bounds.minY
        for subview in subviews {
            let height = subview.sizeThatFits(width).height
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: width)
            if let report, let id = subview[ColumnItemID.self] { report(id, height) }
            y += height + spacing
        }
    }
}

struct ColumnItemID: LayoutValueKey {
    static let defaultValue: String? = nil
}
