import AppKit
import Foundation
import PacemarkCore
import SwiftUI
import Testing
@testable import Pacemark

/// U5 (popover account layout plan): the popover flows accounts into a second column only past
/// the cards-height cap (R4), pins exactly one or two card widths (R7), keeps its plan while
/// heights change (R6), and splits a provider card so that only the first piece carries a
/// capability header (R9, KTD6).
@MainActor
@Suite(.sharedAppState, .serialized)
struct PopoverColumnsSizingTests {
    // MARK: Plan model

    private func slots(_ provider: ProviderID, _ count: Int) -> [PopoverColumnSlot] {
        (0..<count).map { PopoverColumnSlot(id: "\(provider.raw)/\($0)", providerID: provider) }
    }

    private func measure(_ model: PopoverPlanModel, _ slots: [PopoverColumnSlot], height: CGFloat) async {
        for slot in slots { model.record(slot.isSpend ? 40 : height, for: slot.id) }
        await afterLayout()
    }

    /// Heights arrive during layout, so the replan they complete runs on the next main turn.
    private func afterLayout() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    // P17
    @Test func ledgerGeometrySnapshot() {
        // Expected points are fixed here on purpose. Update this table with an approved geometry change.
        let metrics = LedgerMetrics.columns
        let snapshot: [(dimension: String, actual: CGFloat, expected: CGFloat)] = [
            ("Provider card gap", CGFloat(metrics.cardGap), 6),
            ("API Spend gap", CGFloat(metrics.gap(beforeSpend: true)), 8),
            ("Gap between columns", CGFloat(metrics.columnX(1) - metrics.columnWidth), 8),
            ("Popover top and side insets", LedgerMetrics.margin, 8),
            ("One-column popover width", LedgerMetrics.width(for: 1), 384),
            ("One-column card width", LedgerMetrics.columnWidth(for: 1), 368),
            ("Two-column popover width", LedgerMetrics.width(for: 2), 750),
            ("Two-column card width", LedgerMetrics.columnWidth(for: 2), 363),
            ("Summary to provider cards", LedgerMetrics.summaryToCards, 8),
            ("Header to first account", LedgerMetrics.headerToFirstAccount, 0),
            ("Account group gap", CGFloat(metrics.accountGap), 8),
            ("Detail row to detail row", LedgerMetrics.detailGap, 0),
            ("Optical card inset", PDS.Metrics.cardHorizontalInset, 12),
            ("Footer top and bottom plate clearance", LedgerMetrics.footerClearance, 8),
            ("Footer content height", LedgerMetrics.footerContentHeight, 24),
            ("Row height", LedgerMetrics.rowHeight, 28),
            ("Account name line", LedgerMetrics.accountContentHeight, 20),
            ("Row gap", LedgerMetrics.rowGap, 8),
            ("Banked chip to pace gap", LedgerMetrics.bankedChipPaceGap, 12),
            ("Summary strip height on a 2x display", (LedgerMetrics.summaryHeight * 2).rounded() / 2, 91),
        ]
        for (dimension, actual, expected) in snapshot {
            #expect(actual == expected, "\(dimension): expected \(expected) pt, got \(actual) pt")
        }
    }

    // P11
    @Test func differentBankedChipWidthsShareTheSameGapToTheMeter() throws {
        let first = LedgerBankedColumnLayout.Identity(title: "100", plan: "Pro Lite", bankedChipWidth: 30, showsStatus: false)
        let second = LedgerBankedColumnLayout.Identity(title: "200", plan: "Pro", bankedChipWidth: 36, showsStatus: false)
        let withoutChip = LedgerBankedColumnLayout.Identity(title: "Customer Ops", plan: "Pro", bankedChipWidth: nil, showsStatus: false)
        let layout = LedgerBankedColumnLayout(identities: [first, second, withoutChip], paceLeading: 156, hasBankedChips: true)
        #expect(layout.presentations.map(\.showsPlan) == [true, true, true])
        let column = try #require(layout.column)
        for width in [CGFloat(30), 36] {
            let chipEnd = column.identityWidth(chipWidth: width) + LedgerMetrics.rowGap + width
            #expect(156 - chipEnd == 12)
        }
    }

    @Test func chipsStartAtTheWidestChipBearingName() throws {
        let narrow = LedgerBankedColumnLayout.Identity(title: "100", plan: nil, bankedChipWidth: 30,
                                                       showsStatus: false, badge: .stale)
        let wide = LedgerBankedColumnLayout.Identity(title: "200", plan: "Pro", bankedChipWidth: 30,
                                                     showsStatus: false, badge: .stale)
        let plain = LedgerBankedColumnLayout.Identity(title: "Customer Operations", plan: nil, bankedChipWidth: nil,
                                                      showsStatus: false)
        let layout = LedgerBankedColumnLayout(identities: [narrow, wide, plain], paceLeading: 156, hasBankedChips: true)
        #expect(layout.presentations.map(\.nameColumnWidth) == [wide.nameWidth, wide.nameWidth, nil])
    }

    /// A name too long to sit whole beside its chips truncates and keeps its badge; it must not
    /// set the chip edge, or every row would fall back and "100" and "200" would drift apart.
    @Test func aTruncatedNameDoesNotStopTheOtherRowsAligning() {
        let first = LedgerBankedColumnLayout.Identity(title: "100", plan: nil, bankedChipWidth: nil,
                                                      showsStatus: false, badge: .stale)
        let second = LedgerBankedColumnLayout.Identity(title: "200", plan: nil, bankedChipWidth: nil,
                                                       showsStatus: false, badge: .stale)
        let long = LedgerBankedColumnLayout.Identity(title: "platform-operations@example.com", plan: nil,
                                                     bankedChipWidth: nil, showsStatus: false, badge: .stale)
        let layout = LedgerBankedColumnLayout(identities: [first, second, long], paceLeading: 156, hasBankedChips: false)
        let column = max(first.nameWidth, second.nameWidth)
        #expect(long.nameWidth + LedgerIdentityBadge.stale.widthWithGap > 156 - LedgerMetrics.rowGap)
        #expect(layout.presentations.map(\.nameColumnWidth) == [column, column, nil])
        #expect(layout.presentations.map(\.badge) == [.stale, .stale, .stale])
    }

    /// Which chips show is decided at the established fitting width; moving chips that already
    /// show is checked against the width the row draws, which can be a few points wider.
    @Test(arguments: [4, -1] as [CGFloat])
    func admittedChipsMoveWhenTheyFitTheDrawnWidth(spare: CGFloat) {
        let short = LedgerBankedColumnLayout.Identity(title: "QA", plan: "Pro", bankedChipWidth: nil,
                                                      showsStatus: false, badge: .stale)
        let wide = LedgerBankedColumnLayout.Identity(title: "Customer Ops", plan: nil, bankedChipWidth: nil,
                                                     showsStatus: false, badge: .stale)
        let shortChips = LedgerIdentityBadge.stale.widthWithGap + LedgerBankedColumnLayout.Presentation.planWidth(for: "Pro")
        let aligned = wide.nameWidth + shortChips + LedgerMetrics.rowGap
        let layout = LedgerBankedColumnLayout(identities: [short, wide], paceLeading: aligned + spare,
                                              fittingPaceLeading: aligned - 4, hasBankedChips: false)
        #expect(layout.presentations.map(\.showsPlan) == [true, false])
        #expect(layout.presentations.map(\.nameColumnWidth) == [spare >= 0 ? wide.nameWidth : nil, wide.nameWidth])
    }

