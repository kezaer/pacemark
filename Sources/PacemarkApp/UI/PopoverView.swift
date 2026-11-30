#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import AppKit
import os
import PacemarkCore
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif

/// The native popover (U7). Composes one card per provider on a system surface, footer
/// actions for Refresh and Settings, and a Quit control (required — the app has no Dock presence,
/// KTD9). Tahoe uses Liquid Glass; Sequoia falls back to native material. A
/// `TimelineView` drives a per-minute `now` so countdowns and "updated N min ago" tick
/// without a data poll.
struct PopoverView: View {
    @ObservedObject private var tuning = PopoverTuningModel.shared
    var store: UsageStore
    var onOpenSettings: () -> Void
    var onOpenAPISpend: (() -> Void)? = nil
    var onOpenMenuBarSettings: (() -> Void)? = nil
    var onResolvePopoverWindow: ((NSWindow) -> Void)? = nil
    /// Render-harness only: `ImageRenderer` can't rasterize the Liquid Glass shell, so the
    /// marketing export forces the solid surface branch (a flat dark shell that also
    /// matches the design artboard). The live app leaves this off and keeps its glass.
    var forceSolidSurface: Bool = false
    /// Render-harness only: `ImageRenderer` does not run the geometry callback that
    /// normally measures the scroll stack. A fixed proposal keeps the marketing render
    /// from collapsing the cards to zero height.
    var forcedCardsHeight: CGFloat? = nil
    /// DialKit only: the pinned tuning copy has no MenuBarExtra host, so it keeps the shell.
    var isPinnedTuningCopy: Bool = false
    /// SQ1: set by the `MenuBarExtra` scene only, so harness windows (which pad and size the
    /// popover themselves) are never refitted.
    var fitsMenuBarWindowHeight: Bool = false
    /// Hosted sizing tests supply a fixed screen height.
    var visibleScreenHeightOverride: CGFloat? = nil
    /// The live QA panel can model the available height of a short MenuBarExtra window.

