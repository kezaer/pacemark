#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct LedgerSectionView: View {
    let provider: ProviderID
    let name: String
    let entries: [ProviderAccountEntry]
    let fragment: Range<Int>?
    let capability: CapabilityRecoveryPresentation?
    let percentageMode: UsagePercentageMode
    let now: Date
    let paceTolerance: PaceTolerance
    var usesEmailAsName = false
    var capabilityMessage: String?
    var pollInterval = LaneSchedule.chosenInterval(minutes: Preferences.defaultIntervalMinutes)
    var actions: LedgerAccountActions?
    var retryProvider: () -> Void = {}
    var readings: [AccountKey: LedgerRowRecipe] = [:]
    var expanded: Set<AccountKey> = []
    var toggleExpansion: ((AccountKey) -> Void)?
    /// R6: the store's recent-rate hints (engine key → window id → text).
    var recentRateHints: [AccountKey: [String: String]] = [:]

    @State private var width = CGFloat(LedgerMetrics.columns.columnWidth)
    @State private var connectedAccounts: Set<AccountKey> = []

    static func bankedLabel(_ count: Int) -> String {
        count < 100 ? count.formatted() : "99+"
    }

    static func collapsedBankedCount(for recipe: LedgerRowRecipe, isRemembered: Bool, isExpanded: Bool) -> Int? {
        guard !(isExpanded && recipe.canExpand), recipe.message == nil || isRemembered else { return nil }
        return recipe.primary?.bankedResets
    }

    private static func bankedWidth(_ count: Int) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let label = bankedLabel(count) as NSString
        return ceil(label.size(withAttributes: [.font: font]).width) + PDS.Metrics.rowMark + 3 * PDS.Space.xs
    }

    var body: some View {
        let _ = BenchCounters.hit("LedgerSectionView")
        let rows = fragment.map { entries[$0] } ?? entries[...]
        let recipes = rows.map { entry in
            readings[entry.account.key] ?? Self.recipe(
                for: entry, percentageMode: percentageMode, now: now, paceTolerance: paceTolerance
            )
        }
        let accounts = zip(rows, recipes)
        let hasExpandedRows = accounts.contains { entry, recipe in
            recipe.canExpand && expanded.contains(entry.account.key)
        }
        let shownWindows = accounts.compactMap { entry, recipe -> LedgerRowRecipe.Window? in
            guard recipe.message == nil, !(recipe.canExpand && expanded.contains(entry.account.key)) else { return nil }
            return recipe.primary
        }
        let kinds = Set(shownWindows.map(\.value.window.kind.persistentID))
        let column = kinds.count == 1 ? shownWindows.first?.column : kinds.isEmpty && provider == .copilot ? "Month" : nil
        let paceHeading = hasExpandedRows ? "PACE" : "PACE · \((column ?? "LIMIT").uppercased())"
        let showsPrimaryLabel = hasExpandedRows || kinds.count > 1
        let identities = rows.map { Self.identity(for: $0, usesEmailAsName: usesEmailAsName) }
        let badges = accounts.map { entry, recipe in
            LedgerIdentityBadge.resolve(showsStale: recipe.isDimmed && recipe.message == nil,
                                        connected: connectedAccounts.contains(entry.account.key))
        }
        let banked = accounts.map { entry, recipe in
            let showsDetails = recipe.canExpand && expanded.contains(entry.account.key)
            let collapsed = Self.collapsedBankedCount(for: recipe, isRemembered: entry.isRemembered, isExpanded: showsDetails)
            return (collapsed: collapsed, widest: showsDetails ? recipe.windows.compactMap(\.bankedResets).max() : collapsed)
        }
        let paceLeading = width - 2 * PDS.Space.m - LedgerMetrics.readingWidth
        let columnLayout = LedgerBankedColumnLayout(
            identities: accounts.enumerated().map { index, pair in
                LedgerBankedColumnLayout.Identity(
                    title: identities[index].title,
                    plan: PlanLabelPresentation.displayName(pair.0.snapshot.planLabel, provider: provider),
                    hasCollapsedChip: banked[index].collapsed != nil, hasChip: banked[index].widest != nil,
                    showsStatus: pair.1.message != nil, badge: badges[index],
                    alignsRememberedStatus: pair.0.isRemembered
                )
            }, paceLeading: paceLeading, chipWidth: banked.compactMap(\.widest).max().map(Self.bankedWidth)
        )
        PDSCard(name, count: entries.count, mark: { ProviderLogoView(providerID: provider, size: PDS.Metrics.providerMark) },
                accessory: { header(paceHeading: paceHeading) }) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                LedgerAccountRow(
                    entry: entry, identity: identities[index],
                    recipe: recipes[index], showsPlan: columnLayout.showsPlans[index],
                    badge: badges[index], bankedColumn: columnLayout.column, collapsedBankedCount: banked[index].collapsed,
                    showsPrimaryLabel: showsPrimaryLabel,
                    percentageMode: percentageMode, now: now, actions: actions, capabilityMessage: capabilityMessage,
                    pollInterval: pollInterval,
                    isExpanded: expanded.contains(entry.account.key), toggleExpansion: toggleExpansion,
                    connected: Binding(
                        get: { connectedAccounts.contains(entry.account.key) },
                        set: { connected in
                            if connected { connectedAccounts.insert(entry.account.key) }
                            else { connectedAccounts.remove(entry.account.key) }
                        }
                    ),
                    recentRateHints: recentRateHints[entry.account.key] ?? [:]
                )
                .id(entry.account.key)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func header(paceHeading: String) -> some View {
        HStack(spacing: LedgerMetrics.rowGap) {
            if let capability, let account = entries.first?.account {
                let recovery = capability.recovery
                Text(capabilityMessage ?? recovery.status)
                    .font(PopoverLedgerType.sentence).foregroundStyle(PDS.Ink.inkSecondary)
                    .lineLimit(1).pdsHoverTip(recovery.status)
                recoveryButton(recovery.primaryLabel, action: recovery.primaryAction,
                               recovery: capability, account: account)
                    .fixedSize()
                if let action = recovery.secondaryAction, let label = recovery.secondaryLabel,
                   capability.state(for: action) == .enabled {
                    CardRowGlyphButton(label: label, systemImage: "ellipsis", accountLabel: nil) {
                        SetupSessions.performRecovery(action, for: account, onRetry: retryProvider)
                    }
                }
            } else {
                HStack(spacing: .zero) {
                    Text(paceHeading)
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.84)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(percentageMode == .used ? "USED" : "LEFT").fixedSize().padding(.leading, PDS.Space.m)
                }.font(PopoverLedgerType.column).tracking(PDS.Typography.tracking)
                    .foregroundStyle(PDS.Ink.inkSecondary)
                    .frame(width: LedgerMetrics.paceWidth + LedgerMetrics.rowGap + LedgerMetrics.percentageWidth, alignment: .trailing)
                tableHeading("RESETS", width: LedgerMetrics.resetWidth)
            }
        }
    }

    private func tableHeading(_ title: String, width: CGFloat, alignment: Alignment = .trailing) -> some View {
        Text(title).font(PopoverLedgerType.column).tracking(0.6)
            .foregroundStyle(PDS.Ink.inkSecondary)
            .lineLimit(1).truncationMode(.tail)
            .frame(width: width, alignment: alignment)
    }

    private func recoveryButton(
        _ label: String, action: SetupRecoveryAction,
        recovery: CapabilityRecoveryPresentation, account: ProviderAccount
    ) -> some View {
        let state = recovery.state(for: action)
        return Button(label) { SetupSessions.performRecovery(action, for: account, onRetry: retryProvider) }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .disabled(state != .enabled)
            .pdsHoverTip(state == .enabled ? recovery.recovery.status : "Close setup, then retry")
    }

    static func identity(for entry: ProviderAccountEntry, usesEmailAsName: Bool) -> DesktopAccountIdentity {
        DesktopAccountIdentity(title: entry.account.label, email: entry.snapshot.accountEmail,
                               showsPersistentEmail: false, usesEmailAsName: usesEmailAsName)
    }

    nonisolated static func recipe(
        for entry: ProviderAccountEntry, percentageMode: UsagePercentageMode, now: Date, paceTolerance: PaceTolerance,
        windowChoice: MenuBarWindowChoice = .weekly
    ) -> LedgerRowRecipe {
        LedgerRowRecipe(
            snapshot: entry.snapshot, percentageMode: percentageMode, now: now, paceTolerance: paceTolerance,
            windowChoice: windowChoice,
            isRemembered: entry.isRemembered, lastReadAt: entry.lastReadAt
        )
    }

    static func slots(
        provider: ProviderID, entries: [ProviderAccountEntry], readings: [AccountKey: LedgerRowRecipe],
        expanded: Set<AccountKey>
    ) -> [PopoverColumnSlot] {
        entries.map { entry in
            let key = entry.account.key
            let recipe = readings[key]
            let details = expanded.contains(key) && recipe?.canExpand == true ? recipe?.windows.count ?? 0 : 0
            return PopoverColumnSlot(id: "ledger:\(key.description)", providerID: provider,
                                     fragmentHeader: Double(LedgerMetrics.sectionHeaderHeight),
                                     fixedHeight: Double(LedgerMetrics.paddedRowHeight + CGFloat(details) * LedgerMetrics.detailRowHeight))
        }
    }
}

