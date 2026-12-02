import AppKit
import SwiftUI
import Testing
@testable import Pacemark
@testable import PacemarkCore

@MainActor
@Suite(.sharedAppState, .serialized)
struct LedgerHostedGeometryTests {
    private let now = DemoFixture.now

    @Test func overflowMenuFitsTheLedgerRowBudget() {
        let menu = PDSOverflowMenu("Account actions") { Button("Check Now") {} }
            .environment(\.insidePDSCard, true)
        let size = NSHostingView(rootView: menu).fittingSize
        #expect(size.width == PDS.Metrics.compactGlyphTarget)
        #expect(size.height == PDS.Metrics.compactGlyphTarget)
    }

    @Test func zeroColumnsUseTheSingleColumnWidth() {
        #expect(LedgerMetrics.columnWidth(for: 0) == LedgerMetrics.columnWidth(for: 1))
    }

    @Test func signInFixtureStatusFitsEveryProvider() async throws {
        let fixture = DemoFixture.multiFixture(for: .signIn)
        for (account, provider) in zip(fixture.accounts, fixture.providers) {
            let entry = ProviderAccountEntry(account: account, snapshot: await provider.fetchSnapshot(),
                                             kind: .engine, lastReadAt: nil)
            let reading = presentation(entry)
            var frames: [LedgerFramePart: CGRect] = [:]
            let section = LedgerSectionView(provider: account.providerID, name: account.providerID.displayName,
                                            entries: [entry], fragment: nil, capability: nil, percentageMode: .remaining,
                                            now: now, paceTolerance: .default, readings: [account.key: reading])
                .frame(width: LedgerMetrics.columnWidth(for: 1))
                .environment(\.ledgerFrameProbe, LedgerFrameProbe { _, part, frame in frames[part] = frame })
            let host = NSHostingView(rootView: section)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()

            try #require(reading.wrapsNameLineMessage, "\(account.providerID) fixture should allow a wrapped status")
            try checkAccount(frames, reading: reading, key: account.key)
        }
    }

