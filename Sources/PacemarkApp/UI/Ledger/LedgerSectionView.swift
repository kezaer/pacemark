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
    var providerPresentation: SubscriptionProviderPresentation?
    var actions: LedgerAccountActions?
    var retryProvider: () -> Void = {}
    var readings: [AccountKey: LedgerAccountPresentation] = [:]
    /// R6: the store's recent-rate hints (engine key → window id → text).
    var recentRateHints: [AccountKey: [String: String]] = [:]
    var width = LedgerMetrics.columnWidth(for: 1)
    var cardDrag: PopoverCardDrag?
    var dragViewport: (() -> CGRect)?
    var moveAccount: ((AccountKey, AccountKey) -> Void)?
    @State private var accountReorder = PopoverAccountReorder()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var connectedAccounts: Binding<Set<AccountKey>> = .constant([])

    // Hold the four-second payoff for reproducible screenshots in the isolated QA process.
    private static let pinsConnected = Bundle.main.bundleIdentifier == "org.pacemark.qa.fixture"
        && DemoFixture.scenarioRequest() == .multiAccount(.bankedConnected)

    static func headerFrameID(provider: ProviderID, fragment: Range<Int>?) -> String {
        guard let start = fragment?.lowerBound, start > 0 else { return provider.raw }
        return "\(provider.raw)#\(start)"
    }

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
        let accounts = Array(zip(rows, presentations))
        let hasDetailRows = presentations.contains { !$0.detailWindows.isEmpty }
        let shownWindows = presentations.compactMap(\.inlineWindow)
        let kinds = Set(shownWindows.map(\.value.window.kind.persistentID))
        let names = Set(shownWindows.compactMap(\.column))
        let column = kinds.count == 1 && names.count == 1 ? names.first : nil
        let paceHeading = hasDetailRows ? "Pace" : column.map { "Pace · \($0)" } ?? "Pace"
        let hasReading = presentations.contains { $0.hasReading }
        let identities = rows.map { Self.identity(for: $0, usesEmailAsName: usesEmailAsName) }
        let banked = accounts.map { entry, presentation in
            presentation.displayedBankedCount(isRemembered: entry.isRemembered)
        }
        let showsReadAge = Self.showsReadAge(accounts)
        let columnLayout = Self.identityLayout(
            accounts: accounts, identities: identities, banked: banked,
            width: width, connected: connectedAccounts.wrappedValue
        )
        let lastChipHeight = Self.chipHeight(for: columnLayout.presentations.last, banked: banked.last ?? nil)
        let rhythm = Self.rhythm(provider: provider, capability: rows.isEmpty ? nil : capability,
                                 lastRow: presentations.last, nameChipHeight: lastChipHeight)
        let order = rows.map(\.account.key)
        let canMoveAccount = order.count > 1 && moveAccount != nil
        PDSCard(name, titleAccessibilityLabel: PDSSectionHeader.accountLabel(name, count: entries.count),
                titleHelp: providerPresentation?.titleHelp,
                rhythm: rhythm,
                mark: {
            ProviderLogoView(providerID: provider,
                             measuresLeadingEdge: CommandLine.arguments.contains("--qa-display"), alignment: .leading,
                             glyph: providerPresentation?.glyph ?? provider.subscriptionGlyph, isLedgerHeader: true)
                .ledgerFrame(.cardMark, in: Self.headerFrameID(provider: provider, fragment: fragment))
        }, accessory: {
            if let capability, let account = entries.first?.account {
                capabilityHeader(capability, account: account)
            } else if hasReading {
                readingHeadings(paceHeading: paceHeading, showsReadAge: showsReadAge)
            }
        }) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                let key = entry.account.key
                let active = accountReorder.preview?.source == key
                LedgerAccountRow(
                    entry: entry, identity: identities[index],
                    presentation: presentations[index], identityFit: columnLayout.presentations[index],
                    bankedColumn: columnLayout.column, bankedCount: banked[index],
                    percentageMode: percentageMode, now: now, actions: actions,
                    connected: Binding(
                        get: { connectedAccounts.wrappedValue.contains(entry.account.key) },
                        set: { connected in
                            if connected { connectedAccounts.wrappedValue.insert(entry.account.key) }
                            else { connectedAccounts.wrappedValue.remove(entry.account.key) }
                        }
                    ),
                    recentRateHints: recentRateHints[key] ?? [:],
                    highlightsOnHover: rows.count > 1
                )
                .id(key)
                .ledgerFrame(.accountBlock, in: key.description)
                .transformAnchorPreference(key: LedgerDragRegions.self, value: .bounds) { regions, frame in
                    if canMoveAccount { regions.accounts[key] = frame }
                }
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: PDS.Radius.control)
                            .fill(.background)
                            .overlay(PDS.Ink.cardFill, in: RoundedRectangle(cornerRadius: PDS.Radius.control))
                            .allowsHitTesting(false)
                    }
                }
                .modifier(PopoverReorderLift(active: active, displacement: accountReorder.displacement(for: key, gap: rhythm.rowGap)))
                .animation(active ? nil : PacemarkMotion.resolved(PacemarkMotion.reorder, .movement, reduceMotion: reduceMotion),
                           value: accountReorder.preview?.target)
            }
        }
        // Names and limit rules group each account. The groups have a clear gap between them.
        .environment(\.pdsCardDrawsDividers, false)
        .ledgerFrame(.cardBounds, in: Self.headerFrameID(provider: provider, fragment: fragment))
        .transformAnchorPreference(key: LedgerDragRegions.self, value: .bounds) { regions, frame in
            if cardDrag != nil || canMoveAccount {
                regions.cards.append(.init(frame: frame, accounts: regions.accounts,
                                           controls: regions.controls, movesProvider: cardDrag != nil))
                regions.isDraggingAccount = accountReorder.preview != nil
            }
            regions.accounts.removeAll()
            regions.controls.removeAll()
        }
        .backgroundPreferenceValue(LedgerDragRegions.self) { regions in
            if let card = regions.cards.first {
                GeometryReader { geometry in
                    let hitRegions = card.resolve(in: geometry, origin: geometry.frame(in: .global).origin)
                    Color.clear.onChange(of: hitRegions, initial: true) { _, resolved in accountReorder.regions = resolved }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: PDS.Space.xs, coordinateSpace: .global)
            .onChanged { trackDrag($0, order: order) }
            .onEnded { dropDrag($0, order: order) }, isEnabled: cardDrag != nil || canMoveAccount)
        .onDisappear { accountReorder.finish() }
    }

    private var viewport: CGRect { dragViewport?() ?? accountReorder.regions.card }

    private func trackDrag(_ value: DragGesture.Value, order: [AccountKey]) {
        if accountReorder.origin == nil {
            accountReorder.origin = viewport.contains(value.startLocation)
                ? accountReorder.regions.target(at: value.startLocation) : LedgerDragHitRegions.Target.none
        }
        switch accountReorder.origin {
        case .provider: cardDrag?.changed(value)
        case .account(let key):
            accountReorder.track(value, source: key, order: order, viewport: viewport)
        default: break
        }
    }

    private func dropDrag(_ value: DragGesture.Value, order: [AccountKey]) {
        defer { accountReorder.origin = nil }
        switch accountReorder.origin {
        case .provider: cardDrag?.ended(value)
        case .account(let key):
            if let moveAccount { accountReorder.drop(value, source: key, order: order, viewport: viewport, move: moveAccount) }
        default: break
        }
    }

    private static func identityLayout(
        accounts: [(ProviderAccountEntry, LedgerAccountPresentation)], identities: [DesktopAccountIdentity],
        banked: [Int?], width: CGFloat, connected: Set<AccountKey>
    ) -> LedgerBankedColumnLayout {
        let inputs = accounts.enumerated().map { index, pair in
            let (entry, reading) = pair
            let pinsPayoff = pinsConnected && (banked[index] != nil || reading.message != nil)
            let badge = LedgerIdentityBadge.resolve(showsStale: reading.showsStaleBadge,
                                                    connected: pinsPayoff || connected.contains(entry.account.key))
            return LedgerBankedColumnLayout.Identity(
                title: identities[index].title,
                plan: PlanLabelPresentation.displayName(entry.snapshot.planLabel, provider: entry.account.providerID),
                bankedChipWidth: banked[index].map(bankedWidth), showsStatus: reading.nameLineMessage != nil,
                badge: badge, alignsRememberedStatus: entry.isRemembered
            )
        }
        let readingInset = 2 * PDS.Metrics.cardHorizontalInset + LedgerMetrics.readingWidth
        return LedgerBankedColumnLayout(identities: inputs, paceLeading: width - readingInset,
                                       fittingPaceLeading: LedgerMetrics.fittingWidth(for: width) - readingInset,
                                       hasBankedChips: banked.contains { $0 != nil })
    }

    private static func chipHeight(for fit: LedgerBankedColumnLayout.Presentation?, banked: Int?) -> CGFloat? {
        if let fit, fit.showsPlan || fit.badge != nil { return PDS.Metrics.metadataChipHeight }
        return banked.map { _ in PDS.Metrics.compactMetadataChipHeight }
    }

    /// The fragment layout has its final width and banked column, so it can account for
    /// the chips that fit on its last line without changing the stored column split.
    static func bottomAllowance(
        entries: ArraySlice<ProviderAccountEntry>, readings: [AccountKey: LedgerAccountPresentation],
        width: CGFloat, usesEmailAsName: Bool, connected: Set<AccountKey> = []
    ) -> CGFloat {
        guard let key = entries.last?.account.key, let last = readings[key], last.endsWithNameLine else { return 0 }
        let accounts = entries.compactMap { entry in readings[entry.account.key].map { (entry, $0) } }
        let identities = accounts.map { identity(for: $0.0, usesEmailAsName: usesEmailAsName) }
        let banked = accounts.map { entry, reading in reading.displayedBankedCount(isRemembered: entry.isRemembered) }
        let fit = identityLayout(accounts: accounts, identities: identities, banked: banked,
                                 width: width, connected: connected).presentations.last
        let chipHeight = chipHeight(for: fit, banked: banked.last ?? nil)
        return rhythm(provider: key.providerID, capability: nil, lastRow: last, nameChipHeight: chipHeight).bottomInset
            - rhythm(provider: key.providerID, capability: nil, lastRow: last).bottomInset
    }

    private func capabilityHeader(_ capability: CapabilityRecoveryPresentation, account: ProviderAccount) -> some View {
        let recovery = capability.recovery
        let rowID = "capability:\(provider.raw)"
        return HStack(spacing: LedgerMetrics.rowGap) {
            Text(capabilityMessage ?? recovery.status)
                .accessibilityIdentifier("ledger.capabilityRecovery")
                .font(PopoverLedgerType.sentence).foregroundStyle(PDS.Ink.inkSecondary)
                .lineLimit(1).pdsHoverTip(recovery.status)
                .ledgerFrame(.capabilityStatus, in: rowID)
            recoveryButton(recovery.primaryLabel, action: recovery.primaryAction,
                           recovery: capability, account: account)
                .fixedSize()
                .ledgerFrame(.capabilityAction, in: rowID)
            if let secondary = capability.ledgerSecondaryAction {
                CardRowGlyphButton(label: secondary.label, systemImage: "ellipsis", accountLabel: nil) {
                    SetupSessions.performRecovery(secondary.action, for: account, onRetry: retryProvider)
                }
                .ledgerDragControl()
                .ledgerFrame(.capabilitySecondary, in: rowID)
            }
        }
        .frame(height: LedgerMetrics.capabilityHeaderContentHeight)
        .ledgerFrame(.capabilityLine, in: rowID)
    }

    private func paceLabel(_ title: String) -> some View {
        Text(title).fixedSize().ledgerFrame(.paceHeading, in: title)
    }

    private func readingHeadings(paceHeading: String, showsReadAge: Bool) -> some View {
        let resetHeading = showsReadAge ? "Read" : "Resets"
        let percentageHeading = percentageMode == .used ? "Used" : "Left"
        // A longer heading can use the space before the pace bar while the numeric headings stay aligned.
        let leadingRoom = PDS.Space.l
        return HStack(spacing: LedgerMetrics.rowGap) {
            HStack(spacing: .zero) {
                ViewThatFits(in: .horizontal) {
                    paceLabel(paceHeading).padding(.leading, leadingRoom)
                    paceLabel(paceHeading)
                    paceLabel("Pace").padding(.leading, leadingRoom)
                        .accessibilityLabel(paceHeading).pdsHoverTip(paceHeading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(percentageHeading).fixedSize()
                    .ledgerFrame(.percentageHeading, in: percentageHeading)
                    .padding(.leading, PDS.Space.m)
            }
            .frame(width: LedgerMetrics.paceWidth + LedgerMetrics.rowGap + LedgerMetrics.percentageWidth + leadingRoom)
            Text(resetHeading)
                .lineLimit(1)
                .ledgerFrame(.resetHeading, in: resetHeading)
                .ledgerTrailingInk(resetHeading)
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
            .ledgerDragControl()
            .disabled(state != .enabled)
            .pdsHoverTip(state == .enabled ? recovery.recovery.status : SetupSessionCopy.closeSetup)
    }

    /// The reset column becomes Read only when every row shows at least one stale reading's age.
    static func showsReadAge(_ accounts: [(ProviderAccountEntry, LedgerAccountPresentation)]) -> Bool {
        !accounts.isEmpty && accounts.allSatisfy { _, presentation in
            presentation.shownWindows.contains { $0.reset.retainedReadAt != nil }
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
        capability: CapabilityRecoveryPresentation? = nil
    ) -> [PopoverColumnSlot] {
        entries.enumerated().map { index, entry in
            let key = entry.account.key
            let reading = readings[key]
            let rhythm = rhythm(provider: provider, capability: index == 0 ? capability : nil, lastRow: reading)
            return PopoverColumnSlot(id: "ledger:\(key.description)", providerID: provider,
                                     fragmentHeader: Double(rhythm.topInset + rhythm.headerHeight + rhythm.headerGap),
                                     fragmentFooter: Double(rhythm.bottomInset),
                                     fixedHeight: Double(reading?.height ?? LedgerMetrics.accountContentHeight),
                                     hiddenWindowIDs: reading?.hiddenWindowIDs ?? [])
        }
    }

    private static func rhythm(
        provider: ProviderID, capability: CapabilityRecoveryPresentation?,
        lastRow: LedgerAccountPresentation?, nameChipHeight: CGFloat? = nil
    ) -> PDSCardRhythm {
        let height = LedgerMetrics.accountContentHeight
        return LedgerMetrics.cardRhythm(
            provider: provider, capabilityControlHeight: capability?.ledgerControlHeight,
            lastRow: lastRow?.lastRowOptics(nameChipHeight: nameChipHeight)
                ?? .init(height: height, edges: [LedgerMetrics.nameEdge(in: height)])
        )
    }
}

private extension CapabilityRecoveryPresentation {
    var ledgerSecondaryAction: (action: SetupRecoveryAction, label: String)? {
        guard let action = recovery.secondaryAction, let label = recovery.secondaryLabel,
              state(for: action) == .enabled else { return nil }
        return (action, label)
    }

    var ledgerControlHeight: CGFloat {
        ledgerSecondaryAction == nil ? LedgerMetrics.setupChipHeight : CardRowMetrics.glyphTarget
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
        case .stale: AccountHealth.staleLabel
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

        var nameWidth: CGFloat { Presentation.nameWidth(for: title) }
        var planWidth: CGFloat? { plan.map(Presentation.planWidth(for:)) }
    }

    struct Presentation {
        let badge: LedgerIdentityBadge?
        let showsPlan: Bool
        /// The width the name takes so this row's chips start where the card's other chips do.
        var nameColumnWidth: CGFloat?
        let nameWidth: CGFloat
        /// The width the row draws its identity in. It can be wider than the `available`
        /// budget that decided which chips show, so moving admitted chips checks this one.
        let room: CGFloat

        var chipsWidth: CGFloat? {
            let width = (badge?.widthWithGap ?? 0) + (showsPlan ? planWidthWithGap : 0)
            return width > 0 ? width : nil
        }
        private let planWidthWithGap: CGFloat

        init(title: String, plan: String?, badge: LedgerIdentityBadge?, available: CGFloat, room: CGFloat? = nil) {
            let nameWidth = Self.nameWidth(for: title)
            if let badge, badge.isConnected, nameWidth + badge.widthWithGap > available {
                let compact = LedgerIdentityBadge.connectedTextOnly
                self.badge = nameWidth + compact.widthWithGap <= available ? compact : nil
            } else {
                self.badge = badge
            }
            let nameAndBadge = nameWidth + (self.badge?.widthWithGap ?? 0)
            showsPlan = plan.map { nameAndBadge + Self.planWidth(for: $0) <= available } ?? false
            planWidthWithGap = plan.map(Self.planWidth(for:)) ?? 0
            self.nameWidth = nameWidth
            self.room = max(room ?? available, available)
        }

        /// Names differ in width, even "100" and "200", so the chips after them start at the
        /// card's widest chip-bearing name. Only a name that fits whole beside its own chips sets
        /// that edge: a truncated name would push it past every row. A row whose chips would no
        /// longer fit at the edge keeps them beside its own name.
        static func aligningChips(_ presentations: [Self]) -> [Self] {
            let column = presentations.compactMap { presentation in
                presentation.chipsWidth.flatMap { presentation.nameWidth + $0 <= presentation.room ? presentation.nameWidth : nil }
            }.max()
            guard let column else { return presentations }
            return presentations.map { presentation in
                // A truncated name is wider than the column; its chips stay beside it.
                guard let chips = presentation.chipsWidth, presentation.nameWidth <= column,
                      column + chips <= presentation.room else {
                    return presentation
                }
                var aligned = presentation
                aligned.nameColumnWidth = column
                return aligned
            }
        }

        func truncationMode(isEmailTitle: Bool, hasBankedChip: Bool) -> Text.TruncationMode {
            isEmailTitle && !hasBankedChip && badge?.isConnected != true ? .middle : .tail
        }

        /// The name's width from the shared painted leading edge.
        static func nameWidth(for title: String) -> CGFloat {
            let width = (title as NSString).size(withAttributes: [
                .font: PopoverLedgerType.nameFont, .kern: PopoverLedgerType.nameKerning,
            ]).width
            return ceil(width) - PopoverLedgerType.nameBearing(title)
        }

        static func planWidth(for plan: String) -> CGFloat {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            return ceil((plan as NSString).size(withAttributes: [.font: font]).width)
                + 2 * PDS.Space.xs + LedgerMetrics.nameGap
        }
    }

    let column: Column?
    let presentations: [Presentation]

    init(identities: [Identity], paceLeading: CGFloat, fittingPaceLeading: CGFloat? = nil, hasBankedChips: Bool) {
        func bankedColumn(at paceLeading: CGFloat) -> Column? {
            hasBankedChips ? Column(trailing: paceLeading - LedgerMetrics.bankedChipPaceGap) : nil
        }
        /// The identity's width with the reading column at `paceLeading`.
        func width(for identity: Identity, paceLeading: CGFloat) -> CGFloat {
            if let column = bankedColumn(at: paceLeading) {
                if let width = identity.bankedChipWidth { return column.identityWidth(chipWidth: width) }
                if identity.alignsRememberedStatus { return column.rememberedIdentityWidth }
            }
            return identity.showsStatus ? LedgerMetrics.statusIdentityWidth : paceLeading - LedgerMetrics.rowGap
        }

        column = bankedColumn(at: paceLeading)
        // Which chips show is decided at the established fitting width; where admitted chips
        // can move is decided at the width the row actually draws.
        presentations = Presentation.aligningChips(identities.map { identity in
            Presentation(title: identity.title, plan: identity.plan, badge: identity.badge,
                         available: width(for: identity, paceLeading: fittingPaceLeading ?? paceLeading),
                         room: width(for: identity, paceLeading: paceLeading))
        })
    }
}