    @State private var popoverWindow: NSWindow?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.loadingDate) private var pinnedDate
    /// L2A: live scroll geometry for the bottom feather and the bespoke gutter indicator.
    /// SC1 (2026-10-03 perf bench): held in a model that only those two child views read.
    /// As `@State` here, every scroll frame re-ran this whole body and rebuilt every card —
    /// ~40ms and 230 view bodies per scroll step at 20 accounts.
    @State private var scroll = PopoverScrollModel()
    /// Measured height of the card stack. `MenuBarExtra(.window)` sizes its window to the
    /// content's ideal height, and a `ScrollView` has no ideal height of its own — left to
    /// self-size it collapsed to zero and the popover opened at 127pt with no cards
    /// (`maxHeight` only sets a ceiling, never a floor). Measuring the stack and pinning an
    /// explicit height is what keeps the window honest; the cap still applies above it.
    @State private var cardsHeight: CGFloat = 0
    /// KTD3 / KTD10: the one- or two-column plan. Heights reach it outside observation; the
    /// body reads only the resolved plan.
    @State private var columns = PopoverPlanModel(cap: Double(PopoverCardMetrics.cardsHeightCap))
    /// Planned with the columns on close and kept for the next open.
    @State private var plannedVerticalCardsHeightCap: CGFloat?
    /// Ledger follows its live content height. The column plan still changes on close.
    @State private var heightFitter = PopoverWindowHeightFitter()
    @State private var ledgerScreenContentHeight: CGFloat?

    var body: some View {
        let _ = BenchCounters.hit("PopoverView")
        let paceTolerance = store.paceTolerance
        // SQ1: a window shorter than the popover clips the card list, never the footer.
        PopoverTopPinnedLayout(reportIdealHeight: idealHeightReport,
                               maximumContentHeight: isLedger ? ledgerScreenContentHeight : nil) {
            if isLedger || CommandLine.arguments.contains("--qa-display") {
                ScrollViewReader { proxy in timeline(scrollProxy: proxy, paceTolerance: paceTolerance) }
            } else {
                timeline(scrollProxy: nil, paceTolerance: paceTolerance)
            }
        }
    }

    /// KTD8: one provider's card rows, engine rows then visible remembered rows, each with
    /// the snapshot it draws. A remembered row's is its aged last reading (KTD10), so this
    /// does no aging of its own.
    static func accountEntries(for providerID: ProviderID, in store: UsageStore) -> [ProviderAccountEntry] {
        let rows = store.displayAccounts(for: providerID)
        // U8: read once per provider, and only when it has a remembered row to tag.
        let lastReadAt: [AccountKey: Date] = rows.contains(where: \.isRemembered)
            ? Dictionary(
                store.rememberedAccounts(for: providerID).compactMap { summary in
                    summary.lastReadAt.map { (summary.key, $0) }
                },
                uniquingKeysWith: { first, _ in first }
            )
            : [:]
        return rows.map { row in
            ProviderAccountEntry(
                account: row.account, snapshot: store.appDisplaySnapshot(for: row.key), kind: row.kind,
                lastReadAt: row.isRemembered ? lastReadAt[row.key] : nil
            )
        }
    }

    /// SQ1: the fitter hears the content's ideal height only where it acts. Nil elsewhere keeps
    /// the root layout free of a closure, so it compares equal across body passes.
    private var idealHeightReport: (@Sendable (CGFloat) -> Void)? {
        guard fitsMenuBarWindowHeight, isLedger || PopoverWindowHeightFitter.isEnabled else { return nil }
        let fitsLive = isLedger
        return { [heightFitter] height in
            // `Layout.placeSubviews` is nonisolated but SwiftUI runs layout on the main thread.
            MainActor.assumeIsolated { heightFitter.report(height, fitsLive: fitsLive) }
        }
    }

    private var isLedger: Bool { store.accountLayout == .ledger }
    private var shellMargin: CGFloat { isLedger ? LedgerMetrics.margin : tuning.values.shellMargin }
    private var shellCorner: CGFloat { isLedger ? LedgerMetrics.corner : tuning.values.shellCornerRadius }

    private func timeline(scrollProxy: ScrollViewProxy?, paceTolerance: PaceTolerance) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = pinnedDate ?? context.date
            let _ = BenchCounters.hit("PopoverView.timeline")
            // KTD8 (default-login plan U7): the display list, so a remembered row joins
            // its provider's card, the row titles and the column plan.
            let entriesByProvider = store.providerOrder.reduce(
                into: [ProviderID: [ProviderAccountEntry]]()
            ) { entries, id in
                entries[id] = Self.accountEntries(for: id, in: store)
            }
            let accountsByVisibleProvider = entriesByProvider.mapValues { $0.map(\.account) }
            let anyProviderMultiAccount = surfaceUsesAccountRows(
                accountsByProvider: accountsByVisibleProvider
            )
            // M7A: the card stack's identity is provider order *and* each provider's
            // account order, flattened. Make Main promotes a row inside one provider and
            // leaves `providerOrder` untouched, so keying on the provider list alone would
            // miss the only reorder this surface can actually show.
            let cardListIdentity = store.providerOrder.flatMap { id in
                (accountsByVisibleProvider[id] ?? []).map(\.key)
            }
            let ledgerSpend = isLedger
                ? store.apiSpendProviderOrder.map { store.apiSpendSnapshot(for: $0) } : []
            let summarySlots = isLedger ? [store.popoverSummarySlot1, store.popoverSummarySlot2] : []
            let ledgerReadings: [AccountKey: LedgerAccountPresentation] = isLedger ? Dictionary(
                uniqueKeysWithValues: entriesByProvider.flatMap { provider, entries in
                    let capabilityMessage = ledgerCapabilityMessage(for: provider)
                    return entries.map { entry in
                        let recipe = LedgerSectionView.recipe(for: entry, percentageMode: store.usagePercentageMode,
                                                              now: now, paceTolerance: paceTolerance)
                        return (entry.account.key, LedgerAccountPresentation(
                            recipe: recipe, hidden: store.hiddenPopoverWindowIDs(for: entry.account.key),
                            recovery: LedgerAccountRow.recovery(for: entry, capabilityMessage: capabilityMessage)
                        ))
                    }
                }
            ) : [:]
            let spendSlots: [PopoverColumnSlot] = if isLedger {
                ledgerSpend.isEmpty || summarySlots.contains(.apiSpend)
                    ? [] : [LedgerSpendTable.slot(sourceCount: ledgerSpend.count)]
            } else {
                store.apiSpendProviderOrder.isEmpty ? [] : [.spend]
            }
            // R5: accounts in provider order, then Make Main order, then the spend card.
            let columnSlots = store.providerOrder.flatMap { id in
                if isLedger {
                    return LedgerSectionView.slots(provider: id, entries: entriesByProvider[id] ?? [],
                                                   readings: ledgerReadings)
                }
                return ProviderCardView.columnSlots(
                    providerID: id,
                    entries: entriesByProvider[id] ?? [],
                    capabilityStatus: store.providerCapabilities[id],
                    accountLayout: store.accountLayout
                )
            } + spendSlots
            let columnPlan = columns.drawnPlan(
                for: columnSlots, allowsHorizontalExpansion: store.expandAccountsHorizontally
            )
            let fragments = PopoverCardFragment.fragments(slots: columnSlots, plan: columnPlan)
            let fixedCardsHeight = fragments.compactMap { $0.fixedBounds?.upperBound }.max().map { CGFloat($0) }
            let summary = ledgerSummary(slots: summarySlots, spend: ledgerSpend, now: now)
            let knownContentHeight = summary.tiles.isEmpty ? fixedCardsHeight : nil
            let contentHeight = knownContentHeight ?? cardsHeight
            // "Scroll vertically" has no second column to spill into, so the list grows to the
            // screen before it scrolls instead of stopping at the two-column cap.
            let cardsCap = store.expandAccountsHorizontally
                ? PopoverCardMetrics.cardsHeightCap
                : (plannedVerticalCardsHeightCap ?? PopoverCardMetrics.cardsHeightCap)
            // NB1 (2026-09-25 motion audit): what can change a card's height — each account's
            // freshness, its setup session, and its meter rows, the values the card's own
            // scopes key on. Those scopes reach only the card, so it grew on `valueSpring`
            // while the cards below it jumped to their final places and overlapped it or left
            // a gap.
            let cardLayoutSignature = isLedger ? nil : PopoverCardLayoutSignature(
                freshness: store.providerOrder.flatMap { id in
                    (entriesByProvider[id] ?? []).map(\.snapshot.freshness)
                },
                sessions: store.providerOrder.flatMap { id in
                    (accountsByVisibleProvider[id] ?? []).map { providerCardSessionKey(SetupSessions.state(for: $0)) }
                },
                // A live poll can add or age out a meter row with freshness unchanged.
                rows: store.providerOrder.flatMap { id in
                    (entriesByProvider[id] ?? []).map { $0.snapshot.windows.map(\.kind) }
                },
                resetLines: store.providerOrder.reduce(0) { count, id in
                    count + (entriesByProvider[id] ?? []).reduce(0) { sum, entry in
                        guard entry.isRemembered else { return sum }
                        return sum + entry.snapshot.windows.count { window in
                            window.resetSchedule.deadline.map { !($0 > now) } ?? false
                        }
                    }
                }
            )
            // Optional summary tiles scroll with the provider cards. Only the footer stays pinned.
            VStack(spacing: isLedger ? 0 : tuning.values.cardGap) {
                ScrollView(.vertical) {
                    VStack(spacing: PDS.Space.s) {
                        if !summary.tiles.isEmpty {
                            summaryStrip(summary, now: now, scrollProxy: scrollProxy)
                                .id("popover.summary")
                        }
                        PopoverColumnsLayout(
                            columnCount: columnPlan.columnCount, metrics: columnMetrics(for: columnPlan.columnCount),
                            fixedFragments: isLedger ? fragments : nil
                        ) {
                            if isLedger && fragments.isEmpty {
                                LedgerEmptyTile(settings: openSettingsDismissingPopover)
                            }
                            ForEach(Array(fragments.enumerated()), id: \.element.id) { index, fragment in
                                Group {
                                    if let id = fragment.providerID, isLedger {
                                        ledgerSection(fragment, provider: id, entries: entriesByProvider[id] ?? [],
                                                      now: now, readings: ledgerReadings)
                                    } else if let id = fragment.providerID {
                                        cardFragment(
                                            fragment,
                                            providerID: id,
                                            entries: entriesByProvider[id] ?? [],
                                            anyProviderMultiAccount: anyProviderMultiAccount,
                                            now: now
                                        )
                                    } else if isLedger {
                                        LedgerSpendTable(snapshots: ledgerSpend, period: store.apiSpendPeriod.displayLabel(now: now)) {
                                            openSettingsDismissingPopover(action: onOpenAPISpend)
                                        }
                                    } else {
                                        APISpendSectionView(store: store, now: now, onOpenSettings: openSettingsDismissingPopover)
                                            // The planner counts content inside the card's 13pt padding.
                                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [columns] in
                                                columns.record(max($0 - 2 * tuning.values.cardPadding, 0), for: PopoverColumnSlot.spendID)
                                            }
                                            // S5A: the spend tile is a sibling card, so it arrives and
                                            // leaves the same way the provider cards above it do.
                                            .transition(.settingsReveal)
                                    }
                                }
                                .layoutValue(key: PopoverColumn.self, value: fragment.column)
                                .layoutValue(key: PopoverFixedCardHeight.self,
                                             value: fragment.fixedBounds.map { CGFloat($0.upperBound - $0.lowerBound) })
                                // VoiceOver reads down the first column, then the second (R5).
                                .accessibilityIdentifier("popover.card.\(fragment.id)")
                                .accessibilitySortPriority(Double(fragments.count - index))
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    // M7A: the popover had no reorder animation at all, so a Make Main
                    // promotion teleported its card to the top. The stack's own layout change
                    // rides this scope. The measured `cardsHeight` below reports the final
                    // layout, not frame by frame, so the scroll frame and the window take
                    // their new height at once; only the cards inside move.
                    .animation(
                        PacemarkMotion.resolved(PacemarkMotion.reorder, .movement, reduceMotion: reduceMotion),
                        value: cardListIdentity
                    )
                    // NB1: the neighbours ride the same spring as the card that resized.
                    .animation(
                        PacemarkMotion.resolved(PacemarkMotion.valueSpring, .movement, reduceMotion: reduceMotion),
                        value: cardLayoutSignature
                    )
                    // Scroll content is laid out at its ideal height regardless of the
                    // ScrollView's own frame, so this reports the true stack height even
                    // on the first pass while the frame below is still zero.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        guard knownContentHeight == nil else { return }
                        BenchCounters.mark("cardsHeight=\($0)")
                        cardsHeight = $0
                    }
                }
                // L2A: the stock overlay scroller sat on the card border and painted a
                // near-black well over the card interior when it expanded. We hide it and
                // draw our own in the 19pt shell gutter instead (see `PopoverScrollIndicator`),
                // which also retires main's borrowed 10pt scroller gutter — the viewport
                // and the cards are the same width again.
                .modifier(QAScrollActions(
                    proxy: scrollProxy,
                    first: summary.tiles.isEmpty ? fragments.first?.id : "popover.summary",
                    last: fragments.last?.id
                ))
                .accessibilityIdentifier("popover.cards")
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                // CS1 (2026-11-10): the viewport is exactly as wide as the cards, so its clip
                // sliced every card's shadow at the card's own side edges and squared off the
                // corners. The scroll view no longer clips; the mask below does, and bleeds
                // into the shell gutter.
                .scrollClipDisabled()
                // A soft fade while content continues past the bottom of the cap — the flat
                // clip alone read as a card with missing data (impeccable audit P2). Gated so
                // the common non-scrolling popover keeps its crisp last card edge.
                // Keep a hard top edge while cards are clipped during scrolling.
                .onScrollGeometryChange(for: PopoverScrollMetrics.self) { geometry in
                    PopoverScrollMetrics(
                        offset: geometry.contentOffset.y,
                        viewport: geometry.containerSize.height,
                        content: geometry.contentSize.height
                    )
                } action: { _, metrics in
                    BenchCounters.mark("scrollMetrics(viewport=\(metrics.viewport),content=\(metrics.content))")
                    scroll.update(metrics)
                }
                // FA1: the feather animates its own opacity only (see `PopoverScrollFeather`).
                .mask { PopoverScrollFeather(model: scroll, bleed: shellMargin) }
                // Applied outside the mask so the indicator never feathers at the ends,
                // and outside the feather animations so its position tracks the scroll 1:1.
                .overlay(alignment: .topTrailing) { PopoverScrollIndicator(model: scroll) }
                // SQ1: the measured height is both ideal and ceiling, but the list may give up
                // height when the window is shorter than the popover (`PopoverTopPinnedLayout`), so
                // the footer stays whole.
                .frame(
                    minHeight: forcedCardsHeight ?? 0,
                    idealHeight: forcedCardsHeight ?? min(contentHeight, cardsCap),
                    maxHeight: forcedCardsHeight ?? min(contentHeight, cardsCap)
                )
                VStack(spacing: 0) {
                    let entries = store.providerOrder.flatMap { entriesByProvider[$0] ?? [] }.filter { !$0.isRemembered }
                    let snapshots = entries.map(\.snapshot)
                    let anchors = FreshnessStamp.Anchors(snapshots: snapshots)
                    if isLedger {
                        // R9: the one-time permission row, above the footer, only while undecided.
                        if AppComposition.pacePermission.showsPopoverRow(store: store) {
                            PacePermissionRow(store: store, model: AppComposition.pacePermission)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        LedgerFooter(
                            store: store, anchors: anchors, now: now,
                            setup: ledgerSetupStatus(entries),
                            staleCount: snapshots.count { providerCardHasTransientStaleState($0) },
                            openMenuBarSettings: { openSettingsDismissingPopover(action: onOpenMenuBarSettings) },
                            openSettings: openSettingsDismissingPopover
                        )
                    } else {
                        RefreshFooter(
                            store: store, anchors: anchors, now: now, setup: compatibilitySetupStatus,
                            openMenuBarSettings: { openSettingsDismissingPopover(action: onOpenMenuBarSettings) },
                            openSettings: openSettingsDismissingPopover
                        )
                    }
                }
                .anchorPreference(key: PopoverFooterAnchorKey.self, value: .bounds) { $0 }
                .zIndex(1)
                // R9: read the permission (never ask) each time the popover opens.
                .task { await AppComposition.pacePermission.refresh(store: store) }
            }
            // M9C (Sep 2026): no entrance motion at all, not even on the first open. Kyle
            // reviewed the once-per-session fade in the live build and called for instant —
            // the popover is opened dozens of times a day and any fade reads as latency.
            // 19pt inset / 20pt tile gap / 384pt overall — tuned in the onboarding HTML
            // mockup (Jul 2026); roomier than the original concentric 12pt scheme.
            .padding(.horizontal, shellMargin)
            .padding(.top, isLedger ? LedgerMetrics.topInset : shellMargin)
            .padding(.bottom, isLedger ? 0 : shellMargin)
            // KTD4 / KTD5: pinned from the stored plan, never animated (R7).
            .frame(width: shellWidth(columns: columnPlan.columnCount))
            // KTD2: set metrics before a new set of fixed or measured slots resolves.
            .onChange(of: store.accountLayout, initial: true) { columns.setLayout(store.accountLayout) }
            .onChange(of: columnSlots, initial: true) { columns.update(slots: columnSlots) }
            .onChange(of: store.expandAccountsHorizontally, initial: true) {
                columns.setAllowsHorizontalExpansion(store.expandAccountsHorizontally)
            }
            // U1 spike: `MenuBarExtra` grows its window with the content but never shrinks it.
            .onChange(of: columnPlan.columnCount) { fitPopoverWindow(columns: columnPlan.columnCount) }
            // U1 spike: the popover's view state outlives a close, and a width chosen on open
            // shows the old one for a pass. So the next open's plan is made here, from the
            // heights just drawn, and the hidden window takes its width before it reappears.
            .onDisappear {
                columns.update(slots: columnSlots)
                columns.popoverDidClose()
                if let popoverWindow { planVerticalCardsHeight(under: popoverWindow) }
                let nextPlan = columns.drawnPlan(for: columnSlots)
                fitPopoverWindow(columns: nextPlan.columnCount)
                if isLedger, fitsMenuBarWindowHeight, let fixedCardsHeight {
                    let nextFragments = PopoverCardFragment.fragments(slots: columnSlots, plan: nextPlan)
                    let nextHeight = nextFragments.compactMap { $0.fixedBounds?.upperBound }.max() ?? 0
                    let nextCap = store.expandAccountsHorizontally ? cardsCap : plannedVerticalCardsHeightCap ?? cardsCap
                    let summaryHeight = max(0, contentHeight - fixedCardsHeight)
                    heightFitter.fitWhenClosed(adjustingBy:
                        min(CGFloat(nextHeight) + summaryHeight, nextCap) - min(contentHeight, cardsCap)
                    )
                }
            }
            .onAppear {
                if fitsMenuBarWindowHeight {
                    updateLedgerScreenContentHeight()
                    heightFitter.scheduleFit(fitsLive: isLedger)
                }
            }
            // One clean system surface: Liquid Glass on Tahoe, native material on Sequoia.
            // Both paths own their full background so no redundant material muddies the host.
            .background { if isLedger { LedgerSurfaceGlow() } }
            .modifier(PopoverSurfaceModifier(
                cornerRadius: shellCorner,
                settings: surface,
                forceSolid: forceSolidSurface
            ))
            // Capture the popover's hosting window so opening Settings can dismiss it.
            .background(WindowAccessor(surface: surface, cornerRadius: shellCorner) {
                configurePopoverWindow($0, from: $1)
            })
            // G1A: the popover is the only surface with a title-ink choice, so this is the
            // one place it enters the view tree (the Settings specimen sets its own).
            .environment(\.accountTitleInk, store.accountTitleInk)
            .environment(\.pacemarkTuning, tuning.values)
            // D7/AE7 (OpenCode plan): the built-in OpenCode sign-in warning.
            .builtInSignInConfirmation()
        }
    }

    private func ledgerSection(
        _ fragment: PopoverCardFragment, provider: ProviderID, entries: [ProviderAccountEntry], now: Date,
        readings: [AccountKey: LedgerAccountPresentation]
    ) -> some View {
        let capabilityState = store.providerCapabilities[provider]?.state
        let capability = capabilityState.flatMap { state in
            guard state.recoveryPresentation != nil else { return nil as CapabilityRecoveryPresentation? }
            return capabilityRecoveryPresentation(
                state: state, hasActiveSetupSession: providerCardHasActiveSetupSession(entries: entries),
                hasRetainedReading: providerCardHasRetainedReading(entries: entries)
            )
        }
        return LedgerSectionView(
            provider: provider, name: store.displayNames[provider] ?? provider.displayName,
            entries: entries, fragment: fragment.accountRange, capability: fragment.isFirstFragment ? capability : nil,
            percentageMode: store.usagePercentageMode, now: now, paceTolerance: store.paceTolerance,
            usesEmailAsName: store.useEmailAsAccountName,
            capabilityMessage: ledgerCapabilityMessage(for: provider),
            pollInterval: (store.pollCadences[provider] ?? store.pollCadence(for: provider)).chosenInterval,
            actions: LedgerAccountActions(
                retry: { store.refreshAccountNow($0) }, canMakeMain: { store.canPromoteAccount($0) },
                makeMain: { _ = store.promoteAccount($0) }, settings: openSettingsDismissingPopover
            ),
            retryProvider: { store.refreshProviderNow(provider) },
            readings: readings,
            recentRateHints: store.validRecentRateHints
        )
    }

    private func ledgerCapabilityMessage(for provider: ProviderID) -> String? {
        switch store.providerCapabilities[provider]?.state {
        case .confirmedAbsent: "CLI unavailable"
        case .inconclusive: "CLI discovery will retry"
        default: nil
        }
    }

    private func ledgerSetupStatus(_ accounts: [ProviderAccountEntry]) -> PopoverSetupStatus {
        let waitingStart = accounts.compactMap { SetupSessions.waitingStart(for: $0.account) }.min()
        let faults = accounts.filter { entry in
            let freshness = entry.snapshot.freshness
            if entry.snapshot.planStatusRecovery != nil || SetupSessions.failureMessage(for: entry.account) != nil {
                return true
            }
            if case .stale(let reason) = freshness { return reason.isPermanent }
            return false
        }
        let needsSignIn = faults.count {
            guard case .stale(let reason) = $0.snapshot.freshness else { return false }
            if case .notLoggedIn = reason { return true }
            return reason.providerSetupOutcome?.isNeverSignedIn == true
        }
        let providersWithFaults = Set(faults.map(\.account.providerID))
        let extraCapabilityFaults = store.providerOrder.count { id in
            !providersWithFaults.contains(id) && store.providerCapabilities[id]?.state.recoveryPresentation != nil
        }
        let attentionCount = faults.count + extraCapabilityFaults
        let setupText: String? = if attentionCount == 0 { nil }
            else if needsSignIn == attentionCount { "\(needsSignIn) \(needsSignIn == 1 ? "needs" : "need") sign-in" }
            else { "\(attentionCount) \(attentionCount == 1 ? "needs" : "need") attention" }
        return PopoverSetupStatus(text: setupText, waitingStart: waitingStart)
    }

    private func ledgerSummary(
        slots: [PopoverSummarySlot], spend: [APISpendSnapshot], now: Date
    ) -> PopoverSummaryRecipe {
        let wantsReading = slots.contains(.tightest) || slots.contains(.nextReset)
        return PopoverSummaryRecipe(slots: slots, candidates: wantsReading ? store.popoverSummaryCandidates(at: now) : [],
                                    spend: spend, now: now, paceTolerance: store.paceTolerance)
    }

    private func summaryStrip(_ summary: PopoverSummaryRecipe, now: Date, scrollProxy: ScrollViewProxy?) -> some View {
        LedgerSummaryStrip(
            recipe: summary, period: store.apiSpendPeriod, mode: store.usagePercentageMode, now: now,
            onAccount: { key in
                withAnimation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion)) {
                    scrollProxy?.scrollTo(key, anchor: .center)
                }
            },
            onSpend: { openSettingsDismissingPopover(action: onOpenAPISpend) }
        )
    }

    /// One provider card, or one piece of it, in its column (KTD6).
    private func cardFragment(
        _ fragment: PopoverCardFragment,
        providerID id: ProviderID,
        entries: [ProviderAccountEntry],
        anyProviderMultiAccount: Bool,
        now: Date
    ) -> some View {
        // M5A follow-up: the popover dissolves old recipe → new recipe instead of
        // hard-cutting. The `.id` sits on the card and the ZStack around it is what makes
        // that safe here: an id swap keeps both copies alive for the fade, and stacked they
        // would briefly double the card's height — which the measured `cardsHeight` samples.
        // A ZStack overlaps them instead, so the list only ever holds the taller of the two.
        // The specimen's hidden-twin variant is deliberately not copied: a second live
        // `ProviderCardView` here would announce, claim arrivals, and read the store twice
        // per provider.
        ZStack(alignment: .topLeading) {
            ProviderCardView(
                providerID: id,
                displayName: store.displayNames[id] ?? id.raw,
                entries: entries,
                capabilityStatus: store.providerCapabilities[id],
                percentageMode: store.usagePercentageMode,
                meterStyle: store.meterStyle,
                anyProviderMultiAccount: anyProviderMultiAccount,
                now: now,
                onRetrySetup: {
                    if let account = store.primaryAccount(for: id) { store.refreshAccountNow(account.key) }
                },
                onRetryProvider: { store.refreshProviderNow(id) },
                onRetryAccount: { store.refreshAccountNow($0.key) },
                claimBankedResetReveal: { store.claimBankedResetReveal(for: $0, currentCount: $1) },
                loadingForAccount: { key in
                    // R6/R10: evaluated by glyph children, not this large body.
                    AccountLoadingState.resolve(key: key, checking: store.accountActionCheckingKeys,
                        probing: store.probingAccounts, ends: store.lastProbeEndTimes,
                        fullRefresh: store.fullRefreshInFlight)
                },
                fragment: fragment.accountRange,
                // `Layout.placeSubviews` is nonisolated but SwiftUI runs layout on the main thread.
                onMeasureColumnItem: { [columns] id, height in
                    MainActor.assumeIsolated { columns.record(height, for: id) }
                },
                accountLayout: store.accountLayout,
                useEmailAsAccountName: store.useEmailAsAccountName
            )
            .id(meterRecipeKey)
            .transition(.opacity)
        }
        // S2A: the swap is opacity only, so Reduce Motion keeps the
        // 200ms dissolve rather than hard-cutting the meter.
        .animation(
            PacemarkMotion.resolved(
                PacemarkMotion.settle,
                .crossfade,
                reduceMotion: reduceMotion
            ),
            value: meterRecipeKey
        )
        // M7A: a card that arrives rises 4pt out of a slight blur, one
        // that leaves only fades — the Settings list's vocabulary, so
        // both surfaces describe the same account change the same way.
        .transition(.settingsReveal)
    }

    /// KTD4 / R7: one card width, or exactly two plus the gap (384 / 750 at the shipped
    /// values). Read from `tuning` so the DialKit shell dials still drive it; the plan's own
    /// height model stays on `AccountColumnsMetrics.popover`.
    private func shellWidth(columns: Int) -> CGFloat {
        if isLedger { return LedgerMetrics.width(for: columns) }
        let values = tuning.values
        let card = values.shellWidth - 2 * values.shellMargin
        return values.shellWidth + CGFloat(max(columns, 1) - 1) * (card + values.cardGap)
    }

    /// The column layout's card width and gap, from the same tuning values as the shell.
    private func columnMetrics(for columns: Int) -> AccountColumnsMetrics {
        if isLedger {
            var metrics = LedgerMetrics.columns
            let total = LedgerMetrics.width(for: columns) - 2 * LedgerMetrics.margin
            metrics.columnWidth = Double((total - CGFloat(columns - 1) * LedgerMetrics.columnGap) / CGFloat(columns))
            return metrics
        }
        let values = tuning.values
        var metrics = AccountColumnsMetrics.popover
        metrics.columnWidth = values.shellWidth - 2 * values.shellMargin
        metrics.cardGap = values.cardGap
        return metrics
    }

    /// U1 spike: a wider plan grows the `MenuBarExtra` window on its own; a narrower one has
    /// to be fitted, or the content sits centred in the old width with stray shadow edges.
    /// The left edge stays on the status item.
    private func fitPopoverWindow(columns count: Int) {
        let width = shellWidth(columns: count)
        DispatchQueue.main.async {
            guard let window = popoverWindow, window.frame.width > width + 0.5 else { return }
            var frame = window.frame
            frame.size.width = width
            window.setFrame(frame, display: window.isVisible)
            window.invalidateShadow()
        }
    }

    /// M5A follow-up: one key for the whole card list, read once per body pass.
    private var meterRecipeKey: String { MeterRecipeKey.key(for: store.meterStyle) }

    /// Native pattern: navigating out of the transient menu-bar popover into the persistent
    /// Settings window dismisses the popover (mirrors Control Center → System Settings). The
    /// popover is recreated on next menu-bar click, so closing its window is safe.
    ///
    /// SW1: the popover fades out while Settings fades in, so the handoff is one crossfade
    /// instead of a cut. The close rides the fade's own completion, so the two share one
    /// clock, and the alpha is restored after it because `MenuBarExtra` may reuse the window
    /// for the next open. KB1: from ⌘, both halves are instant.
    private func openSettingsDismissingPopover() {
        openSettingsDismissingPopover(action: nil)
    }

    private func openSettingsDismissingPopover(action: (() -> Void)?) {
        PopoverWindowDismissal.dismiss(popoverWindow)
        (action ?? onOpenSettings)()
    }

    private func planVerticalCardsHeight(under window: NSWindow) {
        let visibleScreenHeight = visibleScreenHeightOverride ?? PopoverWindowHeightFitter.visibleFrame(
            under: window.frame,
            screens: NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) },
            fallback: window.screen?.visibleFrame
        )?.height
        plannedVerticalCardsHeightCap = PopoverCardMetrics.verticalCardsHeightCap(
            visibleScreenHeight: visibleScreenHeight
        )
    }

    private func configurePopoverWindow(_ window: NSWindow?, from anchor: NSView) {
        popoverWindow = window
        guard let window else { return }
        onResolvePopoverWindow?(window)
        // The first layout has no previous close to plan from.
        if plannedVerticalCardsHeightCap == nil { planVerticalCardsHeight(under: window) }
        if fitsMenuBarWindowHeight, heightFitter.window !== window {
            heightFitter.window = window
            heightFitter.anchor = anchor
            heightFitter.scheduleFit(fitsLive: isLedger)
        }
        if fitsMenuBarWindowHeight { updateLedgerScreenContentHeight() }
        let radius = shellCorner
        // HR-33: keep the custom content radius, but clear the MenuBarExtra host backing
        // so the popover has exactly one system material layer at the rounded edge.
        // Idempotent: this runs on every view update, and re-assigning window properties
        // that already hold the value still invalidates the window.
        if window.isOpaque { window.isOpaque = false }
        if window.backgroundColor != .clear { window.backgroundColor = .clear }
        // PC1 (Kyle, 2026-09-23): an unbundled `swift run` (the `--demo` QA path) gets a host
        // background that `.containerBackground(.clear, for: .window)` does not remove: flat
        // leaf views spanning the window (a backdrop, a grey fill, a vibrancy layer), clipped
        // only by the window's smaller corner, so a filled second corner showed outside the
        // r22 shell. Those leaves are rounded to the shell's radius. Not the host view itself:
        // masking a parent that holds the live glass made the popover flicker.
        // SQ2 (macOS 15.7.7 VM, 2026-10-30): on macOS 15 the hosting view also keeps the
        // small text and controls as direct leaves. Rounding those at the shell radius
        // clipped their ink. Only leaves that span the content qualify.
        var reshaped = false
        let contentBounds = window.contentView?.bounds ?? .zero
        for leaf in window.contentView?.subviews ?? [] where leaf.subviews.isEmpty {
            guard let layer = leaf.layer,
                  layer.cornerRadius != radius || !layer.masksToBounds,
                  PopoverHostBackdrop.spansContent(leaf.frame, bounds: contentBounds, cornerRadius: radius)
            else { continue }
            layer.cornerRadius = radius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            reshaped = true
        }
        // PC3 (2026-10-13): the window server draws the window shadow, and its hairline rim, at
        // the window's own tighter corner, which no view or layer here can reshape. That rim was
        // the second corner outside the shell (the faint outline on 26, likely the filled corner
        // reported on 27). Turning the shadow off removed it; the glass edge carries the outline.
        if window.hasShadow != surface.windowShadow { window.hasShadow = surface.windowShadow }
        PopoverShadowWindow.sync(with: window, settings: surface, cornerRadius: radius)
        if surface.reshapeHostChrome {
            if PopoverHostChrome.reshape(in: window, sparing: anchor, cornerRadius: radius) { reshaped = true }
        } else if PopoverHostChrome.restoreChrome() {
            reshaped = true
        }
        if reshaped { window.invalidateShadow() }
    }

    private func updateLedgerScreenContentHeight() {
        guard isLedger, let available = heightFitter.availableContentHeight() else { return }
        if ledgerScreenContentHeight.map({ abs($0 - available) <= PopoverWindowHeightFitter.tolerance }) != true {
            ledgerScreenContentHeight = available
        }
    }

    /// PC2: the surface the popover draws; the pinned DialKit copy always keeps the shell.
    private var surface: PopoverSurfaceSettings {
        var settings = tuning.surface
        if isPinnedTuningCopy { settings.surface = .pacemark }
        return settings
    }

    /// PA10: compatibility setup cards and the footer use the same typed outcomes.
    private var compatibilitySetupStatus: PopoverSetupStatus {
        if let outcome = claudeGuidedSetupOutcome {
            let account = ProviderAccount.builtIn(for: .claude)
            return PopoverSetupStatus(
                text: PopoverSetupStatusText.claude(outcome: outcome, isWaiting: SetupSessions.isWaiting(for: account)),
                waitingStart: SetupSessions.waitingStart(for: account)
            )
        }
        if let action = codexConnectionAction {
            let account = ProviderAccount.builtIn(for: .codex)
            return PopoverSetupStatus(
                text: PopoverSetupStatusText.codex(action: action, isWaiting: SetupSessions.isWaiting(for: account)),
                waitingStart: SetupSessions.waitingStart(for: account)
            )
        }
        return PopoverSetupStatus()
    }

    private var claudeGuidedSetupOutcome: ProviderSetupOutcome? {
        guard store.providerOrder.contains(.claude),
              case .stale(let reason) = store.appDisplaySnapshot(for: .claude).freshness else { return nil }
        switch reason.providerSetupOutcome {
        case .claudeLoginRequired, .claudeTrustRequired:
            return reason.providerSetupOutcome
        default:
            return nil
        }
    }

    /// PA10: the footer reads the *same* action enum the Codex card below it reads, instead
    /// of collapsing four states into "does Codex need connecting".
    private var codexConnectionAction: CodexConnectionAction? {
        guard store.providerOrder.contains(.codex) else { return nil }
        return store.appDisplaySnapshot(for: .codex).codexConnectionAction
    }

}

