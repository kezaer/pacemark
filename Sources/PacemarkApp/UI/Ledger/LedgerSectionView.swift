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
    var readings: [AccountKey: LedgerAccountPresentation] = [:]
    /// R6: the store's recent-rate hints (engine key → window id → text).
    var recentRateHints: [AccountKey: [String: String]] = [:]

    @State private var width = CGFloat(LedgerMetrics.columns.columnWidth)
    @State private var connectedAccounts: Set<AccountKey> = []

    // Hold the four-second payoff for reproducible screenshots in the isolated QA process.
    private static let pinsConnected = Bundle.main.bundleIdentifier == "org.pacemark.qa.fixture"
        && DemoFixture.scenarioRequest() == .multiAccount(.bankedConnected)

    static func bankedLabel(_ count: Int) -> String {
        count < 100 ? count.formatted() : "99+"
    }

    private static let bankedIconWidth = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))?.size.width ?? PDS.Metrics.rowMark

    static func bankedWidth(_ count: Int) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let label = bankedLabel(count) as NSString
        return ceil(label.size(withAttributes: [.font: font]).width + bankedIconWidth + 3 * PDS.Space.xs)
    }

    var body: some View {
        let _ = BenchCounters.hit("LedgerSectionView")
        let rows = fragment.map { entries[$0] } ?? entries[...]
        let presentations = rows.map { entry in
            readings[entry.account.key] ?? LedgerAccountPresentation(recipe: Self.recipe(
                for: entry, percentageMode: percentageMode, now: now, paceTolerance: paceTolerance
            ))
        }
        let accounts = zip(rows, presentations)
        let hasDetailRows = presentations.contains { !$0.detailWindows.isEmpty }
        let shownWindows = presentations.compactMap(\.inlineWindow)
        let kinds = Set(shownWindows.map(\.value.window.kind.persistentID))
        let column = kinds.count == 1 ? shownWindows.first?.column : nil
        let paceHeading = hasDetailRows ? "Pace" : column.map { "Pace · \($0)" } ?? "Pace"
        let hasReading = presentations.contains { $0.hasReading }
        let showsPrimaryLabel = hasDetailRows || kinds.count > 1
        let identities = rows.map { Self.identity(for: $0, usesEmailAsName: usesEmailAsName) }
        let banked = accounts.map { entry, presentation in
            presentation.displayedBankedCount(isRemembered: entry.isRemembered)
        }
        let badges = accounts.enumerated().map { index, pair in
            let (entry, presentation) = pair
            let pinsPayoff = Self.pinsConnected && (banked[index] != nil || presentation.message != nil)
            return LedgerIdentityBadge.resolve(showsStale: presentation.recipe.isDimmed && presentation.message == nil,
                                               connected: pinsPayoff || connectedAccounts.contains(entry.account.key))
        }
        let paceLeading = width - 2 * PDS.Space.m - LedgerMetrics.readingWidth
        let showsReadAge = Self.showsReadAge(Array(accounts))
        let columnLayout = LedgerBankedColumnLayout(
            identities: accounts.enumerated().map { index, pair in
                LedgerBankedColumnLayout.Identity(
                    title: identities[index].title,
                    plan: PlanLabelPresentation.displayName(pair.0.snapshot.planLabel, provider: provider),
                    bankedChipWidth: banked[index].map(Self.bankedWidth),
                    showsStatus: pair.1.message != nil, badge: badges[index],
                    alignsRememberedStatus: pair.0.isRemembered
                )
            }, paceLeading: paceLeading, hasBankedChips: banked.contains { $0 != nil },
            nameInset: LedgerMetrics.nameInset(for: provider)
        )
        PDSCard(name, titleAccessibilityLabel: PDSSectionHeader.accountLabel(name, count: entries.count), mark: {
            ProviderLogoView(providerID: provider, size: PDS.Metrics.providerMark,
                             measuresLeadingEdge: CommandLine.arguments.contains("--qa-display"))
        }, accessory: {
            if let capability, let account = entries.first?.account {
                capabilityHeader(capability, account: account)
            } else if hasReading {
                readingHeadings(paceHeading: paceHeading, showsReadAge: showsReadAge)
            }
        }) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                LedgerAccountRow(
                    entry: entry, identity: identities[index],
                    presentation: presentations[index], identityFit: columnLayout.presentations[index],
                    bankedColumn: columnLayout.column, bankedCount: banked[index],
                    showsPrimaryLabel: showsPrimaryLabel,
                    percentageMode: percentageMode, now: now, actions: actions,
                    pollInterval: pollInterval,
                    connected: Binding(
                        get: { connectedAccounts.contains(entry.account.key) },
                        set: { connected in
                            if connected { connectedAccounts.insert(entry.account.key) }
                            else { connectedAccounts.remove(entry.account.key) }
                        }
                    ),
                    recentRateHints: recentRateHints[entry.account.key] ?? [:],
                    resetStatus: actions?.resetStatus(entry.account.key),
                    resetFeedback: banked[index] == nil ? nil : actions?.resetFeedback(entry.account.key)
                )
                .id(entry.account.key)
            }
        }
        // Names and limit rules group each account, so accounts need no divider between them.
        .environment(\.pdsCardDrawsDividers, false)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func capabilityHeader(_ capability: CapabilityRecoveryPresentation, account: ProviderAccount) -> some View {
        let recovery = capability.recovery
        return HStack(spacing: LedgerMetrics.rowGap) {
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
        }
        .frame(height: LedgerMetrics.capabilityHeaderContentHeight)
    }

    private func readingHeadings(paceHeading: String, showsReadAge: Bool) -> some View {
        HStack(spacing: LedgerMetrics.rowGap) {
            HStack(spacing: .zero) {
                Text(paceHeading)
                    .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.84)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(percentageMode == .used ? "Used" : "Left").fixedSize().padding(.leading, PDS.Space.m)
            }
            .frame(width: LedgerMetrics.paceWidth + LedgerMetrics.rowGap + LedgerMetrics.percentageWidth, alignment: .trailing)
            Text(showsReadAge ? "Read" : "Resets")
                .lineLimit(1)
                .frame(width: LedgerMetrics.resetWidth, alignment: .trailing)
        }
        .font(PDS.Typography.sectionLabel)
        .foregroundStyle(PDS.Ink.inkSecondary)
    }

    private func recoveryButton(
        _ label: String, action: SetupRecoveryAction,
        recovery: CapabilityRecoveryPresentation, account: ProviderAccount
    ) -> some View {
        let state = recovery.state(for: action)
        return Button(label) { SetupSessions.performRecovery(action, for: account, onRetry: retryProvider) }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .disabled(state != .enabled)
            .pdsHoverTip(state == .enabled ? recovery.recovery.status : "Close setup, then try again")
    }

    /// The reset column becomes Read only when every row shows at least one stale reading's age.
    static func showsReadAge(_ accounts: [(ProviderAccountEntry, LedgerAccountPresentation)]) -> Bool {
        !accounts.isEmpty && accounts.allSatisfy { entry, presentation in
            presentation.shownWindows.contains { LedgerAccountRow.readAt($0, entry: entry) != nil }
        }
    }

    static func identity(for entry: ProviderAccountEntry, usesEmailAsName: Bool) -> DesktopAccountIdentity {
        DesktopAccountIdentity(title: entry.account.compactAccountName, email: entry.snapshot.accountEmail,
                               showsPersistentEmail: false, usesEmailAsName: usesEmailAsName)
    }

    nonisolated static func recipe(
        for entry: ProviderAccountEntry, percentageMode: UsagePercentageMode, now: Date, paceTolerance: PaceTolerance
    ) -> LedgerRowRecipe {
        LedgerRowRecipe(
            snapshot: entry.snapshot, percentageMode: percentageMode, now: now, paceTolerance: paceTolerance,
            isRemembered: entry.isRemembered, lastReadAt: entry.lastReadAt
        )
    }

    static func slots(
        provider: ProviderID, entries: [ProviderAccountEntry], readings: [AccountKey: LedgerAccountPresentation],
        hasCapabilityRecovery: Bool = false,
        accountsWithResetFeedback: Set<AccountKey> = []
    ) -> [PopoverColumnSlot] {
        entries.enumerated().map { index, entry in
            let key = entry.account.key
            let reading = readings[key]
            let details = reading?.detailWindows.count ?? 0
            let extraRows = details + (accountsWithResetFeedback.contains(key) ? 1 : 0)
            let headerHeight = index == 0 && hasCapabilityRecovery
                ? LedgerMetrics.capabilityHeaderHeight : PDS.Metrics.cardHeader
            return PopoverColumnSlot(id: "ledger:\(key.description)", providerID: provider,
                                     fragmentHeader: Double(headerHeight),
                                     fixedHeight: Double(LedgerMetrics.paddedRowHeight + CGFloat(extraRows) * LedgerMetrics.detailRowHeight),
                                     hiddenWindowIDs: reading?.hiddenWindowIDs ?? [])
        }
    }
}

