import Foundation
import PacemarkCore
import SwiftUI
import Testing
@testable import Pacemark

/// Transiently stale Ledger rows keep full-ink names, show their readings' age, and are
/// named in the footer. The READ heading needs an age to show in every row.
@MainActor
@Suite(.sharedAppState)
struct LedgerStaleRowTests {
    private let now = DemoFixture.now
    private let offline = Freshness.stale(.transient("Offline"))

    private func windows(readAt: Date? = nil) -> [UsageWindow] {
        let windows = [
            UsageWindow(kind: .fiveHour, utilization: 30, resetsAt: now.addingTimeInterval(3_600)),
            UsageWindow(kind: .weekly, utilization: 44, resetsAt: now.addingTimeInterval(86_400)),
        ]
        return readAt.map { date in windows.map { $0.withFreshness(.stale(observedAt: date)) } } ?? windows
    }

    private func entry(
        _ provider: ProviderID = .grok, label: String = "Main", windows: [UsageWindow],
        freshness: Freshness, capturedAt: Date? = nil, kind: DisplayAccountKind = .engine
    ) -> ProviderAccountEntry {
        let account = label == "Main" ? ProviderAccount.builtIn(for: provider)
            : ProviderAccount(id: AccountID(label.lowercased()), providerID: provider, label: label)
        let snapshot = UsageSnapshot(providerID: provider, windows: windows, planLabel: nil,
                                     capturedAt: capturedAt, freshness: freshness)
        return ProviderAccountEntry(account: account, snapshot: snapshot, kind: kind,
                                    lastReadAt: kind == .remembered ? capturedAt : nil)
    }

    private func presentation(_ entry: ProviderAccountEntry, hidden: Set<String> = []) -> LedgerAccountPresentation {
        LedgerAccountPresentation(recipe: LedgerSectionView.recipe(
            for: entry, percentageMode: .remaining, now: now, paceTolerance: .default
        ), hidden: hidden)
    }

    private func readHeading(_ entries: [ProviderAccountEntry], hidden: Set<String> = []) -> Bool {
        LedgerSectionView.showsReadAge(entries.map { ($0, presentation($0, hidden: hidden)) })
    }

    @Test func theReadHeadingNeedsAnAgedReadingInEveryRow() {
        let readAt = now.addingTimeInterval(-2 * 3_600)
        let read = entry(windows: windows(readAt: readAt), freshness: offline, capturedAt: readAt)
        #expect(readHeading([read]))
        #expect(presentation(read).shownWindows[0].readAt == readAt)

        // First poll failed: stale, but nothing was ever read.
        #expect(!readHeading([entry(windows: [], freshness: offline)]))
        // Every window hidden in Settings › Popover.
        let ids = Set(read.snapshot.windows.map(\.kind.persistentID))
        #expect(!readHeading([read], hidden: ids))
        // A reading with no observation or capture date has no age to show.
        #expect(!readHeading([entry(windows: windows(), freshness: offline)]))
        // One live row keeps the countdowns that heading names.
        let live = entry(label: "Work", windows: windows(), freshness: .live, capturedAt: now)
        #expect(!readHeading([read, live]))
        #expect(!readHeading([]))
    }

    @Test func staleNamesKeepFullInkWithOrWithoutAReading() {
        let readAt = now.addingTimeInterval(-600)
        let withReading = entry(windows: windows(readAt: readAt), freshness: offline, capturedAt: readAt)
        let withoutReading = entry(windows: [], freshness: offline)
        #expect(presentation(withReading).recipe.isDimmed)
        for stale in [withReading, withoutReading] {
            #expect(!LedgerAccountRow.dimsName(presentation(stale)))
        }
        let remembered = entry(.claude, label: "Personal", windows: windows(), freshness: offline,
                               capturedAt: readAt, kind: .remembered)
        #expect(!LedgerAccountRow.dimsName(presentation(remembered)))
    }