/// KTD17/KTD18: only the small footer observes fast work signals and redraws its clock.
/// The card stack and PopoverView's minute timeline never receive per-frame state writes.
private struct RefreshFooter: View {
    let store: UsageStore
    let anchors: FreshnessStamp.Anchors
    let now: Date
    let setup: PopoverSetupStatus
    let openMenuBarSettings: () -> Void
    let openSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let run = store.userRefreshRun
        let work = store.visibleRefreshWork
        let holdEnd = work.popoverReceiptDeadline
        LoadingTimeline(active: false, until: holdEnd, interval: 1 / 4) { date in
            let resting = !work.isInFlight && !(holdEnd.map { date < $0 } ?? false)
            let receipt = RefreshReceiptPresentation.line(run: run, isResting: resting, now: date,
                                                          title: { store.refreshReceiptTitle(for: $0) })
            HStack(spacing: PDS.Space.s) {
                LoadingTimeline(active: receipt == nil && setup.waitingStart != nil, interval: 1) { clock in
                    let status = PopoverFooterStatus.resolve(setup: setup, anchors: anchors, now: now, clock: clock)
                    ZStack(alignment: .leading) {
                        if let receipt {
                            receiptLine(receipt).id(receipt).transition(receiptTransition)
                        } else {
                            Text(status.text)
                                .accessibilityIdentifier("popover.footer.status")
                                .pdsHoverTip(status.text)
                                .font(PDS.Typography.secondary.monospacedDigit())
                                .foregroundStyle(ProviderStyle.tertiaryText(scheme: scheme))
                                .lineLimit(1)
                                .contentTransition(status.rollValue.map {
                                    PacemarkMotion.numericText(value: $0, reduceMotion: reduceMotion)
                                } ?? .identity)
                                .id(status.kind)
                                .transition(receiptTransition)
                        }
                    }
                    .clipped()
                    .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .crossfade,
                                reduceMotion: reduceMotion), value: status.kind)
                    .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .crossfade,
                                reduceMotion: reduceMotion), value: receipt)
                }
                Spacer(minLength: 0)
                PopoverFooterActions(
                    isRefreshing: work.isInFlight, refresh: { store.refreshNow() },
                    openSettings: openSettings, openMenuBarSettings: openMenuBarSettings
                )
                PopoverQuitButton()
            }
            .frame(height: PopoverFooterActions.hitSize)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("popover.footer")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var receiptTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                              removal: .move(edge: .top).combined(with: .opacity))
    }

    private func receiptLine(_ line: RefreshReceiptPresentation.Line) -> some View {
        HStack(spacing: PDS.Space.xs) {
            if line.checked {
                Image(systemName: "checkmark").font(PDS.Typography.caps).foregroundStyle(.tertiary)
            }
            Text(line.text).foregroundStyle(.secondary).truncationMode(.tail)
            if let count = line.count {
                Text(count).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, PDS.Space.xs)
                    .layoutPriority(1)
            }
        }
        .font(PDS.Typography.secondary.monospacedDigit())
        .lineLimit(1)
    }
}

