#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct PopoverCardDrag {
    let changed: (DragGesture.Value) -> Void
    let ended: (DragGesture.Value) -> Void
}

struct ProviderMoveActions: ViewModifier {
    let provider: ProviderID?
    let order: [ProviderID]
    let store: UsageStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if let provider {
                if order.first != provider { Button("Move Up") { move(provider, by: -1) } }
                if order.last != provider { Button("Move Down") { move(provider, by: 1) } }
            }
        }
    }

    private func move(_ provider: ProviderID, by offset: Int) {
        withAnimation(PacemarkMotion.resolved(PacemarkMotion.reorder, .movement, reduceMotion: reduceMotion)) {
            store.moveProviderCard(provider, by: offset, in: order)
        }
    }
}

@MainActor @Observable
final class PopoverProviderReorder {
    struct Preview {
        let fragmentID: String
        let original: [ProviderID]
        let origin: CGPoint
        var order: [ProviderID]
    }

    private(set) var preview: Preview?
    private(set) var translation: CGSize = .zero
    private(set) var heldViewportHeight: CGFloat?
    @ObservationIgnored var viewport: CGRect = .zero
    @ObservationIgnored var gridFrame: CGRect = .zero
    @ObservationIgnored private var escapeMonitor: Any?
    @ObservationIgnored private var cancelledStart: CGPoint?

    func track(_ value: DragGesture.Value, from id: String, fragments: [PopoverCardFragment],
               order: [ProviderID], metrics: AccountColumnsMetrics) {
        guard cancelledStart != value.startLocation,
              let source = fragments.first(where: { $0.id == id }),
              let provider = source.providerID, let bounds = source.fixedBounds,
              let index = order.firstIndex(of: provider), order.count > 1 else { return }
        if preview == nil {
            let origin = CGPoint(x: metrics.columnX(source.column), y: CGFloat(bounds.lowerBound))
            preview = Preview(fragmentID: id, original: order, origin: origin, order: order)
            let start = value.startLocation
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                self?.cancelledStart = start
                self?.finish()
                return nil
            }
        }
        guard preview?.fragmentID == id else { return }
        translation = value.translation
        guard viewport.contains(value.location) else { return }
        let x = value.location.x - gridFrame.minX
        let y = value.location.y - gridFrame.minY
        let rightColumn = (metrics.columnWidth + metrics.columnX(1)) / 2
        let column = fragments.contains(where: { $0.column == 1 }) && x >= rightColumn ? 1 : 0
        let target = fragments.filter { $0.column == column && !$0.isSpend }.min { lhs, rhs in
            distance(from: y, to: lhs.fixedBounds) < distance(from: y, to: rhs.fixedBounds)
        }
        guard let targetID = target?.providerID, let destination = order.firstIndex(of: targetID) else { return }
        var result = order
        result.remove(at: index)
        result.insert(provider, at: destination)
        if preview?.order != result { preview?.order = result }
    }

    private func distance(from y: CGFloat, to bounds: Range<Double>?) -> CGFloat {
        guard let bounds else { return .infinity }
        return max(CGFloat(bounds.lowerBound) - y, y - CGFloat(bounds.upperBound), 0)
    }

    func finish() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        preview = nil
        translation = .zero
    }

    func holdViewport(at height: CGFloat) { heldViewportHeight = height }

    func close() {
        endTracking()
        heldViewportHeight = nil
    }

    func endTracking() {
        finish()
        cancelledStart = nil
    }
}

@MainActor @Observable
final class PopoverAccountReorder {
    struct Preview {
        let source: AccountKey
        let order: [AccountKey]
        let frames: [AccountKey: CGRect]
        let rowHeight: CGFloat
        var target: AccountKey
        var translation: CGSize
    }

    private(set) var preview: Preview?
    @ObservationIgnored var regions = LedgerDragHitRegions()
    @ObservationIgnored var origin: LedgerDragHitRegions.Target?
    @ObservationIgnored private var cancelledStart: CGPoint?
    @ObservationIgnored private var escapeMonitor: Any?

    static func destination(at point: CGPoint, in bounds: CGRect, order: [AccountKey],
                            frames: [AccountKey: CGRect]) -> AccountKey? {
        guard bounds.contains(point) else { return nil }
        return order.filter { frames[$0] != nil }.min {
            abs((frames[$0]?.midY ?? 0) - point.y) < abs((frames[$1]?.midY ?? 0) - point.y)
        }
    }

    func track(_ value: DragGesture.Value, source: AccountKey, order: [AccountKey], viewport: CGRect) {
        guard cancelledStart != value.startLocation, order.count > 1, let row = regions.accounts[source] else { return }
        if preview == nil {
            preview = Preview(source: source, order: order, frames: regions.accounts, rowHeight: row.height,
                              target: source, translation: .zero)
            let start = value.startLocation
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                self?.cancelledStart = start
                self?.finish()
                return nil
            }
        }
        guard let current = preview, current.source == source, current.order == order else { return }
        preview?.translation = value.translation
        preview?.target = Self.destination(at: value.location, in: regions.card.intersection(viewport),
                                            order: order, frames: current.frames) ?? source
    }

    func drop(_ value: DragGesture.Value, source: AccountKey, order: [AccountKey], viewport: CGRect,
              move: (AccountKey, AccountKey) -> Void) {
        defer {
            finish()
            cancelledStart = nil
        }
        guard let preview, preview.source == source, preview.order == order,
              let target = Self.destination(at: value.location, in: regions.card.intersection(viewport),
                                            order: order, frames: preview.frames), target != source else { return }
        move(source, target)
    }

    func displacement(for key: AccountKey, gap: CGFloat) -> CGSize {
        guard let preview else { return .zero }
        if key == preview.source { return preview.translation }
        guard let origin = preview.order.firstIndex(of: preview.source),
              let target = preview.order.firstIndex(of: preview.target),
              let index = preview.order.firstIndex(of: key) else { return .zero }
        let distance = preview.rowHeight + gap
        if origin < index, index <= target { return CGSize(width: .zero, height: -distance) }
        if target <= index, index < origin { return CGSize(width: .zero, height: distance) }
        return .zero
    }

    func finish() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        preview = nil
    }
}