enum LedgerIdentityBadge: Equatable {
    case stale, connected, connectedTextOnly

    static func resolve(showsStale: Bool, connected: Bool) -> Self? {
        if showsStale { return .stale }
        return connected ? .connected : nil
    }

    var title: String {
        switch self {
        case .stale: "Stale"
        case .connected, .connectedTextOnly: "Connected"
        }
    }

    var isConnected: Bool { self != .stale }
    var icon: String? { self == .connected ? "checkmark" : nil }

    var widthWithGap: CGFloat {
        // Measured in the chip's own face (`PDS.Typography.chipNumber`).
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let label = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let iconWidth = icon == nil ? 0 : PDS.Metrics.rowMark + PDS.Space.xs
        return label + iconWidth + 2 * PDS.Space.xs + LedgerMetrics.nameGap
    }
}

struct LedgerBankedColumnLayout {
    struct Column {
        let trailing: CGFloat
        var rememberedIdentityWidth: CGFloat { trailing + LedgerMetrics.bankedChipPaceGap - LedgerMetrics.rowGap }

        func identityWidth(chipWidth: CGFloat) -> CGFloat {
            max(0, trailing - chipWidth - LedgerMetrics.rowGap)
        }
    }

    struct Identity {
        let title: String
        let plan: String?
        let bankedChipWidth: CGFloat?
        let showsStatus: Bool
        var badge: LedgerIdentityBadge? = nil
        var alignsRememberedStatus = false