/// PA10: derive the setup message from the same outcome or action the card presents.
enum PopoverSetupStatusText {
    static func claude(outcome: ProviderSetupOutcome, isWaiting: Bool) -> String {
        if isWaiting {
            return outcome == .claudeLoginRequired
                ? "Waiting for Claude sign-in…"
                : "Waiting for approval…"
        }
        // R2C6: one verb for one act — the untyped preset no longer says "Set up".
        return ProviderSignInCopy.popoverSetup(for: .claude)
    }

    static func codex(action: CodexConnectionAction, isWaiting: Bool) -> String {
        guard !isWaiting else { return "Waiting for Codex sign-in…" }
        switch action {
        // R2C6: the footer shares the card's vocabulary instead of "Connect"/"Reconnect".
        case .connect: return ProviderSignInCopy.popoverSetup(for: .codex)
        case .reconnect: return ProviderSignInCopy.popoverSetup(for: .codex, again: true)
        case .showPrivacyGuidance: return "Codex needs file access"
        case .resolveStorage: return "Codex sign-in needs relocating"
        }
    }

    /// R2M12: the card names the action while the footer shows elapsed time.
    static func waiting(elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed))
        if seconds < 60 { return "Waiting \(seconds)s" }
        if seconds < 3600 {
            return "Waiting \(seconds / 60)m \(padded(seconds % 60))s"
        }
        return "Waiting \(seconds / 3600)h \(padded((seconds % 3600) / 60))m"
    }

    private static func padded(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

struct PopoverSetupStatus {
    var text: String?
    /// A waiting handoff without a trusted start keeps its setup text.
    var waitingStart: Date?
}

struct PopoverFooterStatus: Equatable {
    enum Kind: Hashable {
        case waiting
        case setup
        case updated
        case lastChecked
        case never
    }

    let kind: Kind
    let text: String
    let rollValue: Double?

    static func resolve(
        setup: PopoverSetupStatus, anchors: FreshnessStamp.Anchors, now: Date, clock: Date
    ) -> Self {
        if let start = setup.waitingStart {
            // The waiting clock swaps tabular digits without rolling once per second.
            return Self(kind: .waiting,
                        text: PopoverSetupStatusText.waiting(elapsed: clock.timeIntervalSince(start)), rollValue: nil)
        }
        if let text = setup.text {
            return Self(kind: .setup, text: text, rollValue: nil)
        }
        let stamp = FreshnessStamp.resolve(anchors, now: now)
        let kind: Kind = switch stamp.kind {
        case .updated: .updated
        case .lastChecked: .lastChecked
        case .never: .never
        }
        return Self(kind: kind, text: stamp.text, rollValue: stamp.rollValue)
    }
}

/// The popover shell: 19pt inset / 384pt overall, tuned in the onboarding HTML mockup
/// (Jul 2026). R2C20: the Appearance specimen derives its card width from these so a
/// preview can never draw a card the popover doesn't.
enum PopoverCardMetrics {
    static let shellWidth: CGFloat = 384
    static let shellMargin: CGFloat = 19
    /// One source with the column planner, so the cards it measures and the widths it plans
    /// can't drift apart.
    static let cardWidth = CGFloat(AccountColumnsMetrics.popover.columnWidth)
    static let cardPadding = CGFloat(AccountColumnsMetrics.popover.cardPadding)
    static let accountGap = CGFloat(AccountColumnsMetrics.popover.accountGap)
    /// The card stack scrolls past this height; with two columns it caps the taller one (R8).
    static let cardsHeightCap: CGFloat = 640
    static let verticalCardsHeightMax: CGFloat = 900
    /// A guard against a nonsense screen reading, not a design floor: on a short laptop screen
    /// the list scrolls sooner so the footer stays above the Dock.
    static let verticalCardsHeightMin: CGFloat = 300
    /// Budget for the roomier compatibility layout's shell padding, card gap and footer,
    /// plus clearance above the Dock.
    static let popoverChromeHeight = 2 * shellMargin + PacemarkTuning().cardGap
        + PopoverFooterActions.hitSize + PDS.Space.xl

    /// Vertical-only layout: scroll at the space on screen or 900pt, whichever is smaller. An
    /// unknown screen keeps the two-column cap.
    static func verticalCardsHeightCap(visibleScreenHeight: CGFloat?) -> CGFloat {
        guard let visibleScreenHeight else { return cardsHeightCap }
        return max(verticalCardsHeightMin, min(verticalCardsHeightMax, visibleScreenHeight - popoverChromeHeight))
    }

    /// KTD4 / R7: one card width (384 overall) or exactly two plus the 20pt gap (750).
    static func shellWidth(columns: Int) -> CGFloat {
        CGFloat(AccountColumnsMetrics.popover.gridWidth(columns: columns)) + 2 * shellMargin
    }
}

/// L2A geometry. The gutter offset is measured from the scroll viewport's trailing edge,
/// which coincides with the cards' right edge 19pt inside the shell: pushing the 3pt
/// capsule out by 12.5pt lands its centre 8pt from the shell edge.
private enum PopoverScrollIndicatorMetrics {
    static let width: CGFloat = 3
    static let minimumLength: CGFloat = 24
    static let endInset: CGFloat = 6
    static let shellMargin: CGFloat = PopoverCardMetrics.shellMargin
    static let centreFromShellEdge: CGFloat = 8
    static let gutterOffset: CGFloat = shellMargin - centreFromShellEdge + width / 2
}

/// One read of the scroll viewport, shared by the feather and the indicator so the two
/// stay in step and the popover installs a single `onScrollGeometryChange`.
private struct PopoverScrollMetrics: Equatable {
    var offset: CGFloat = 0
    var viewport: CGFloat = 0
    var content: CGFloat = 0

    var overflows: Bool { viewport > 0 && content > viewport + 1 }
    var continuesBelow: Bool { offset + viewport < content - 4 }
    var continuesAbove: Bool { offset > 1 }
}

/// SC1: the scroll chrome's state, out of `PopoverView`'s body. Each property is written
/// only when it changes, so a scroll frame re-renders the indicator alone and the feather
/// only when the list stops or starts continuing below the cap.
@MainActor
@Observable
private final class PopoverScrollModel {
    private(set) var metrics = PopoverScrollMetrics()
    /// Content extends past the scroll cap and isn't scrolled to the bottom — gates the
    /// bottom fade so it never softens a fully visible last card.
    private(set) var continuesBelow = false
    /// Scrolled off the top: cards are passing the viewport edge, so the top edge clips hard.
    private(set) var continuesAbove = false
    private(set) var indicatorVisible = false
    @ObservationIgnored private var indicatorHideTask: Task<Void, Never>?

    /// Called only when the metrics changed (`onScrollGeometryChange` compares them).
    func update(_ metrics: PopoverScrollMetrics) {
        self.metrics = metrics
        if continuesBelow != metrics.continuesBelow { continuesBelow = metrics.continuesBelow }
        if continuesAbove != metrics.continuesAbove { continuesAbove = metrics.continuesAbove }
        flashIndicator(overflows: metrics.overflows)
    }

    /// Appears on scroll, holds 900ms, then fades. Each geometry change restarts the hold,
    /// so a continuous drag keeps it lit and it settles once the list stops moving.
    private func flashIndicator(overflows: Bool) {
        indicatorHideTask?.cancel()
        guard overflows else {
            if indicatorVisible { indicatorVisible = false }
            return
        }
        if !indicatorVisible { indicatorVisible = true }
        indicatorHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.indicatorVisible = false
        }
    }
}