    @Test(arguments: [nil, .claude, .cursor] as [ProviderID?])
    func renderedCardsMatchThePlan(splitProvider: ProviderID?) throws {
        let single = entry(DemoFixture.codexSnapshot)
        let longName = "An account with a long name for the operations team"
        let multi = entry(DemoFixture.claudeSnapshot.withAccountEmail(nil), label: longName)
        let retained = entry(DemoFixture.claudeSnapshot.markedStale(.providerSetup(.claudeLoginRequired)), label: "Retained")
        let wrapped = entry(.stale(for: .grok, reason: .providerSetup(.grokAuthAbsent)))
        let waiting = entry(.pending(for: .cursor))
        let blocked = entry(.pending(for: .cursor), label: "Blocked")
        let singleChip = entry(.pending(for: .opencode))
        let hidden = entry(DemoFixture.claudeSnapshot, label: "Hidden limits")
        let credits = UsageSnapshot(
            providerID: .codex, windows: single.snapshot.windows, planLabel: nil,
            accountEmail: "operations-with-a-long-account-name@billing.example.com",
            bankedResets: 4, capturedAt: now, freshness: .live
        )
        let banked = entry(credits, label: "Banked")
        let remembered = entry(credits, label: "Remembered", kind: .remembered)
        let capability = try #require(capabilityRecoveryPresentation(
            state: .confirmedAbsent, hasActiveSetupSession: false
        ))
        let byProvider: [ProviderID: [ProviderAccountEntry]] = [
            .codex: [single, banked, remembered], .claude: [multi, retained, hidden],
            .grok: [wrapped], .cursor: [waiting, blocked], .opencode: [singleChip],
        ]
        let feedback = "Couldn’t use the reset. Try again."
        let resetStatus = UsageStore.ManualResetStatus.available(.init(account: banked.account.key, generation: 0))
        let activeSetup = LedgerAccountRow.Recovery(message: "Waiting for sign-in…", waitingStart: now,
                                                    canOpenTerminal: true, canStop: true)
        let overrides: [AccountKey: LedgerAccountPresentation] = [
            banked.account.key: presentation(banked, resetStatus: resetStatus, resetFeedback: feedback),
            waiting.account.key: presentation(waiting, recovery: activeSetup),
            blocked.account.key: presentation(blocked, recovery: .init(message: "Finish setup", canContinue: true)),
            hidden.account.key: presentation(hidden, hidden: Set(hidden.snapshot.windows.map(\.kind.persistentID)),
                                             recovery: activeSetup),
            singleChip.account.key: presentation(singleChip, recovery: .init(message: "Update needed", chips: [.tryAgain])),
        ]
        let entries = byProvider.values.flatMap { $0 }
        let readings = Dictionary(uniqueKeysWithValues: entries.map { entry in
            (entry.account.key, overrides[entry.account.key] ?? presentation(entry))
        })
        let singleReading = try #require(readings[single.account.key])
        try #require(singleReading.inlineWindow != nil)
        try #require((readings[multi.account.key]?.detailWindows.count ?? 0) > 1)
        try #require(readings[retained.account.key]?.showsSignedOutReading == true)
        try #require(readings[wrapped.account.key]?.wrapsNameLineMessage == true)
        try #require(readings[banked.account.key]?.resetFeedback == feedback)
        try #require(readings[remembered.account.key]?.health == .remembered)
        try #require(readings[hidden.account.key]?.hidesAllWindows == true)
        try #require(LedgerSectionView.identity(for: multi, usesEmailAsName: true).title == longName)
        try #require(LedgerSectionView.identity(for: banked, usesEmailAsName: true).isEmailTitle)
        #expect(presentation(banked, resetFeedback: feedback).resetFeedback == nil)

        let spend = [DemoFixture.anthropicSpendKeyRejected, DemoFixture.openAISpend]
        let order: [ProviderID] = [.codex, .claude, .grok, .cursor, .opencode]
        let slots = order.flatMap { provider in
            LedgerSectionView.slots(provider: provider, entries: byProvider[provider] ?? [], readings: readings,
                                    hasCapabilityRecovery: provider == .cursor)
        } + [LedgerSpendTable.slot(sourceCount: spend.count)]
        // Use a held split so both a quota card and a capability card are exercised in two pieces.
        let splitIndex = try splitProvider.map { provider in
            try #require(slots.firstIndex { $0.providerID == provider }) + 1
        }
        let plan = AccountColumnsPlan(columnCount: splitIndex == nil ? 1 : 2,
                                      splitIndex: splitIndex ?? slots.count, itemIDs: slots.map(\.id), generation: 0)
        let fragments = PopoverCardFragment.fragments(slots: slots, plan: plan)
        if let splitProvider {
            let pieces = fragments.filter { $0.providerID == splitProvider }
            #expect(pieces.map(\.column) == [0, 1])
            #expect(pieces.map(\.isFirstFragment) == [true, false])
        }
        let metrics = LedgerMetrics.columnMetrics(for: plan.columnCount)
        let candidates = PopoverSummaryRecipe.Candidate.readings(
            key: single.account.key, title: single.account.compactAccountName, row: singleReading.recipe
        )
        let summary = PopoverSummaryRecipe(slots: [.tightest, .nextReset], candidates: candidates, spend: spend, now: now)
        let cardsTop = LedgerMetrics.summaryHeight + LedgerMetrics.summaryToCards
        let width = metrics.gridWidth(columns: plan.columnCount)
        var frames: [String: CGRect] = [:]
        var rowFrames: [String: [LedgerFramePart: CGRect]] = [:]
        let actions = LedgerAccountActions(retry: { _ in }, canMakeMain: { _ in false }, makeMain: { _ in }, settings: {})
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
                                              usesEmailAsName: true, actions: actions, readings: readings, width: metrics.columnWidth)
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
        .environment(\.ledgerFrameProbe, LedgerFrameProbe { row, part, frame in rowFrames[row, default: [:]][part] = frame })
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
        }
        for entry in entries {
            let key = entry.account.key
            let reading = try #require(readings[key])
            try checkAccount(try #require(rowFrames[key.description]), reading: reading, key: key)
        }
        let wrappedStatus = try #require(rowFrames[wrapped.account.key.description]?[.status])
        #expect(abs(wrappedStatus.height - LedgerMetrics.wrappedStatusHeight) <= 0.5)
        let stopWaiting = try #require(rowFrames[waiting.account.key.description]?[.stopWaiting])
        #expect(stopWaiting.size == CGSize(width: PDS.Metrics.compactGlyphTarget, height: PDS.Metrics.compactGlyphTarget))
        let bankedParts = try #require(rowFrames[banked.account.key.description])
        try checkParts([.resetButton], in: .nameLine, frames: bankedParts, label: "interactive reset")
        let rememberedParts = try #require(rowFrames[remembered.account.key.description])
        try checkParts([.bankedChip], in: .nameLine, frames: rememberedParts, label: "remembered reset count")
        #expect(rememberedParts[.resetButton] == nil)
        let capabilityParts = try #require(rowFrames["capability:cursor"])
        let capabilityChildren: [LedgerFramePart] = [.capabilityStatus, .capabilityAction]
            + (capability.recovery.secondaryAction == nil ? [] : [.capabilitySecondary])
        try checkParts(capabilityChildren, in: .capabilityLine, frames: capabilityParts, label: "capability")
        try checkParts([.spendAction], in: .spendLine, frames: try #require(rowFrames["spend:claude"]), label: "API spend")
    }

    private func entry(_ snapshot: UsageSnapshot, label: String? = nil, kind: DisplayAccountKind = .engine) -> ProviderAccountEntry {
        let provider = snapshot.providerID
        let account = label.map { ProviderAccount(id: AccountID($0.lowercased()), providerID: provider, label: $0) }
            ?? .builtIn(for: provider)
        return ProviderAccountEntry(account: account, snapshot: snapshot, kind: kind, lastReadAt: snapshot.capturedAt)
    }

    private func presentation(
        _ entry: ProviderAccountEntry, hidden: Set<String> = [], recovery: LedgerAccountRow.Recovery? = nil,
        resetStatus: UsageStore.ManualResetStatus? = nil, resetFeedback: String? = nil
    ) -> LedgerAccountPresentation {
        let recipe = LedgerSectionView.recipe(for: entry, percentageMode: .remaining, now: now, paceTolerance: .default)
        let recovery = recovery ?? LedgerAccountRow.recovery(for: entry, health: recipe.health, capabilityMessage: nil)
        return LedgerAccountPresentation(recipe: recipe, hidden: hidden, recovery: recovery,
                                         resetStatus: resetStatus, resetFeedback: resetFeedback)
    }

    private func checkAccount(_ frames: [LedgerFramePart: CGRect], reading: LedgerAccountPresentation, key: AccountKey) throws {
        let nameParts: [LedgerFramePart] = [.name] + (reading.hidesAllWindows ? [.hiddenStatus] : [])
            + [.badge, .plan, .bankedChip].filter { frames[$0] != nil }
        try checkParts(nameParts, in: .nameLine, frames: frames, label: key.description)
        if reading.message != nil {
            let recovery = reading.recovery
            var parts: [LedgerFramePart] = [.status]
            if !recovery.chips.isEmpty { parts.append(.recoveryChip) }
            if recovery.chips.count > 1 { parts.append(.overflow) }
            if recovery.canContinue { parts.append(.continueSetup) }
            if recovery.canOpenTerminal { parts.append(.showTerminal) }
            if recovery.canStop { parts.append(.stopWaiting) }
            try checkParts(parts, in: reading.helpLineMessage == nil ? .nameLine : .helpLine, frames: frames, label: key.description)
        }
        if reading.resetFeedback != nil {
            try checkParts([.resetFeedback], in: .resetLine, frames: frames, label: key.description)
        }
    }

    private func checkParts(
        _ children: [LedgerFramePart], in parent: LedgerFramePart, frames: [LedgerFramePart: CGRect], label: String
    ) throws {
        let bounds = try #require(frames[parent], "\(label) is missing \(parent.rawValue)")
        for child in children {
            let frame = try #require(frames[child], "\(label) is missing \(child.rawValue)")
            #expect(!frame.isEmpty, "\(label) \(child.rawValue) has no rendered area")
            #expect(bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame),
                    "\(label) \(child.rawValue) \(frame) exceeds \(parent.rawValue) \(bounds)")
        }
    }

    private func check(_ actual: CGRect, against expected: CGRect, label: String) {
        for (edge, measured, planned) in [("left", actual.minX, expected.minX), ("top", actual.minY, expected.minY),
                                          ("right", actual.maxX, expected.maxX), ("bottom", actual.maxY, expected.maxY)] {
            #expect(abs(measured - planned) <= 0.5, "\(label) \(edge) edge was \(measured), planned \(planned)")
        }
    }
}