enum LedgerIdentityBadge: Equatable {
    case stale, connected

    static func resolve(showsStale: Bool, connected: Bool) -> Self? {
        if showsStale { return .stale }
        return connected ? .connected : nil
    }

    var title: String {
        switch self {
        case .stale: "Stale"
        case .connected: "Connected"
        }
    }

    var widthWithGap: CGFloat {
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let label = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let icon = self == .connected ? PDS.Metrics.rowMark + PDS.Space.xs : 0
        return label + icon + 2 * PDS.Space.xs + LedgerMetrics.nameGap
    }
}

struct LedgerBankedColumnLayout {
    struct Column {
        let leading: CGFloat
        let width: CGFloat

        var identityWidth: CGFloat { max(0, leading - LedgerMetrics.rowGap) }
        var widthBeforeStatus: CGFloat { leading + width }
    }

    struct Identity {
        let title: String
        let plan: String?
        let hasCollapsedChip: Bool
        let hasChip: Bool
        let showsStatus: Bool
        var badge: LedgerIdentityBadge? = nil
        var alignsRememberedStatus = false

        var nameWidth: CGFloat {
            let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let width = (title as NSString).size(withAttributes: [.font: font, .kern: -0.1]).width
            return LedgerMetrics.disclosureWidth + LedgerMetrics.nameGap + ceil(width)
        }