/// The scroll viewport's mask (R2C23): crisp everywhere except a back-loaded bottom fade while
/// content continues below the cap.
///
/// FA1 (2026-10-03 perf bench): the fade's animation is scoped to the band's opacity. It used
/// to wrap the whole ScrollView, and the feather flips in the same transaction as the open's
/// 0 → measured height change, so the card list grew open over ~12 frames on every open —
/// the entrance M9C removed — re-rendering the popover on each frame.
private struct PopoverScrollFeather: View {
    let model: PopoverScrollModel
    /// CS1: how far the mask reaches past the viewport so card shadows draw whole. Always at
    /// the sides; at the top and bottom only while no card is cut there, so a scrolled list
    /// keeps its hard top edge (TF2) and its bottom fade inside the viewport.
    let bleed: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// R2C23: 14pt, down from 26 — the old band was taller than a whole Micro meter row, so
    /// the last chip in the list rendered as a half-dissolved ghost and the card's bottom rim
    /// never drew at all. Notification Centre, Raycast and Linear all fade ~12–16pt.
    private static let featherHeight: CGFloat = 14

    /// R2C23: non-linear, so the fade is back-loaded and the top two-thirds of the band stays
    /// crisp — a soft edge rather than missing data. A straight `LinearGradient` between two
    /// colours could not express it; these are its three stops.
    private static let featherStops: [Gradient.Stop] = [
        Gradient.Stop(color: .black, location: 0),
        Gradient.Stop(color: .black.opacity(0.55), location: 0.5),
        Gradient.Stop(color: .black.opacity(0), location: 1),
    ]