struct PopoverProviderGrid<Card: View>: View {
    let baseSlots: [PopoverColumnSlot]
    let basePlan: AccountColumnsPlan
    let metrics: AccountColumnsMetrics
    let viewportHeight: CGFloat
    let reorder: PopoverProviderReorder
    let columns: PopoverPlanModel
    let store: UsageStore
    var bottomAllowance: (PopoverCardFragment) -> CGFloat = { _ in 0 }
    @ViewBuilder let card: (PopoverCardFragment, PopoverCardDrag?) -> Card
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let baseFragments = PopoverCardFragment.fragments(slots: baseSlots, plan: basePlan, bottomAllowance: bottomAllowance)
        let original = baseFragments.compactMap { $0.isFirstFragment ? $0.providerID : nil }
        let preview = reorder.preview.flatMap { $0.original == original ? $0 : nil }
        let order = preview?.order ?? original
        let slots = preview == nil ? baseSlots : reorderedSlots(in: order)
        let plan = preview == nil ? basePlan : reorderedPlan(for: slots)
        let fragments = preview == nil ? baseFragments : PopoverCardFragment.fragments(
            slots: slots, plan: plan, bottomAllowance: bottomAllowance
        )
        PopoverColumnsLayout(columnCount: plan.columnCount, metrics: metrics,
                             fixedFragments: store.accountLayout == .ledger ? fragments : nil) {
            ForEach(Array(fragments.enumerated()), id: \.element.id) { index, fragment in
                let dragged = preview?.fragmentID == fragment.id
                let cardDrag = store.accountLayout == .ledger && original.count > 1
                    && fragment.providerID != nil ? PopoverCardDrag { value in
                        reorder.track(value, from: fragment.id, fragments: baseFragments, order: original, metrics: metrics)
                    } ended: { value in
                        drop(value, from: fragment.id, fragments: baseFragments, original: original)
                    } : nil
                card(fragment, cardDrag)
                    .modifier(PopoverProviderLift(fragment: fragment, metrics: metrics, reorder: reorder, active: dragged))
                    .layoutValue(key: PopoverColumn.self, value: fragment.column)
                    .layoutValue(key: PopoverSpendCard.self, value: fragment.isSpend)
                    .accessibilityIdentifier("popover.card.\(fragment.id)")
                    .accessibilitySortPriority(Double(fragments.count - index))
                    .modifier(ProviderMoveActions(provider: fragment.isFirstFragment ? fragment.providerID : nil,
                                                 order: original, store: store))
            }
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.reorder, .movement, reduceMotion: reduceMotion), value: order)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { reorder.gridFrame = $0 }
    }

    private func reorderedSlots(in order: [ProviderID]) -> [PopoverColumnSlot] {
        let groups = Dictionary(grouping: baseSlots, by: \.providerID)
        return order.flatMap { groups[$0] ?? [] } + (groups[nil] ?? [])
    }

    private func reorderedPlan(for slots: [PopoverColumnSlot]) -> AccountColumnsPlan {
        AccountColumnsPlanner.reordered(basePlan, from: baseSlots.map(\.placeholderItem),
                                        to: slots.map(\.placeholderItem))
    }

    private func drop(_ value: DragGesture.Value, from id: String, fragments: [PopoverCardFragment],
                      original: [ProviderID]) {
        defer { reorder.endTracking() }
        guard reorder.preview?.fragmentID == id else { return }
        guard reorder.viewport.contains(value.location) else { return }
        reorder.track(value, from: id, fragments: fragments, order: original, metrics: metrics)
        guard let preview = reorder.preview, preview.original == original, preview.order != original else { return }
        if basePlan.columnCount == 2 {
            reorder.holdViewport(at: viewportHeight)
            columns.keepSplitForProviderReorder(reorderedPlan(for: reorderedSlots(in: preview.order)))
        }
        store.reorderProviderCards(preview.order, from: original)
    }
}

private struct PopoverProviderLift: ViewModifier {
    let fragment: PopoverCardFragment
    let metrics: AccountColumnsMetrics
    let reorder: PopoverProviderReorder
    let active: Bool
    func body(content: Content) -> some View {
        let displacement: CGSize
        if active, let preview = reorder.preview, let bounds = fragment.fixedBounds {
            let offset = reorder.translation
            displacement = CGSize(width: preview.origin.x - metrics.columnX(fragment.column) + offset.width,
                                  height: preview.origin.y - CGFloat(bounds.lowerBound) + offset.height)
        } else {
            displacement = .zero
        }
        return content.modifier(PopoverReorderLift(active: active, displacement: displacement))
    }
}

struct PopoverReorderLift: ViewModifier {
    let active: Bool
    let displacement: CGSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.pacemarkTuning) private var tuning

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        return content
            .shadow(color: active ? .black.opacity(dark ? tuning.darkShadowOpacity : tuning.lightShadowOpacity) : .clear,
                    radius: dark ? tuning.darkShadowRadius : tuning.lightShadowRadius,
                    y: dark ? tuning.darkShadowY : tuning.lightShadowY)
            .offset(displacement)
            .zIndex(active ? 1 : 0)
    }
}