    @Test(arguments: DemoFixture.registeredProviderOrder, [
        nil, FailureReason.needsReauth("Sign in again"), .notLoggedIn("Sign in to begin"),
    ])
    func signedOutAccountsLabelAndMuteTheirRetainedReadings(provider: ProviderID, genericReason: FailureReason?) async throws {
        let fixture = DemoFixture.multiFixture(for: .signIn)
        let client = try #require(fixture.providers.first { $0.id == provider })
        let signedOut = await client.fetchSnapshot()
        let freshness = genericReason.map(Freshness.stale) ?? signedOut.freshness
        let readAt = now.addingTimeInterval(-600)
        let retained = entry(provider, windows: windows(readAt: readAt), freshness: freshness, capturedAt: readAt)
        let recipe = LedgerSectionView.recipe(for: retained, percentageMode: .remaining,
                                              now: now, paceTolerance: .default)
        let recovery = LedgerAccountRow.recovery(for: retained, health: retained.snapshot.accountHealth, capabilityMessage: nil)
        #expect(recovery.isSignInPrompt)
        if genericReason == nil { #expect(!recovery.chips.isEmpty) }
        let ids = Set(recipe.windows.map(\.value.window.kind.persistentID))
        for hidden in [Set<String>(), Set(ids.prefix(1))] {
            let shown = LedgerAccountPresentation(recipe: recipe, hidden: hidden, recovery: recovery)
            #expect(shown.shownWindows.count == ids.count - hidden.count)
            #expect(shown.helpLineMessage == "Signed out · showing last reading")
            #expect(shown.nameLineMessage == nil)
            #expect(shown.recovery.chips == recovery.chips)
            #expect(shown.shownWindows.allSatisfy { recipe.dimsReading($0) && $0.pace == nil })
            #expect(shown.shownWindows.allSatisfy { $0.countdown == nil && $0.resetDeadline == nil })
            #expect(shown.shownWindows.allSatisfy { $0.readAt == readAt })
            #expect(LedgerSectionView.showsReadAge([(retained, shown)]))
        }
        let hidden = LedgerAccountPresentation(recipe: recipe, hidden: ids, recovery: recovery)
        #expect(hidden.helpLineMessage == recovery.message)
        #expect(!hidden.showsSignedOutReading)
        let neverRead = entry(provider, windows: [], freshness: freshness)
        #expect(!presentation(neverRead).showsSignedOutReading)

        let undated = entry(provider, windows: [
            UsageWindow(kind: .fiveHour, utilization: 30, resetsAt: now.addingTimeInterval(-60)),
            UsageWindow(kind: .weekly, utilization: 44, resetSchedule: .unresolved(.absent)),
        ], freshness: freshness)
        let undatedRow = presentation(undated)
        #expect(undatedRow.showsSignedOutReading)
        #expect(!LedgerSectionView.showsReadAge([(undated, undatedRow)]))
        #expect(undatedRow.shownWindows.allSatisfy { $0.countdown == nil && $0.resetDeadline == nil })
        #expect(undatedRow.shownWindows.allSatisfy { $0.spokenTime(at: now) == "last reading time unknown" })
    }

    @Test(arguments: [
        FailureReason.providerSetup(.codexUnsafePermissions), .providerSetup(.codexMalformedAuth),
        .providerSetup(.codexAPIKeyHome), .providerSetup(.opencodeConsoleSignInRequired),
        .providerSetup(.claudeTrustRequired), .scopeDenied("Usage access is limited"),
    ])
    func retainedReadingsKeepTheirSpecificRecoveryMessage(reason: FailureReason) {
        let readAt = now.addingTimeInterval(-600)
        let provider: ProviderID = switch reason.providerSetupOutcome {
        case .opencodeConsoleSignInRequired: .opencode
        case .claudeTrustRequired, nil: .claude
        default: .codex
        }
        let retained = entry(provider, windows: windows(readAt: readAt), freshness: .stale(reason), capturedAt: readAt)
        let recovery = LedgerAccountRow.recovery(for: retained, health: retained.snapshot.accountHealth, capabilityMessage: nil)
        let recipe = LedgerSectionView.recipe(for: retained, percentageMode: .remaining, now: now, paceTolerance: .default)
        let row = LedgerAccountPresentation(recipe: recipe, recovery: recovery)
        #expect(!recipe.confirmsSignOut)
        #expect(!recovery.isSignInPrompt)
        #expect(row.helpLineMessage == recovery.message)
        #expect(row.helpLineMessage != "Signed out · showing last reading")
        #expect(!LedgerAccountRow.dimsName(row))
        #expect(row.shownWindows.allSatisfy { recipe.dimsReading($0) && $0.countdown == nil && $0.readAt == readAt })
        #expect(row.shownWindows.allSatisfy { $0.spokenTime(at: now) == "last read 10 minutes ago" })
    }

    @Test func summaryStripUsesItsPlannedHeight() {
        let recipe = PopoverSummaryRecipe(slots: [.apiSpend], candidates: [],
                                         spend: [DemoFixture.anthropicSpend], now: now)
        let strip = LedgerSummaryStrip(recipe: recipe, period: .currentMonth, mode: .remaining, now: now,
                                       onAccount: { _ in }, onSpend: {})
        #expect(!recipe.tiles.isEmpty)
        let measured = NSHostingView(rootView: strip.frame(width: 360)).fittingSize.height
        // AppKit snaps the final host size while the planner retains the optical coordinates.
        let pixel = 1 / max(NSScreen.main?.backingScaleFactor ?? 1, 1)
        #expect(abs(measured - LedgerMetrics.summaryHeight) <= pixel)
    }

    @Test func theFooterNamesStaleAccountsByTheRowsEachCardShows() {
        let readAt = now.addingTimeInterval(-600)
        func names(_ shown: [ProviderAccountEntry]) -> [String] {
            let readings = Dictionary(uniqueKeysWithValues: shown.map { ($0.account.key, presentation($0)) })
            return PopoverFooter.staleNames(shown: shown, readings: readings,
                                            providerName: { $0.displayName }, title: { $0.account.label })
        }
        let grok = entry(windows: windows(readAt: readAt), freshness: offline, capturedAt: readAt)
        #expect(names([grok]) == ["Grok Build"])

        // A remembered Personal row shares the Claude card, so the stale Work row needs its name.
        let personal = entry(.claude, label: "Personal", windows: windows(), freshness: .live,
                             capturedAt: readAt, kind: .remembered)
        let work = entry(.claude, label: "Work", windows: windows(readAt: readAt), freshness: offline, capturedAt: readAt)
        #expect(names([personal, work, grok]) == ["Claude Work", "Grok Build"])

        // An account labelled after its provider is not repeated.
        let claude = entry(.claude, label: "Claude", windows: windows(readAt: readAt), freshness: offline,
                           capturedAt: readAt)
        #expect(names([claude, personal]) == ["Claude"])

        // Remembered rows are never called stale, and live rows are never named.
        let rememberedStale = entry(.codex, label: "Old", windows: windows(), freshness: offline,
                                    capturedAt: readAt, kind: .remembered)
        #expect(names([rememberedStale, personal]).isEmpty)
    }
}