    var body: some View {
        let _ = BenchCounters.hit("PopoverScrollFeather")
        let fadesOut = model.continuesBelow
        VStack(spacing: .zero) {
            Rectangle().fill(.black)
            ZStack {
                LinearGradient(stops: Self.featherStops, startPoint: .top, endPoint: .bottom)
                // The gated case: an opaque band over the fade, so a popover that doesn't
                // scroll keeps its crisp last card edge. FA1: the body-scoped animation
                // reaches this opacity only — never the band's place in a growing viewport.
                // S2A: pure mask opacity, so Reduce Motion keeps the 200ms softening.
                Rectangle().fill(.black)
                    .animation(
                        PacemarkMotion.resolved(PacemarkMotion.settle, .crossfade, reduceMotion: reduceMotion)
                    ) { $0.opacity(fadesOut ? 0 : 1) }
            }
            .frame(height: Self.featherHeight)
        }
        .padding(.horizontal, -bleed)
        .padding(.top, model.continuesAbove ? 0 : -bleed)
        .padding(.bottom, fadesOut ? 0 : -bleed)
    }
}

/// L2A: a 3pt capsule whose centre sits 8pt from the shell's right edge, so it lives wholly
/// inside the 19pt gutter and never touches a card (the cards' right edge is 19pt in).
/// No track, no well, no hover growth — the three things the stock scroller was faulted
/// for. Drawn only while the content overflows the 640pt cap.
private struct PopoverScrollIndicator: View {
    let model: PopoverScrollModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = BenchCounters.hit("PopoverScrollIndicator")
        if model.metrics.overflows {
            Capsule()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.28 : 0.30))
                .opacity(model.indicatorVisible ? 1 : 0)
                // Fade-out is the specified 200ms on `settle`'s curve; the appearance is
                // the shorter `quickSettle` so the cue is already there when the finger
                // lands. S2A: the capsule only ever changes opacity, so Reduce Motion keeps
                // both timings — the geometry below is what stays untweened.
                .animation(visibilityAnimation, value: model.indicatorVisible)
                // Geometry sits outside the animation scope so the capsule slides with the
                // scroll rather than easing behind it.
                .frame(width: PopoverScrollIndicatorMetrics.width, height: length)
                .offset(x: PopoverScrollIndicatorMetrics.gutterOffset, y: offsetY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var visibilityAnimation: Animation? {
        PacemarkMotion.resolved(
            model.indicatorVisible ? PacemarkMotion.quickSettle : PacemarkMotion.settle,
            .crossfade,
            reduceMotion: reduceMotion
        )
    }

    /// Proportional length — viewport × (viewport / content) — floored at 24pt so a very
    /// long list still leaves something to see, and capped by the inset track.
    private var length: CGFloat {
        let viewport = model.metrics.viewport
        let content = model.metrics.content
        guard viewport > 0, content > viewport else { return 0 }
        let track = max(viewport - 2 * PopoverScrollIndicatorMetrics.endInset, 0)
        return min(track, max(PopoverScrollIndicatorMetrics.minimumLength, viewport * (viewport / content)))
    }

    private var offsetY: CGFloat {
        let metrics = model.metrics
        let track = max(metrics.viewport - 2 * PopoverScrollIndicatorMetrics.endInset, 0)
        let travel = max(track - length, 0)
        let scrollable = max(metrics.content - metrics.viewport, 1)
        let progress = min(max(metrics.offset / scrollable, 0), 1)
        return PopoverScrollIndicatorMetrics.endInset + travel * progress
    }
}