        func nameWidth(inset: CGFloat) -> CGFloat { Presentation.nameWidth(for: title, inset: inset) }
        var planWidth: CGFloat? { plan.map(Presentation.planWidth(for:)) }
    }

    struct Presentation {
        let badge: LedgerIdentityBadge?
        let showsPlan: Bool

        init(title: String, plan: String?, badge: LedgerIdentityBadge?, available: CGFloat, nameInset: CGFloat) {
            let nameWidth = Self.nameWidth(for: title, inset: nameInset)
            if let badge, badge.isConnected, nameWidth + badge.widthWithGap > available {
                // Leave room for a short name or four leading characters and the truncation mark.
                let minimum = min(nameWidth, Self.nameWidth(for: String(title.prefix(4)) + "…", inset: nameInset))
                let compact = LedgerIdentityBadge.connectedTextOnly
                self.badge = minimum + compact.widthWithGap <= available ? compact : nil
            } else {
                self.badge = badge
            }
            let nameAndBadge = nameWidth + (self.badge?.widthWithGap ?? 0)
            showsPlan = plan.map { nameAndBadge + Self.planWidth(for: $0) <= available } ?? false
        }

        func truncationMode(isEmailTitle: Bool, hasBankedChip: Bool) -> Text.TruncationMode {
            isEmailTitle && !hasBankedChip && badge?.isConnected != true ? .middle : .tail
        }

        /// The name's width from the row's leading edge, including its inset to the provider mark.
        static func nameWidth(for title: String, inset: CGFloat) -> CGFloat {
            let width = (title as NSString).size(withAttributes: [
                .font: PopoverLedgerType.nameFont, .kern: PopoverLedgerType.nameKerning,
            ]).width
            return inset + ceil(width)
        }

        static func planWidth(for plan: String) -> CGFloat {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            return ceil((plan as NSString).size(withAttributes: [.font: font]).width)
                + 2 * PDS.Space.xs + LedgerMetrics.nameGap
        }
    }

    let column: Column?
    let presentations: [Presentation]

    init(identities: [Identity], paceLeading: CGFloat, hasBankedChips: Bool, nameInset: CGFloat) {
        let chipColumn = hasBankedChips ? Column(trailing: paceLeading - LedgerMetrics.bankedChipPaceGap) : nil
        func available(for identity: Identity) -> CGFloat {
            if let chipColumn {
                if let width = identity.bankedChipWidth { return chipColumn.identityWidth(chipWidth: width) }
                if identity.alignsRememberedStatus { return chipColumn.rememberedIdentityWidth }
            }
            return identity.showsStatus ? LedgerMetrics.statusIdentityWidth : paceLeading - LedgerMetrics.rowGap
        }

        column = chipColumn
        presentations = identities.map { identity in
            Presentation(title: identity.title, plan: identity.plan, badge: identity.badge,
                         available: available(for: identity), nameInset: nameInset)
        }
    }
}