    @Test func bankedColumnDropsThePlanBeforeTruncatingAFullName() throws {
        let long = LedgerBankedColumnLayout.Identity(title: "platform-operations@example.com", plan: "Pro Lite",
                                                     bankedChipWidth: 36, showsStatus: false)
        let short = LedgerBankedColumnLayout.Identity(title: "QA", plan: "Pro Lite", bankedChipWidth: 30, showsStatus: false)
        let layout = LedgerBankedColumnLayout(identities: [long, short], paceLeading: 156, hasBankedChips: true)
        #expect(layout.presentations.map(\.showsPlan) == [false, true])
        let column = try #require(layout.column)
        #expect(long.nameWidth > column.identityWidth(chipWidth: 36))
    }

    @Test func staleIsBudgetedBeforeTheBankedIdentityPlan() throws {
        let badge = try #require(LedgerIdentityBadge.resolve(showsStale: true, connected: true))
        let identity = LedgerBankedColumnLayout.Identity(title: "100", plan: "Pro Lite", bankedChipWidth: 30,
                                                         showsStatus: false, badge: badge)
        let layout = LedgerBankedColumnLayout(identities: [identity], paceLeading: 156, hasBankedChips: true)
        let column = try #require(layout.column)
        #expect(layout.presentations.map(\.badge) == [.stale])
        #expect(layout.presentations.map(\.showsPlan) == [false])
        #expect(column.identityWidth(chipWidth: 30) >= identity.nameWidth + badge.widthWithGap)
    }

    @Test(arguments: ["100", "QA"])
    func connectedWithoutCheckmarkLeavesRoomForTheFullNameAndBankedChip(title: String) throws {
        let chipWidth = LedgerSectionView.bankedWidth(4)
        let identity = LedgerBankedColumnLayout.Identity(title: title, plan: "Pro Lite", bankedChipWidth: chipWidth,
                                                         showsStatus: false, badge: .connected)
        let cardWidth = LedgerMetrics.columnWidth(for: 2)
        let readingInset = 2 * PDS.Metrics.cardHorizontalInset + LedgerMetrics.readingWidth
        let paceLeading = cardWidth - readingInset
        let card = LedgerBankedColumnLayout(identities: [identity], paceLeading: paceLeading,
                                            fittingPaceLeading: LedgerMetrics.fittingWidth(for: cardWidth) - readingInset,
                                            hasBankedChips: true)
        #expect(card.presentations.map(\.badge) == [title == "100" ? .connectedTextOnly : .connected])
        // One point short of the checkmark, the badge drops to text.
        let justTooNarrow = identity.nameWidth + LedgerIdentityBadge.connected.widthWithGap - 1
            + chipWidth + LedgerMetrics.rowGap + LedgerMetrics.bankedChipPaceGap
        let layout = LedgerBankedColumnLayout(identities: [identity], paceLeading: justTooNarrow,
                                              hasBankedChips: true)
        let column = try #require(layout.column)
        #expect(layout.presentations.map(\.badge) == [.connectedTextOnly])
        #expect(layout.presentations.map(\.showsPlan) == [false])
        let availableWidth = column.identityWidth(chipWidth: chipWidth)
        #expect(availableWidth >= identity.nameWidth + LedgerIdentityBadge.connectedTextOnly.widthWithGap)
        #expect(availableWidth < identity.nameWidth + LedgerIdentityBadge.connected.widthWithGap)
    }

    @Test func connectedKeepsTheCheckmarkWhenTheFullNameFits() {
        let identity = LedgerBankedColumnLayout.Identity(title: "QA", plan: nil, bankedChipWidth: nil,
                                                         showsStatus: false, badge: .connected)
        let layout = LedgerBankedColumnLayout(identities: [identity], paceLeading: 155, hasBankedChips: false)
        #expect(layout.presentations.map(\.badge) == [.connected])
    }

    @Test func emailTruncationFollowsTheVisibleConnectedBadge() {
        let title = "platform-operations@example.com"
        let fit = LedgerBankedColumnLayout.Presentation.self
        let minimum = fit.nameWidth(for: "plat…") + LedgerIdentityBadge.connectedTextOnly.widthWithGap
        let yielded = fit.init(title: title, plan: nil, badge: .connected, available: minimum - 1)
        let compact = fit.init(title: title, plan: nil, badge: .connected,
                               available: fit.nameWidth(for: title) + LedgerIdentityBadge.connectedTextOnly.widthWithGap)
        let full = fit.init(title: title, plan: nil, badge: .connected,
                            available: fit.nameWidth(for: title) + LedgerIdentityBadge.connected.widthWithGap)
        let stale = fit.init(title: title, plan: nil, badge: .stale, available: minimum)

        #expect(yielded.badge == nil)
        #expect(yielded.truncationMode(isEmailTitle: true, hasBankedChip: false) == .middle)
        #expect(compact.badge == .connectedTextOnly)
        #expect(compact.truncationMode(isEmailTitle: true, hasBankedChip: false) == .tail)
        #expect(full.badge == .connected)
        #expect(full.truncationMode(isEmailTitle: true, hasBankedChip: false) == .tail)
        #expect(stale.truncationMode(isEmailTitle: true, hasBankedChip: false) == .middle)
        #expect(yielded.truncationMode(isEmailTitle: true, hasBankedChip: true) == .tail)
        #expect(yielded.truncationMode(isEmailTitle: false, hasBankedChip: false) == .tail)
    }

    @Test func connectedYieldsToTheWholeNameOnAStatusRow() {
        let identity = LedgerBankedColumnLayout.Identity(title: "Build", plan: "Pro Lite", bankedChipWidth: nil,
                                                         showsStatus: true, badge: .connected)
        let layout = LedgerBankedColumnLayout(identities: [identity], paceLeading: 155, hasBankedChips: false)
        let available = LedgerMetrics.statusIdentityWidth
        #expect(identity.nameWidth <= available)
        #expect(identity.nameWidth + LedgerIdentityBadge.connectedTextOnly.widthWithGap > available)
        #expect(layout.presentations.map(\.badge) == [nil])
        // From the mark's leading edge the short name still has room for its plan.
        #expect(identity.nameWidth + (identity.planWidth ?? 0) <= available)
        #expect(layout.presentations.map(\.showsPlan) == [true])
    }