struct PopoverSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    var settings: PopoverSurfaceSettings = .shipping
    /// Render-harness only: force the solid shell (ImageRenderer can't rasterize glass).
    var forceSolid: Bool = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if !settings.usesPacemarkShell && !forceSolid {
            // PC2 tuning: the host's own glass (rounded to the shell in `configurePopoverWindow`),
            // made more opaque by a flat wash in the same shape. Nothing of ours is glass.
            let (wash, opacity) = colorScheme == .light
                ? (settings.lightTint, settings.lightTintOpacity)
                : (settings.darkTint, settings.darkTintOpacity)
            content.background(wash.opacity(opacity), in: shape)
        } else if reduceTransparency || forceSolid || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay { if cornerRadius > 0 { shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1) } }
        } else {
            let (tint, opacity) = colorScheme == .light
                ? (settings.lightTint, settings.lightTintOpacity)
                : (settings.darkTint, settings.darkTintOpacity)
            content.modifier(PDSSurface(radius: cornerRadius, tint: tint, opacity: opacity,
                                        clear: settings.glass == .clear))
        }
    }
}

/// Resolves the `NSWindow` hosting a SwiftUI view. Used to get a direct handle on the
/// `MenuBarExtra(.window)` popover window — SwiftUI exposes no first-class dismissal for
/// it, and matching by private class name is brittle, so we read `view.window` instead.
private struct WindowAccessor: NSViewRepresentable {
    /// Unused in the body; a changed surface or radius makes SwiftUI call `updateNSView` again.
    var surface: PopoverSurfaceSettings = .shipping
    var cornerRadius: CGFloat = 0
    /// The window, and the accessor's own view so callers can tell their content apart from
    /// the host's chrome.
    let onResolve: (NSWindow?, NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view.window, view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView.window, nsView) }
    }
}

/// SQ2: which leaf views of the popover's content view PC1 may round to the shell's corner.
/// A host backdrop spans the content; the macOS 15 hosting view also keeps small drawing
/// leaves there (footer text, icon buttons, focus rings), which a 22pt corner clips into pills.
enum PopoverHostBackdrop {
    /// Edges may sit this far off the content bounds (fractional backing scales, a resize pass).
    nonisolated static let tolerance: CGFloat = 1

    /// True when `frame` (in the content view's coordinates) covers `bounds` edge to edge, and
    /// the content is big enough to carry the corner at all, so a zero-size first pass never
    /// qualifies a small view.
    nonisolated static func spansContent(_ frame: NSRect, bounds: NSRect, cornerRadius: CGFloat) -> Bool {
        guard bounds.width >= cornerRadius * 2, bounds.height >= cornerRadius * 2 else { return false }
        return abs(frame.minX - bounds.minX) <= tolerance
            && abs(frame.minY - bounds.minY) <= tolerance
            && abs(frame.maxX - bounds.maxX) <= tolerance
            && abs(frame.maxY - bounds.maxY) <= tolerance
    }
}

/// PC2 (macOS 27): the MenuBarExtra host draws its own system glass behind the popover again,
/// at the system's tighter corner radius, and `.containerBackground(.clear, for: .window)` no
/// longer removes it, so a filled second corner showed outside the r22 shell. The host's
/// glass and vibrancy views (everything outside the hosting view that renders `PopoverView`)
/// are reshaped to the shell through their own public corner APIs. No layer is masked, which
/// made the live glass flicker (BUGS.md), and our own SwiftUI glass is never touched.
@MainActor
private enum PopoverHostChrome {
    private static let log = Logger(subsystem: "com.kezaer.pacemark", category: "popover-window")
    private static var loggedWindows: Set<ObjectIdentifier> = []
    /// Host corner state as first seen, so the tuning toggle can hand it back.
    private static var glassOriginals: [ObjectIdentifier: (view: NSView, radius: CGFloat)] = [:]
    private static var maskOriginals: [ObjectIdentifier: (view: NSVisualEffectView, mask: NSImage?)] = [:]

