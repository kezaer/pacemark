import AppKit
import PacemarkCore
import SwiftUI
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState, .serialized)
struct LedgerHostedGeometryTests {
    private let now = DemoFixture.now

    @Test func overflowMenuFitsTheLedgerRowBudget() {
        let menu = PDSOverflowMenu("Account actions") { Button("Check Now") {} }
            .environment(\.insidePDSCard, true)
        let size = NSHostingView(rootView: menu).fittingSize
        #expect(size.width == PDS.Metrics.overflowMenu)
        #expect(size.height == PDS.Metrics.overflowMenu)
    }

    @Test(arguments: [1, 2])
    func renderedCardsMatchThePlan(columnCount: Int) throws {
        let single = entry(DemoFixture.codexSnapshot)
        let multi = entry(DemoFixture.claudeSnapshot)
        let retained = entry(DemoFixture.claudeSnapshot.markedStale(.providerSetup(.claudeLoginRequired)), label: "Retained")
        let wrapped = entry(.stale(for: .grok, reason: .providerSetup(.grokAuthAbsent)))
        let recovery = entry(.pending(for: .cursor))
        let banked = entry(UsageSnapshot(
            providerID: .codex, windows: single.snapshot.windows, planLabel: nil,
            bankedResets: 4, capturedAt: now, freshness: .live
        ), label: "Banked")
        let capability = try #require(capabilityRecoveryPresentation(
            state: .confirmedAbsent, hasActiveSetupSession: false
        ))
        let byProvider: [ProviderID: [ProviderAccountEntry]] = [
            .codex: [single, banked], .claude: [multi, retained], .grok: [wrapped], .cursor: [recovery],
        ]
        let feedback = "Couldn’t use the reset. Try again."
        let readings = Dictionary(uniqueKeysWithValues: byProvider.values.flatMap { entries in
            entries.map { entry in
                let isBanked = entry.account.key == banked.account.key
                return (entry.account.key, presentation(entry, resetStatus: isBanked ? .using : nil,
                                                        resetFeedback: isBanked ? feedback : nil))
            }
        })
        let singleReading = try #require(readings[single.account.key])
        try #require(singleReading.inlineWindow != nil)
        try #require((readings[multi.account.key]?.detailWindows.count ?? 0) > 1)
        try #require(readings[retained.account.key]?.showsSignedOutReading == true)
        try #require(readings[wrapped.account.key]?.wrapsNameLineMessage == true)
        try #require(readings[banked.account.key]?.resetFeedback == feedback)
        #expect(presentation(banked, resetFeedback: feedback).resetFeedback == nil)

        let spend = [DemoFixture.anthropicSpend, DemoFixture.openAISpend]
        let order: [ProviderID] = [.codex, .claude, .grok, .cursor]
        let slots = order.flatMap { provider in
            LedgerSectionView.slots(provider: provider, entries: byProvider[provider] ?? [], readings: readings,
                                    hasCapabilityRecovery: provider == .cursor)
        } + [LedgerSpendTable.slot(sourceCount: spend.count)]
        let plan = AccountColumnsPlanner.plan(
            items: slots.map(\.placeholderItem), cap: 200, generation: 0, previous: nil,
            allowsHorizontalExpansion: columnCount == 2, metrics: LedgerMetrics.columns
        )
        try #require(plan.columnCount == columnCount)
        let fragments = PopoverCardFragment.fragments(slots: slots, plan: plan)
        let metrics = LedgerMetrics.columnMetrics(for: plan.columnCount)
        let candidates = PopoverSummaryRecipe.Candidate.readings(
            key: single.account.key, title: single.account.compactAccountName, row: singleReading.recipe
        )
        let summary = PopoverSummaryRecipe(slots: [.tightest, .nextReset], candidates: candidates, spend: spend, now: now)
        let cardsTop = LedgerMetrics.summaryHeight + LedgerMetrics.summaryToCards
        let width = metrics.gridWidth(columns: plan.columnCount)
        var frames: [String: CGRect] = [:]
        let stack = VStack(spacing: LedgerMetrics.summaryToCards) {
            LedgerSummaryStrip(recipe: summary, period: .currentMonth, mode: .remaining, now: now,
                               onAccount: { _ in }, onSpend: {})
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("ledger")) } action: { frames["summary"] = $0 }
            PopoverColumnsLayout(columnCount: plan.columnCount, metrics: metrics, fixedFragments: fragments) {
                ForEach(fragments) { fragment in
                    Group {
                        if let provider = fragment.providerID {
                            LedgerSectionView(provider: provider, name: provider.displayName,
                                              entries: byProvider[provider] ?? [], fragment: fragment.accountRange,
                                              capability: provider == .cursor && fragment.isFirstFragment ? capability : nil,
                                              percentageMode: .remaining, now: now, paceTolerance: .default,
                                              readings: readings, width: metrics.columnWidth)
                        } else {
                            LedgerSpendTable(snapshots: spend, period: "Current month", onOpenSettings: {})
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("ledger")) } action: { frames[fragment.id] = $0 }
                }
            }
        }
        .frame(width: width)
        .coordinateSpace(name: "ledger")
        let host = NSHostingView(rootView: stack)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()

        check(try #require(frames["summary"]), against: CGRect(x: 0, y: 0, width: width, height: LedgerMetrics.summaryHeight),
              label: "summary")
        for fragment in fragments {
            let frame = try #require(frames[fragment.id])
            let bounds = try #require(fragment.fixedBounds)
            check(frame, against: CGRect(x: metrics.columnX(fragment.column), y: cardsTop + bounds.lowerBound,
                                         width: metrics.columnWidth, height: bounds.upperBound - bounds.lowerBound),
                  label: fragment.id)
            if fragment.providerID == .grok {
                // The no-reading fixture wraps to two lines. Check the space available inside
                // the card too, because identical outer frames can conceal an overflowing status.
                #expect(frame.height - PDS.Metrics.cardHeader - LedgerMetrics.sectionBottom >= 22)
            }
        }
    }

    private func entry(_ snapshot: UsageSnapshot, label: String? = nil) -> ProviderAccountEntry {
        let provider = snapshot.providerID
        let account = label.map { ProviderAccount(id: AccountID($0.lowercased()), providerID: provider, label: $0) }
            ?? .builtIn(for: provider)
        return ProviderAccountEntry(account: account, snapshot: snapshot, kind: .engine, lastReadAt: nil)
    }

    private func presentation(
        _ entry: ProviderAccountEntry, resetStatus: UsageStore.ManualResetStatus? = nil, resetFeedback: String? = nil
    ) -> LedgerAccountPresentation {
        let recipe = LedgerSectionView.recipe(for: entry, percentageMode: .remaining, now: now, paceTolerance: .default)
        let recovery = LedgerAccountRow.recovery(for: entry, health: recipe.health, capabilityMessage: nil)
        return LedgerAccountPresentation(recipe: recipe, recovery: recovery,
                                         resetStatus: resetStatus, resetFeedback: resetFeedback)
    }

    private func check(_ actual: CGRect, against expected: CGRect, label: String) {
        for (edge, measured, planned) in [("left", actual.minX, expected.minX), ("top", actual.minY, expected.minY),
                                          ("right", actual.maxX, expected.maxX), ("bottom", actual.maxY, expected.maxY)] {
            #expect(abs(measured - planned) <= 0.5, "\(label) \(edge) edge was \(measured), planned \(planned)")
        }
    }
}