    @Test func connectedYieldsToTheWholeNameAndTheCappedBankedChip() throws {
        let chipWidth = LedgerSectionView.bankedWidth(100)
        let identity = LedgerBankedColumnLayout.Identity(title: "Release", plan: "Pro Lite", bankedChipWidth: chipWidth,
                                                         showsStatus: false, badge: .connected)
        let paceLeading = LedgerMetrics.columnWidth(for: 2) - 2 * PDS.Space.m - LedgerMetrics.readingWidth
        let layout = LedgerBankedColumnLayout(identities: [identity], paceLeading: paceLeading, hasBankedChips: true)
        let available = try #require(layout.column).identityWidth(chipWidth: chipWidth)
        #expect(LedgerSectionView.bankedLabel(100) == "99+")
        #expect(identity.nameWidth <= available)
        #expect(identity.nameWidth + LedgerIdentityBadge.connectedTextOnly.widthWithGap > available)
        #expect(layout.presentations.map(\.badge) == [nil])
        #expect(layout.presentations.map(\.showsPlan) == [false])
    }

    @Test func textOnlyConnectedYieldsBeforeEllipsizingTheName() {
        let identity = LedgerBankedColumnLayout.Identity(title: "Long display name", plan: "Pro",
                                                         bankedChipWidth: nil, showsStatus: false, badge: .connected)
        let budget = identity.nameWidth + LedgerIdentityBadge.connectedTextOnly.widthWithGap
        let fits = LedgerBankedColumnLayout(identities: [identity], paceLeading: budget + LedgerMetrics.rowGap,
                                             hasBankedChips: false)
        let tooTight = LedgerBankedColumnLayout(identities: [identity], paceLeading: budget + LedgerMetrics.rowGap - 1,
                                                 hasBankedChips: false)
        #expect(fits.presentations.map(\.badge) == [.connectedTextOnly])
        #expect(fits.presentations.map(\.showsPlan) == [false])
        #expect(tooTight.presentations.map(\.badge) == [nil])
    }

    @Test func rememberedRowsShareTheStatusEdgeWhileRowsWithoutCreditsKeepTheirPlan() throws {
        let credit = LedgerBankedColumnLayout.Identity(title: "Work", plan: "Pro", bankedChipWidth: 37,
                                                        showsStatus: true, alignsRememberedStatus: true)
        let noCredit = LedgerBankedColumnLayout.Identity(title: "Customer Ops", plan: "Plus", bankedChipWidth: nil,
                                                          showsStatus: true, alignsRememberedStatus: true)
        let layout = LedgerBankedColumnLayout(identities: [credit, noCredit], paceLeading: 156, hasBankedChips: true)
        let column = try #require(layout.column)
        let noCreditWidth = try #require(noCredit.planWidth) + noCredit.nameWidth
        #expect(layout.presentations.map(\.showsPlan) == [true, true])
        #expect(noCreditWidth > column.identityWidth(chipWidth: 37))
        #expect(noCreditWidth <= column.rememberedIdentityWidth)
    }