    static func restoreChrome() -> Bool {
        var changed = false
        if #available(macOS 26.0, *) {
            for (_, original) in glassOriginals {
                (original.view as? NSGlassEffectView)?.cornerRadius = original.radius
                changed = true
            }
        }
        glassOriginals.removeAll()
        for (_, original) in maskOriginals {
            original.view.maskImage = original.mask
            changed = true
        }
        maskOriginals.removeAll()
        return changed
    }

    /// Returns true when a view changed shape, so the caller can refresh the window shadow.
    static func reshape(in window: NSWindow, sparing anchor: NSView, cornerRadius: CGFloat) -> Bool {
        guard let root = window.contentView?.superview ?? window.contentView else { return false }
        let content = hostingView(containing: anchor)
        logHierarchyOnce(window, root: root, content: content)
        return reshape(root, sparing: content, cornerRadius: cornerRadius)
    }

    private static func reshape(_ view: NSView, sparing content: NSView?, cornerRadius: CGFloat) -> Bool {
        if view === content { return false }
        var changed = false
        if #available(macOS 26.0, *), let glass = view as? NSGlassEffectView {
            if glass.cornerRadius != cornerRadius {
                let key = ObjectIdentifier(glass)
                if glassOriginals[key] == nil { glassOriginals[key] = (glass, glass.cornerRadius) }
                glass.cornerRadius = cornerRadius
                changed = true
            }
        } else if let effect = view as? NSVisualEffectView, effect.maskImage?.size.width != cornerRadius * 2 + 1 {
            let key = ObjectIdentifier(effect)
            if maskOriginals[key] == nil { maskOriginals[key] = (effect, effect.maskImage) }
            effect.maskImage = roundedMask(cornerRadius: cornerRadius)
            changed = true
        }
        for child in view.subviews where reshape(child, sparing: content, cornerRadius: cornerRadius) {
            changed = true
        }
        return changed
    }

    /// The outermost hosting view above the accessor: SwiftUI's own glass lives inside it.
    private static func hostingView(containing anchor: NSView) -> NSView? {
        PopoverWindowHeightFitter.outermostHostingView(containing: anchor)
    }

    /// A resizable rounded-rect mask, the documented way to shape an `NSVisualEffectView`.
    private static func roundedMask(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }

    /// One structural dump per popover window once it has a size (class names, frames, corner
    /// state; no content), so a future OS's host layout can be read with
    /// `/usr/bin/log show --predicate 'category == "popover-window"'`. Views inside our hosting
    /// view are listed a few levels deep, because the host's backdrop can sit there too (PC1).
    private static func logHierarchyOnce(_ window: NSWindow, root: NSView, content: NSView?) {
        guard window.frame.width > 10, loggedWindows.insert(ObjectIdentifier(window)).inserted else { return }
        var lines = ["\(type(of: window)) \(NSStringFromRect(window.frame)) style=\(window.styleMask.rawValue)"
            + " shadow=\(window.hasShadow) opaque=\(window.isOpaque) level=\(window.level.rawValue)"]
        func visit(_ view: NSView, depth: Int, insideContent: Int?) {
            let layer = view.layer
            let marker = view === content ? " [content]" : ""
            lines.append(String(repeating: "  ", count: depth)
                + "\(type(of: view)) \(NSStringFromRect(view.frame)) r=\(layer?.cornerRadius ?? -1)"
                + " mask=\(layer?.masksToBounds ?? false) hidden=\(view.isHidden)"
                + " bg=\(layer?.backgroundColor != nil) filters=\(layer?.filters?.count ?? 0)\(marker)")
            let nested = view === content ? 0 : insideContent.map { $0 + 1 }
            if let nested, nested >= 4 { return }
            view.subviews.forEach { visit($0, depth: depth + 1, insideContent: nested) }
        }
        visit(root, depth: 0, insideContent: nil)
        // Layers with no view of their own (a backdrop sublayer can draw the host's edge).
        func visitLayer(_ layer: CALayer, depth: Int) {
            guard depth < 5 else { return }
            for sub in layer.sublayers ?? [] where !(sub.delegate is NSView) {
                lines.append("L" + String(repeating: "  ", count: depth) + "\(type(of: sub)) \(NSStringFromRect(sub.frame))"
                    + " r=\(sub.cornerRadius) mask=\(sub.masksToBounds) bg=\(sub.backgroundColor != nil)"
                    + " border=\(sub.borderWidth) filters=\(sub.filters?.count ?? 0) shadow=\(sub.shadowOpacity)")
                visitLayer(sub, depth: depth + 1)
            }
        }
        if let rootLayer = root.layer { visitLayer(rootLayer, depth: 0) }
        if let contentLayer = content?.layer { visitLayer(contentLayer, depth: 0) }
        // The unified log truncates a message at about 1 KB, which cut the 15.7.7 dump off
        // before the views that mattered; each chunk stays under that.
        let chunks = logChunks(lines, limit: 900)
        for (index, chunk) in chunks.enumerated() {
            log.notice("Popover window hierarchy (\(index + 1)/\(chunks.count)):\n\(chunk, privacy: .public)")
        }
    }

    /// Whole lines joined into chunks of at most `limit` UTF-8 bytes (a longer line is its own chunk).
    nonisolated static func logChunks(_ lines: [String], limit: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for line in lines {
            if !current.isEmpty, current.utf8.count + 1 + line.utf8.count > limit {
                chunks.append(current)
                current = ""
            }
            current += current.isEmpty ? line : "\n" + line
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}

/// PS1 (2026-10-13): the popover's own shadow is off (PC3) because the window server draws it at
/// the window's tighter corner. This draws a replacement at the shell's corner from a second,
/// click-through borderless window ordered just below the popover as a child window. The shadow
/// is cut out under the shell so it never darkens the glass. It mirrors the popover's frame,
/// visibility and alpha (the Settings handoff fades the popover), and goes when the popover closes.
@MainActor
final class PopoverShadowWindow {
    private static var byParent: [ObjectIdentifier: PopoverShadowWindow] = [:]

    static func sync(with parent: NSWindow, settings: PopoverSurfaceSettings, cornerRadius: CGFloat) {
        let key = ObjectIdentifier(parent)
        guard settings.customShadow else {
            byParent.removeValue(forKey: key)?.tearDown()
            return
        }
        let style = Style(
            cornerRadius: cornerRadius,
            opacity: settings.customShadowOpacity,
            blur: settings.customShadowRadius,
            y: settings.customShadowY
        )
        if let existing = byParent[key] {
            existing.update(style)
        } else {
            byParent[key] = PopoverShadowWindow(parent: parent, style: style)
        }
    }

    struct Style: Equatable {
        var cornerRadius: CGFloat
        var opacity: Double
        var blur: Double
        var y: Double
        /// Room around the shell for the blur and offset to fall off before the window edge.
        var pad: CGFloat { CGFloat(blur * 2.5 + abs(y)) + 2 }
    }

    private weak var parent: NSWindow?
    private let window: NSWindow
    private let host: NSHostingView<PopoverShadowView>
    private var style: Style
    private var observers: [NSObjectProtocol] = []
    private var kvo: [NSKeyValueObservation] = []

    private init(parent: NSWindow, style: Style) {
        self.parent = parent
        self.style = style
        host = NSHostingView(rootView: PopoverShadowView(style: style))
        window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.level = parent.level
        window.collectionBehavior = parent.collectionBehavior.union([.transient, .ignoresCycle])
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            observers.append(center.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { _ in
            MainActor.assumeIsolated { PopoverShadowWindow.byParent.removeValue(forKey: ObjectIdentifier(parent))?.tearDown() }
        })
        kvo.append(parent.observe(\.isVisible) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.follow() }
        })
        kvo.append(parent.observe(\.alphaValue) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.follow() }
        })
        follow()
    }

    private func update(_ style: Style) {
        guard style != self.style else { return }
        self.style = style
        host.rootView = PopoverShadowView(style: style)
        follow()
    }

    private func follow() {
        guard let parent else { return tearDown() }
        guard parent.isVisible else {
            if window.isVisible { window.orderOut(nil) }
            return
        }
        let frame = parent.frame.insetBy(dx: -style.pad, dy: -style.pad)
        if window.frame != frame { window.setFrame(frame, display: true) }
        if window.alphaValue != parent.alphaValue { window.alphaValue = parent.alphaValue }
        if window.parent !== parent {
            parent.addChildWindow(window, ordered: .below)
        } else if !window.isVisible {
            window.order(.below, relativeTo: parent.windowNumber)
        }
    }

    private func tearDown() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        kvo.removeAll()
        parent?.removeChildWindow(window)
        window.orderOut(nil)
    }
}

struct PopoverShadowView: View {
    let style: PopoverShadowWindow.Style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
        shape
            .fill(Color.black)
            .shadow(color: .black.opacity(style.opacity), radius: style.blur, y: style.y)
            .padding(style.pad)
            // Keep only what falls outside the shell: the glass above stays untouched.
            .mask {
                Rectangle()
                    .overlay(shape.padding(style.pad).blendMode(.destinationOut))
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

/// NB1: the per-account values that change a card's height, flattened in card order.
struct PopoverCardLayoutSignature: Equatable {
    var freshness: [Freshness]
    var sessions: [SetupSessionState]
    var rows: [[WindowKind]]
    /// How many remembered windows draw a reset line. In the Full style that row is shorter
    /// than the meter it replaces, so a reset passing changes the stack's height.
    var resetLines = 0
}

/// The pinned fixture keeps the popover’s hidden system scrollbar and scrolls via AX actions.
private struct QAScrollActions<ID: Hashable>: ViewModifier {
    let proxy: ScrollViewProxy?
    let first: ID?
    let last: ID?

    @ViewBuilder func body(content: Content) -> some View {
        if CommandLine.arguments.contains("--qa-display") {
            content
                .accessibilityAction(named: "QA scroll top") {
                    if let first { proxy?.scrollTo(first, anchor: .top) }
                }
                .accessibilityAction(named: "QA scroll bottom") {
                    if let last { proxy?.scrollTo(last, anchor: .bottom) }
                }
        } else {
            content
        }
    }
}