        var planWidth: CGFloat? {
            plan.map {
                let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
                return ceil(($0 as NSString).size(withAttributes: [.font: font]).width)
                    + 2 * PDS.Space.xs + LedgerMetrics.nameGap
            }
        }
    }

    let column: Column?
    let showsPlans: [Bool]

    init(identities: [Identity], paceLeading: CGFloat, chipWidth: CGFloat?) {
        let widestColumn = chipWidth.map { Column(leading: paceLeading - PDS.Space.m - $0, width: $0) }
        let widths = identities.map { identity in
            (nameAndBadge: identity.nameWidth + (identity.badge?.widthWithGap ?? 0), plan: identity.planWidth)
        }
        func available(for identity: Identity, column: Column?) -> CGFloat {
            if let column {
                if identity.hasCollapsedChip { return column.identityWidth }
                if identity.alignsRememberedStatus { return column.widthBeforeStatus }
            }
            return identity.showsStatus ? LedgerMetrics.statusIdentityWidth : paceLeading - LedgerMetrics.rowGap
        }

        let widestBankedIdentity = zip(identities, widths).compactMap { identity, width -> CGFloat? in
            guard identity.hasChip else { return nil }
            if let plan = width.plan, width.nameAndBadge + plan <= available(for: identity, column: widestColumn) {
                return width.nameAndBadge + plan
            }
            return width.nameAndBadge
        }.max() ?? 0
        let resolvedColumn = widestColumn.map {
            Column(leading: min($0.leading, widestBankedIdentity + LedgerMetrics.rowGap), width: $0.width)
        }
        column = resolvedColumn
        showsPlans = zip(identities, widths).map { identity, width in
            guard let plan = width.plan else { return false }
            return width.nameAndBadge + plan <= available(for: identity, column: resolvedColumn)
        }
    }
}