    @Test func everyProviderUsesTheVisibleQuotaCountForItsAccountLayout() async throws {
        let now = DemoFixture.now
        let providers = DemoFixture.multiFixture(for: .sixProviders).providers
        #expect(Set(providers.map(\.id)) == Set(DemoFixture.registeredProviderOrder))
        for provider in providers {
            let snapshot = await provider.fetchSnapshot()
            for freshness: Freshness in [.live, .stale(.needsReauth("Sign in again"))] {
                let snapshot = UsageSnapshot(providerID: provider.id, windows: snapshot.windows,
                                             planLabel: snapshot.planLabel, capturedAt: now, freshness: freshness)
                let recipe = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now)
                let windowIDs = recipe.windows.map(\.value.window.kind.persistentID)
                try #require(!windowIDs.isEmpty, "Missing demo quotas for \(provider.id)")
                for recoveryMessage in [nil, "Continue setup"] as [String?] {
                    for visibleCount in 0...windowIDs.count {
                        let reading = LedgerAccountPresentation(recipe: recipe, hidden: Set(windowIDs.dropFirst(visibleCount)),
                                                                recovery: .init(message: recoveryMessage))
                        let context = "\(provider.id) with \(visibleCount) visible: \(freshness), \(recoveryMessage ?? "no recovery")"
                        let hasRetainedReading = freshness != .live && visibleCount > 0
                        let signInMessage = hasRetainedReading ? "Signed out · showing last reading" : "Sign in again"
                        let message = recoveryMessage ?? (freshness == .live ? nil : signInMessage)
                        let showsHelpLine = visibleCount <= 1 || hasRetainedReading
                        #expect(reading.shownWindows.map(\.value.window.kind.persistentID) == Array(windowIDs.prefix(visibleCount)), Comment(rawValue: context))
                        #expect((reading.inlineWindow != nil) == (visibleCount == 1), Comment(rawValue: context))
                        #expect(reading.detailWindows.count == (visibleCount > 1 ? visibleCount : 0), Comment(rawValue: context))
                        #expect(reading.groupsLimits == (visibleCount > 1), Comment(rawValue: context))
                        #expect(reading.helpLineMessage == (showsHelpLine ? message : nil), Comment(rawValue: context))
                        #expect(reading.nameLineMessage == (showsHelpLine ? nil : message), Comment(rawValue: context))
                        let hiddenCopy = windowIDs.count == 1 ? "Limit hidden" : "Limits hidden"
                        #expect(reading.hiddenWindowsMessage == (visibleCount == 0 ? hiddenCopy : nil), Comment(rawValue: context))
                    }
                }
            }
        }
        #expect(LedgerMetrics.limitLabelInset >= LedgerMetrics.limitRuleGlyphCenter + LedgerMetrics.limitRuleWidth / 2 + PDS.Space.s)
    }

    @Test(arguments: [nil, 0, 4, 12, 100] as [Int?])
    func bankedColumnSizesToVisibleReadingsEvenWithoutAPlan(count: Int?) {
        let now = DemoFixture.now
        let snapshot = UsageSnapshot(providerID: .codex, windows: [
            UsageWindow(kind: .fiveHour, utilization: 20, resetsAt: now.addingTimeInterval(3600)),
            UsageWindow(kind: .weekly, utilization: 40, resetsAt: now.addingTimeInterval(86_400)),
        ], planLabel: nil, bankedResets: count, capturedAt: now, freshness: .live)
        let recipe = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now)
        let positive = count.flatMap { $0 > 0 ? $0 : nil }
        let remembered = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now,
                                         isRemembered: true, lastReadAt: now.addingTimeInterval(-120))
        #expect(remembered.message?.hasPrefix("Last read") == true)
        for reading in [recipe, remembered] {
            let presentation = LedgerAccountPresentation(recipe: reading)
            #expect(presentation.inlineWindow == nil)
            #expect(presentation.bankedCount == positive)
            #expect(presentation.detailWindows.count == 2)
        }
        #expect(LedgerSectionView.bankedLabel(100) == "99+")
    }

    @Test func ledgerQuotaRowGeometry() throws {
        let account = ProviderAccount.builtIn(for: .claude)
        let snapshot = DemoFixture.claudeSnapshot
        let entry = ProviderAccountEntry(account: account, snapshot: snapshot, kind: .engine, lastReadAt: nil)
        let recipe = LedgerSectionView.recipe(for: entry, percentageMode: .remaining,
                                              now: DemoFixture.now, paceTolerance: .default)
        let ids = recipe.windows.map(\.value.window.kind.persistentID)
        let cases: [(visible: Int, message: String?, height: Double, rule: ClosedRange<CGFloat>?)] = [
            (0, nil, 20, nil),
            (0, "Sign in again", 42, nil),
            (1, nil, 20, nil),
            (1, "Sign in again", 42, nil),
            (2, nil, 64, 24.5...59.5),
            (3, "Sign in again", 86, 24.5...81.5),
        ]
        for (visible, message, height, rule) in cases {
            let reading = LedgerAccountPresentation(recipe: recipe, hidden: Set(ids.dropFirst(visible)),
                                                    recovery: .init(message: message))
            let slot = try #require(LedgerSectionView.slots(provider: .claude, entries: [entry],
                                                            readings: [account.key: reading]).first)
            #expect(slot.fixedHeight == height)
            #expect(reading.limitRuleSpan == rule)
            if let span = reading.limitRuleSpan {
                let centers: [CGFloat] = [31, 53, 75]
                #expect(centers.filter(span.contains) == Array(centers.prefix(visible)))
            }
            #expect(reading.hasReading == (visible > 0))
        }
    }

    @Test func aSingleQuotaFitsItsNameLineInAMixedCardWithAHelpLine() throws {
        let now = DemoFixture.now
        let account = ProviderAccount(id: AccountID("studio"), providerID: .claude, label: "Studio")
        let main = ProviderAccountEntry(account: .builtIn(for: .claude), snapshot: DemoFixture.claudeSnapshot,
                                        kind: .engine, lastReadAt: nil)
        let entry = ProviderAccountEntry(account: account, snapshot: DemoFixture.claudeSnapshot,
                                         kind: .engine, lastReadAt: nil)
        let recipe = LedgerSectionView.recipe(for: entry, percentageMode: .remaining, now: now, paceTolerance: .default)
        let hidden = Set(recipe.windows.dropFirst().map(\.value.window.kind.persistentID))
        let inline = LedgerAccountPresentation(recipe: recipe, hidden: hidden, recovery: .init(message: "Sign in again"))
        let grouped = LedgerAccountPresentation(recipe: recipe)
        let readings = [account.key: inline, main.account.key: grouped]
        let section = LedgerSectionView(provider: .claude, name: "Claude", entries: [main, entry], fragment: nil,
                                        capability: nil, percentageMode: .remaining, now: now, paceTolerance: .default,
                                        readings: readings)
        let slots = LedgerSectionView.slots(provider: .claude, entries: [main, entry], readings: readings)
        #expect(slots.map(\.fixedHeight) == [86, 42])
        let width = CGFloat(LedgerMetrics.columns.columnWidth)
        let height = NSHostingView(rootView: section.frame(width: width)).fittingSize.height
        #expect(abs(height - (34 + 86 + 42 + 8 + 5)) <= 0.5)

        let row = LedgerAccountRow(entry: entry, identity: LedgerSectionView.identity(for: entry, usesEmailAsName: false),
                                   presentation: inline,
                                   identityFit: .init(title: "Studio", plan: nil, badge: nil, available: width),
                                   bankedColumn: nil, bankedCount: nil, percentageMode: .remaining, now: now,
                                   actions: nil, connected: .constant(false))
        let window = try #require(inline.inlineWindow)
        #expect(NSHostingView(rootView: row.inlineQuota(window)).fittingSize.height <= LedgerMetrics.accountContentHeight)
    }

    @Test func capabilityCardHeightMatchesTheFirstFragmentBudget() throws {
        let entry = ProviderAccountEntry(account: .builtIn(for: .claude), snapshot: .pending(for: .claude),
                                         kind: .engine, lastReadAt: nil)
        let capability = try #require(capabilityRecoveryPresentation(
            state: .confirmedAbsent, hasActiveSetupSession: false
        ))
        let section = LedgerSectionView(
            provider: .claude, name: "Claude", entries: [entry], fragment: nil,
            capability: capability, percentageMode: .remaining, now: DemoFixture.now, paceTolerance: .default
        )
        let slots = LedgerSectionView.slots(
            provider: .claude, entries: [entry], readings: [:], capability: capability
        )
        let width = LedgerMetrics.columns.columnWidth
        let rendered = NSHostingView(rootView: section.frame(width: width)).fittingSize
        let planned = AccountColumnsPlanner.singleColumnHeight(items: slots.map(\.placeholderItem),
                                                               metrics: LedgerMetrics.columns)
        #expect(abs(rendered.height - planned) <= 0.5, "Rendered \(rendered.height) pt, planned \(planned) pt")
    }

    // P17
    @Test func ledgerKeepsTheRenderedProviderAndSpendGaps() throws {
        let claude = ProviderAccountEntry(account: .builtIn(for: .claude), snapshot: .pending(for: .claude),
                                          kind: .engine, lastReadAt: nil)
        let grok = ProviderAccountEntry(account: .builtIn(for: .grok), snapshot: .pending(for: .grok),
                                        kind: .engine, lastReadAt: nil)
        let capability = try #require(capabilityRecoveryPresentation(
            state: .confirmedAbsent, hasActiveSetupSession: false
        ))
        let first = LedgerSectionView(
            provider: .claude, name: "Claude", entries: [claude], fragment: nil, capability: nil,
            percentageMode: .remaining, now: DemoFixture.now, paceTolerance: .default
        )
        let recovery = LedgerSectionView(
            provider: .grok, name: "Grok", entries: [grok], fragment: nil, capability: capability,
            percentageMode: .remaining, now: DemoFixture.now, paceTolerance: .default
        )
        let metrics = LedgerMetrics.columns
        let spend = LedgerSpendTable(snapshots: [DemoFixture.anthropicSpend], period: "Current month", onOpenSettings: {})
        let spendWithHelp = LedgerSpendTable(
            snapshots: [DemoFixture.anthropicSpendKeyRejected, DemoFixture.openAISpend],
            period: "Current month", onOpenSettings: {}
        )
        let spendWithHelpHeight = NSHostingView(rootView: spendWithHelp.frame(width: metrics.columnWidth)).fittingSize.height
        let spendWithHelpPlanned = AccountColumnsPlanner.singleColumnHeight(
            items: [LedgerSpendTable.slot(snapshots: spendWithHelp.snapshots).placeholderItem], metrics: metrics
        )
        #expect(abs(spendWithHelpHeight - spendWithHelpPlanned) <= 0.5,
                "Spend with help rendered \(spendWithHelpHeight) pt, planned \(spendWithHelpPlanned) pt")
        let slots = LedgerSectionView.slots(provider: .claude, entries: [claude], readings: [:])
            + LedgerSectionView.slots(provider: .grok, entries: [grok], readings: [:], capability: capability)
            + [LedgerSpendTable.slot(snapshots: spend.snapshots)]
        let plan = AccountColumnsPlanner.plan(items: slots.map(\.placeholderItem), cap: 640,
                                              generation: 0, previous: nil, metrics: metrics)
        let fragments = PopoverCardFragment.fragments(slots: slots, plan: plan)
        let bounds = fragments.compactMap(\.fixedBounds)
        try #require(bounds.count == 3)

        let firstHeight = NSHostingView(rootView: first.frame(width: metrics.columnWidth)).fittingSize.height
        let recoveryHeight = NSHostingView(rootView: recovery.frame(width: metrics.columnWidth)).fittingSize.height
        let spendHeight = NSHostingView(rootView: spend.frame(width: metrics.columnWidth)).fittingSize.height
        let providerGap = bounds[1].lowerBound - bounds[0].lowerBound - Double(firstHeight)
        let spendGap = bounds[2].lowerBound - bounds[1].lowerBound - Double(recoveryHeight)
        #expect(abs(providerGap - 6) <= 0.5, "Provider gap was \(providerGap) pt")
        #expect(abs(spendGap - 8) <= 0.5, "Gap from capability card to API Spend was \(spendGap) pt")

        let stack = PopoverColumnsLayout(columnCount: 1, metrics: metrics, fixedFragments: fragments) {
            first
            recovery
            spend
        }
        let rendered = NSHostingView(rootView: stack).fittingSize.height
        let expected = firstHeight + recoveryHeight + spendHeight + 6 + 8
        #expect(abs(rendered - expected) <= 0.5, "Stack height was \(rendered) pt, expected \(expected) pt")
    }

    @Test(arguments: [false, true])
    func onlyTheFirstAccountSlotBudgetsForTheCapabilityHeader(hasActiveSetup: Bool) throws {
        let entries = (1...3).map { index in
            ProviderAccountEntry(
                account: ProviderAccount(id: AccountID("account-\(index)"), providerID: .claude, label: "Account \(index)"),
                snapshot: .pending(for: .claude), kind: .engine, lastReadAt: nil
            )
        }
        let capability = try #require(capabilityRecoveryPresentation(state: .confirmedAbsent, hasActiveSetupSession: hasActiveSetup))
        let slots = LedgerSectionView.slots(provider: .claude, entries: entries, readings: [:], capability: capability)
        #expect(slots.map(\.fragmentHeader) == [
            hasActiveSetup ? 46 : 50, 34, 34,
        ])
        #expect(slots.allSatisfy { $0.fixedHeight == Double(LedgerMetrics.accountContentHeight) })
    }

    @Test func apiSpendSummaryLeavesTheAmountBlankWithoutComparableLivePeriodSpend() {
        let usd = DemoFixture.openAISpend
        let eur = APISpendSnapshot(providerID: .claude, displayName: "Anthropic API", amount: 10,
                                   currency: "EUR", periodLabel: usd.periodLabel, capturedAt: DemoFixture.now,
                                   freshness: .live)
        let pending = APISpendSnapshot.pending(providerID: .claude, displayName: "Anthropic API",
                                               periodLabel: usd.periodLabel)
        let balance = APISpendSnapshot(providerID: .grok, displayName: "xAI API", amount: 20,
                                       currency: "USD", periodLabel: usd.periodLabel, kind: .balance,
                                       capturedAt: DemoFixture.now, freshness: .live)
        #expect(LedgerSummaryTile.spendAmount([]) == nil)
        #expect(LedgerSummaryTile.spendAmount([pending, balance, usd.markedStale(.transient("Offline"))]) == nil)
        #expect(LedgerSummaryTile.spendAmount([usd, eur]) == nil)
        #expect(LedgerSummaryTile.spendAmount([usd, pending, balance]) ==
                APISpendPresentation.amountText(amount: usd.amount, currency: usd.currency))
    }

    @Test func hidingTheOnlyWindowKeepsTheAccountAndUsesSingularCopy() {
        let snapshot = DemoFixture.codexSnapshot
        let recipe = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: DemoFixture.now)
        let shown = LedgerAccountPresentation(recipe: recipe)
        #expect(shown.inlineWindow?.value.window.kind == .weekly)

        let hidden = LedgerAccountPresentation(recipe: recipe, hidden: ["weekly"])
        #expect(hidden.inlineWindow == nil)
        #expect(hidden.detailWindows.isEmpty)
        #expect(hidden.hiddenWindowsMessage == "Limit hidden")
    }

    @Test func hidingWindowsWhileClosedReplansWithTheSameAccountIDs() {
        let model = PopoverPlanModel(cap: 640)
        model.setLayout(.ledger)
        let full = (0..<8).map {
            PopoverColumnSlot(id: "ledger:claude/\($0)", providerID: .claude, fixedHeight: 86)
        }
        model.update(slots: full)
        #expect(model.plan?.columnCount == 2)
        model.popoverDidClose()

        let shortened = full.map { slot in
            var slot = slot
            slot.fixedHeight = 42
            slot.hiddenWindowIDs = ["weekly", "other:Weekly (Fable)"]
            return slot
        }
        #expect(model.drawnPlan(for: shortened).columnCount == 1)
        model.update(slots: shortened)
        #expect(model.plan?.columnCount == 1)
        #expect(model.plan?.itemIDs == full.map(\.id))
    }

    @Test func thePlanWaitsForEveryHeightThenSplitsPastTheCap() async {
        let model = PopoverPlanModel(cap: 640)
        let all = slots(.claude, 7) + slots(.codex, 1)
        model.update(slots: all)
        #expect(model.plan == nil)
        #expect(model.drawnPlan(for: all).columnCount == 1)
        await measure(model, Array(all.dropLast()), height: 74)
        #expect(model.plan == nil)
        model.record(74, for: all.last!.id)
        await afterLayout()
        let plan = try! #require(model.plan)
        #expect(plan.columnCount == 2)
        #expect(plan.itemIDs.first == "claude/0")
    }

    @Test func expansionCanBeSwitchedWithoutNewHeightReports() async {
        let model = PopoverPlanModel(cap: 640)
        let all = slots(.claude, 20)
        model.update(slots: all)
        await measure(model, all, height: 74)
        #expect(model.drawnPlan(for: all).columnCount == 2)
        // The view can draw the preference before its onChange configures the model.
        #expect(model.drawnPlan(for: all, allowsHorizontalExpansion: false).columnCount == 1)
        model.setAllowsHorizontalExpansion(false)
        #expect(model.plan?.columnCount == 1)
        model.popoverDidClose()
        #expect(model.drawnPlan(for: all).columnCount == 1)
        model.setAllowsHorizontalExpansion(true)
        #expect(model.plan?.columnCount == 2)
    }

    @Test func disablingExpansionDoesNotCarryTwoColumnsWhileANewRowIsUnmeasured() async {
        let model = PopoverPlanModel(cap: 640)
        var all = slots(.claude, 20)
        model.update(slots: all)
        await measure(model, all, height: 74)
        all += slots(.codex, 1)
        model.update(slots: all)
        model.setAllowsHorizontalExpansion(false)
        #expect(model.drawnPlan(for: all).columnCount == 1)
        model.record(74, for: all.last!.id)
        await afterLayout()
        #expect(model.plan?.columnCount == 1)
    }

    @Test func aHeightChangeWhileOpenKeepsTwoColumnsUntilThePopoverCloses() async {
        let model = PopoverPlanModel(cap: 640)
        let all = slots(.claude, 20)
        model.update(slots: all)
        await measure(model, all, height: 74)
        #expect(model.plan?.columnCount == 2)
        let open = try! #require(model.plan)
        // Rows shrink (say, readings drop out): same plan while open (R6).
        await measure(model, all, height: 20)
        #expect(model.plan == open)
    }

    @Test func aOneColumnPlanMadeWhileLoadingSplitsOnceItsContentOverflows() async {
        let model = PopoverPlanModel(cap: 640)
        let all = slots(.claude, 5)
        model.update(slots: all)
        // Rows report their loading height first: everything fits in one column.
        await measure(model, all, height: 74)
        #expect(model.plan?.columnCount == 1)
        // Readings land and the column outgrows the cap: split now instead of scrolling (R6 exception).
        await measure(model, all, height: 160)
        #expect(model.plan?.columnCount == 2)
        // It never drops back to one column while open.
        await measure(model, all, height: 74)
        #expect(model.plan?.columnCount == 2)
    }

    @Test func anAccountSetChangeCarriesTwoColumnsUntilTheNewAccountIsMeasured() async {
        let model = PopoverPlanModel(cap: 640)
        var all = slots(.claude, 7) + slots(.codex, 1)
        model.update(slots: all)
        await measure(model, all, height: 74)
        let before = try! #require(model.plan)
        all.insert(PopoverColumnSlot(id: "claude/new", providerID: .claude), at: 1)
        model.update(slots: all)
        #expect(model.plan == before)
        #expect(model.drawnPlan(for: all).columnCount == 2)
        model.record(74, for: "claude/new")
        await afterLayout()
        #expect(model.plan?.itemIDs == all.map(\.id))
    }

    /// The spend card reports its height only when it changes, so a layout switch that leaves it
    /// alone must replan from the account sections' new heights without it reporting again.
    @Test func aLayoutChangeReplansFromTheSectionsItRedraws() async {
        let model = PopoverPlanModel(cap: 640)
        let accounts = slots(.claude, 7) + slots(.codex, 1)
        let all = accounts + [.spend]
        model.setLayout(.standard)
        model.update(slots: all)
        await measure(model, all, height: 74)
        #expect(model.plan?.columnCount == 2)
        model.setLayout(.compact)
        await measure(model, accounts, height: 26)
        #expect(model.plan?.columnCount == 1)
    }

    /// 13 rows of 26pt: Standard's 26pt gap stacks 13·26 + 12·26 + 26 = 676 (past the cap),
    /// Compact's 4pt gap 13·26 + 12·4 + 26 = 412.
    @Test func compactPlansWithItsOwnAccountGap() async {
        let model = PopoverPlanModel(cap: 640)
        let all = slots(.claude, 13)
        model.setLayout(.standard)
        model.update(slots: all)
        await measure(model, all, height: 26)
        #expect(model.plan?.columnCount == 2)
        model.setLayout(.compact)
        await measure(model, all, height: 26)
        model.popoverDidClose()
        #expect(model.plan?.columnCount == 1)
    }

    @Test func aCapabilityHeaderIsFoldedIntoTheProvidersFirstItem() async {
        let model = PopoverPlanModel(cap: 640)
        let claude = [
            PopoverColumnSlot(id: "claude/0", providerID: .claude, headerID: "header:claude"),
            PopoverColumnSlot(id: "claude/1", providerID: .claude),
        ]
        model.update(slots: claude)
        await measure(model, claude, height: 74)
        #expect(model.plan == nil)
        model.record(400, for: "header:claude")
        await afterLayout()
        // 13 + (400 + 26 + 74) + 26 + 74 + 13 = 626: still under the cap.
        #expect(model.plan?.columnCount == 1)
        model.record(420, for: "header:claude")
        await afterLayout()
        model.popoverDidClose()
        #expect(model.plan?.columnCount == 2)
    }

    // MARK: Card slots and fragments (KTD6, R9)

    private func entries(_ provider: ProviderID, _ count: Int, pendingAfter: Int = .max) -> [ProviderAccountEntry] {
        (0..<count).map { index in
            let account = index == 0
                ? ProviderAccount.builtIn(for: provider)
                : ProviderAccount(id: AccountID("\(provider.raw)-\(index)"), providerID: provider, label: "Account \(index)")
            let snapshot = index >= pendingAfter ? UsageSnapshot.pending(for: provider) : DemoFixture.claudeSnapshot
            return ProviderAccountEntry(account: account, snapshot: snapshot)
        }
    }

    @Test func aMultiAccountCardOffersOneSlotPerAccountWithoutAHeader() {
        let slots = ProviderCardView.columnSlots(providerID: .claude, entries: entries(.claude, 3), capabilityStatus: nil)
        #expect(slots.count == 3)
        #expect(slots.allSatisfy { $0.headerID == nil })
    }

    /// Kyle, 2026-10-13: a Compact card repeats its column header in each column, so a split
    /// card's slots carry the header for the planner; Standard and a card with no Compact row
    /// carry none.
    @Test func compactCardSlotsCarryTheirRepeatedHeader() {
        let compact = ProviderCardView.columnSlots(
            providerID: .claude, entries: entries(.claude, 3), capabilityStatus: nil, accountLayout: .compact
        )
        #expect(compact.allSatisfy { $0.fragmentHeader == Double(CompactCardHeader.height) })
        let standard = ProviderCardView.columnSlots(
            providerID: .claude, entries: entries(.claude, 3), capabilityStatus: nil, accountLayout: .standard
        )
        #expect(standard.allSatisfy { $0.fragmentHeader == 0 })
    }

    @Test func compactColumnsFollowTheAccountShowingTheMostWindows() {
        let columns = ProviderCardView.compactColumns(entries: entries(.claude, 2), showsCodexSparkCounters: false)
        #expect(columns?.map(\.persistentID) == ["fiveHour", "weekly"])
        let pendingOnly = entries(.claude, 2, pendingAfter: 0)
        #expect(ProviderCardView.compactColumns(entries: pendingOnly, showsCodexSparkCounters: false) == [])
    }

    /// The Compact header follows "Show 5-hour windows": with it off, Antigravity's columns
    /// are its two weekly rows, the same rows the Standard section draws.
    @Test func compactColumnsFollowTheAntigravityFiveHourSwitch() {
        let rows = UsageSnapshot(providerID: .antigravity, windows: [
            UsageWindow(kind: .other("Gemini 5h"), utilization: 20, resetsAt: Date().addingTimeInterval(3_600)),
            UsageWindow(kind: .other("Gemini weekly"), utilization: 40, resetsAt: Date().addingTimeInterval(86_400)),
            UsageWindow(kind: .other("Other 5h"), utilization: 90, resetsAt: Date().addingTimeInterval(3_600)),
            UsageWindow(kind: .other("Other weekly"), utilization: 50, resetsAt: Date().addingTimeInterval(86_400)),
        ], planLabel: nil, capturedAt: Date(), freshness: .live)
        let entries = [ProviderAccountEntry(account: .builtIn(for: .antigravity), snapshot: rows)]
        let shown = ProviderCardView.compactColumns(entries: entries, showsCodexSparkCounters: false)
        #expect(shown?.map(\.persistentID).contains("other:Other 5h") == true)
        let hidden = ProviderCardView.compactColumns(
            entries: entries, showsCodexSparkCounters: false, showsAntigravityFiveHourWindows: false)
        #expect(hidden?.map(\.persistentID) == ["other:Gemini weekly", "other:Other weekly"])
    }

    @Test func aSingleAccountCardIsOneWholeSlot() {
        let slots = ProviderCardView.columnSlots(providerID: .codex, entries: entries(.codex, 1), capabilityStatus: nil)
        #expect(slots.map(\.id) == ["card:codex"])
    }

    @Test func aCapabilityCardFoldsItsHeaderIntoItsFirstDrawnAccountOnly() {
        let status = ProviderCapabilityStatus(state: .confirmedAbsent, observedAt: Date())
        let slots = ProviderCardView.columnSlots(
            providerID: .claude, entries: entries(.claude, 4, pendingAfter: 3), capabilityStatus: status
        )
        // The capability body leaves out accounts still waiting on a first reading.
        #expect(slots.count == 3)
        #expect(slots.first?.headerID == "header:claude")
        #expect(slots.dropFirst().allSatisfy { $0.headerID == nil })
    }

    @Test func aSplitProviderGivesTwoFragmentsAndOnlyTheFirstLeadsTheCard() {
        let all = slots(.claude, 7) + [PopoverColumnSlot(id: "card:codex", providerID: .codex), .spend]
        let plan = AccountColumnsPlan(columnCount: 2, splitIndex: 4, itemIDs: all.map(\.id), generation: 0)
        let fragments = PopoverCardFragment.fragments(slots: all, plan: plan)
        #expect(fragments.map(\.id) == ["claude#0", "claude#1", "codex#0", "spend#0"])
        #expect(fragments.map(\.accountRange) == [0..<4, 4..<7, nil, nil])
        #expect(fragments.map(\.isFirstFragment) == [true, false, true, true])
        #expect(fragments.map(\.column) == [0, 1, 1, 1])
    }

    @Test func anUnsplitProviderDrawsItsWholeCard() {
        let all = slots(.claude, 3) + [PopoverColumnSlot(id: "card:codex", providerID: .codex)]
        let plan = AccountColumnsPlan(columnCount: 1, splitIndex: 4, itemIDs: all.map(\.id), generation: 0)
        let fragments = PopoverCardFragment.fragments(slots: all, plan: plan)
        #expect(fragments.map(\.accountRange) == [nil, nil])
        #expect(fragments.allSatisfy { $0.column == 0 && $0.isFirstFragment })
    }

    @Test func shellWidthsAreOneOrExactlyTwoCards() {
        #expect(PopoverCardMetrics.shellWidth(columns: 1) == 384)
        #expect(PopoverCardMetrics.shellWidth(columns: 2) == 750)
        #expect(PopoverCardMetrics.shellWidth(columns: 1) == PopoverCardMetrics.shellWidth)
        // The planner's card width is the shell's inner width (R2C20's specimen reads it too).
        #expect(PopoverCardMetrics.cardWidth == PopoverCardMetrics.shellWidth - 2 * PopoverCardMetrics.shellMargin)
    }

    // MARK: Hosted popover (R4, R7, R8)

    @MainActor
    private struct Hosted {
        let hosting: NSHostingView<AnyView>
        let window: NSWindow

        func settle(turns: Int = 40) async {
            for _ in 0..<turns {
                try? await Task.sleep(for: .milliseconds(5))
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
        }

        var size: CGSize { hosting.fittingSize }

        /// The cards' scroll view: its viewport and its content height.
        var scroll: (viewport: CGFloat, content: CGFloat)? {
            func find(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                for child in view.subviews { if let found = find(child) { return found } }
                return nil
            }
            guard let scroll = find(hosting) else { return nil }
            return (scroll.contentView.bounds.height, scroll.documentView?.frame.height ?? 0)
        }

        /// Set `TEST_RUNNER_PACEMARK_COLUMNS_SNAPSHOT_DIR` to keep a PNG of each hosted
        /// popover for a visual check (not evidence: the shell's glass doesn't rasterize).
        func snapshot(_ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["PACEMARK_COLUMNS_SNAPSHOT_DIR"] else { return }
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }

        func teardown() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    private func host(_ store: UsageStore, visibleScreenHeight: CGFloat? = nil) async -> Hosted {
        let hosting = NSHostingView(rootView: AnyView(PopoverView(
            store: store, onOpenSettings: { _ in }, visibleScreenHeightOverride: visibleScreenHeight
        ).testHostDisplayScale()))
        let window = TestHostWindow(size: NSSize(width: 800, height: 1100))
        window.contentView = hosting
        window.orderFrontRegardless()
        let hosted = Hosted(hosting: hosting, window: window)
        await hosted.settle()
        return hosted
    }

    private func defaults() -> UserDefaults {
        DemoMemoryDefaults()
    }

    private func store(
        _ pairs: [(account: ProviderAccount, provider: any UsageProvider)],
        layout: AccountLayout = .standard
    ) async -> UsageStore {
        let prefs = Preferences(defaults: defaults())
        for id in Set(pairs.map(\.account.providerID)) {
            if let surface = UsageSurface.subscription(for: id) { prefs.setSurfaceEnabled(true, for: surface) }
        }
        let registry = AccountRegistry(defaults: defaults())
        registry.seed(pairs.map(\.account))
        let store = UsageStore(
            providers: pairs.map(\.provider),
            preferences: prefs,
            accounts: pairs.map(\.account),
            accountRegistry: registry,
            providerFactory: { account in
                DemoUsageProvider(
                    id: account.providerID, displayName: account.providerID.displayName,
                    snapshot: .pending(for: account.providerID), accountID: account.id
                )
            },
            // These sizing fixtures cover the compatibility layouts as well as Ledger.
            previewAccountLayout: layout
        )
        await store.refreshAll()
        return store
    }

    @Test func oneAccountKeepsTheSingleColumnWidth() async {
        let store = await store([(
            ProviderAccount.builtIn(for: .claude),
            DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot)
        )])
        let hosted = await host(store)
        defer { hosted.teardown() }
        hosted.snapshot("single")
        #expect(hosted.size.width == 384)
        let scroll = try! #require(hosted.scroll)
        #expect(scroll.content <= scroll.viewport + 0.5)
    }

    @Test func hidingWindowsShrinksTheOpenLedgerAndKeepsTheAccountRow() async throws {
        let account = ProviderAccount.builtIn(for: .claude)
        let snapshot = DemoFixture.claudeSnapshot
        let store = await store([(
            account, DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: snapshot)
        )], layout: .ledger)
        let hosted = await host(store)
        defer { hosted.teardown() }
        let full = try #require(hosted.scroll)

        store.setPopoverWindowShown(false, for: account.key, windowID: "other:Weekly (Fable)")
        await hosted.settle()
        let shorter = try #require(hosted.scroll)
        #expect(abs(full.content - shorter.content - LedgerMetrics.detailRowHeight) < 0.5)

        for kind in [WindowKind.fiveHour, .weekly] {
            store.setPopoverWindowShown(false, for: account.key, windowID: kind.persistentID)
        }
        await hosted.settle()
        let accountOnly = try #require(hosted.scroll)
        // The name line and the group rule have different clearance inside the last row.
        let groupedToNameInsetChange: CGFloat = 0.5 + 8 - PopoverLedgerType.nameFont.capHeight / 2
        // Layout snaps to the backing pixel grid: whole points on a 1x runner display, half points at 2x.
        let pixel = 1 / max(hosted.window.backingScaleFactor, 1)
        #expect(abs(full.content - accountOnly.content - 3 * LedgerMetrics.detailRowHeight + groupedToNameInsetChange) <= pixel)
        #expect(accountOnly.content >= LedgerMetrics.accountContentHeight)
    }

    @Test func sevenClaudeAndOneCodexTakeTwoColumnsWithoutScrolling() async {
        let fixture = DemoFixture.multiFixture(for: .multiSeven)
        let hosted = await host(await store(Array(zip(fixture.accounts, fixture.providers))))
        defer { hosted.teardown() }
        hosted.snapshot("multi-7")
        #expect(hosted.size.width == 750)
        let scroll = try! #require(hosted.scroll)
        #expect(scroll.viewport < PopoverCardMetrics.cardsHeightCap)
        #expect(scroll.content <= scroll.viewport + 0.5)
    }

    @Test func theEnvelopeTakesTwoColumnsAndScrollsAtTheCap() async {
        let pairs = DemoFixture.generatedAccounts(provider: .claude, count: 20)
            + DemoFixture.generatedAccounts(provider: .codex, count: 20)
        let hosted = await host(await store(pairs))
        defer { hosted.teardown() }
        hosted.snapshot("multi-20")
        #expect(hosted.size.width == 750)
        let scroll = try! #require(hosted.scroll)
        #expect(abs(scroll.viewport - PopoverCardMetrics.cardsHeightCap) < 0.5)
        #expect(scroll.content > scroll.viewport)
    }

    @Test(arguments: AccountLayout.allCases, [CGFloat(700), CGFloat(1440)])
    func verticalOnlyAccountsScrollAtTheCapAndCanExpandAgain(
        layout: AccountLayout, visibleScreenHeight: CGFloat
    ) async {
        let pairs = DemoFixture.generatedAccounts(provider: .claude, count: 20)
            + DemoFixture.generatedAccounts(provider: .codex, count: 20)
        let store = await store(pairs, layout: layout)
        store.setExpandAccountsHorizontally(false)
        let hosted = await host(store, visibleScreenHeight: visibleScreenHeight)
        defer { hosted.teardown() }
        #expect(hosted.size.width == 384)
        let scroll = try! #require(hosted.scroll)
        let expectedViewport: CGFloat = visibleScreenHeight == 700 ? 578 : 900
        let pixel = 1 / max(hosted.window.backingScaleFactor, 1)
        #expect(abs(scroll.viewport - expectedViewport) <= pixel)
        #expect(scroll.content > scroll.viewport)
        store.setExpandAccountsHorizontally(true)
        await hosted.settle()
        #expect(hosted.size.width == 750)
        store.setExpandAccountsHorizontally(false)
        await hosted.settle()
        #expect(hosted.size.width == 384)
    }

    @Test func aFewVerticalOnlyAccountsFitWithoutScrollingOnATallScreen() async {
        let store = await store(DemoFixture.generatedAccounts(provider: .claude, count: 3))
        store.setExpandAccountsHorizontally(false)
        let hosted = await host(store, visibleScreenHeight: 1440)
        defer { hosted.teardown() }
        let scroll = try! #require(hosted.scroll)
        #expect(scroll.viewport < 900)
        #expect(abs(scroll.viewport - scroll.content) < 0.5)
    }

    // MARK: Compact (R11, R15)

    @Test func sevenClaudeAndOneCodexFitOneCompactColumn() async {
        let fixture = DemoFixture.multiFixture(for: .multiSeven)
        let hosted = await host(await store(Array(zip(fixture.accounts, fixture.providers)), layout: .compact))
        defer { hosted.teardown() }
        hosted.snapshot("compact-multi-7")
        #expect(hosted.size.width == 384)
        let scroll = try! #require(hosted.scroll)
        #expect(scroll.content <= scroll.viewport + 0.5)
    }

    @Test func theEnvelopeTakesTwoCompactColumns() async {
        let pairs = DemoFixture.generatedAccounts(provider: .claude, count: 20)
            + DemoFixture.generatedAccounts(provider: .codex, count: 20)
            + DemoFixture.generatedAccounts(provider: .grok, count: 20)
        let hosted = await host(await store(pairs, layout: .compact))
        defer { hosted.teardown() }
        hosted.snapshot("compact-multi-20")
        #expect(hosted.size.width == 750)
    }

    /// R15: a signed-out account keeps its Standard section — and so its sign-in action — in
    /// place among Compact rows, which makes its card taller than an all-Compact one.
    @Test func aSignedOutAccountKeepsItsStandardSectionInCompact() async {
        var pairs = DemoFixture.generatedAccounts(provider: .claude, count: 3)
        let allCompact = await host(await store(pairs, layout: .compact))
        let compactHeight = allCompact.size.height
        allCompact.teardown()
        let signedOut = pairs[1].account
        pairs[1] = (signedOut, DemoUsageProvider(
            id: .claude, displayName: "Claude",
            snapshot: .stale(for: .claude, reason: .notLoggedIn(UsageStore.finishSignInMessage)),
            accountID: signedOut.id
        ))
        let hosted = await host(await store(pairs, layout: .compact))
        defer { hosted.teardown() }
        hosted.snapshot("compact-signed-out")
        #expect(hosted.size.height > compactHeight + 20)
    }

    @Test func verticalOnlyCapUsesScreenSpaceUpTo900Points() {
        #expect(PopoverCardMetrics.verticalCardsHeightCap(visibleScreenHeight: 300) == 300)
        #expect(PopoverCardMetrics.verticalCardsHeightCap(visibleScreenHeight: 700) == 578)
        #expect(PopoverCardMetrics.verticalCardsHeightCap(visibleScreenHeight: 1000) == 878)
        #expect(PopoverCardMetrics.verticalCardsHeightCap(visibleScreenHeight: 1440) == 900)
        #expect(PopoverCardMetrics.verticalCardsHeightCap(visibleScreenHeight: nil) == 640)
    }
}
