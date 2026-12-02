import Foundation
import PacemarkCore
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct AccountHealthSurfaceTests {
    @Test(arguments: DemoFixture.registeredProviderOrder, [DisplayAccountKind.engine, .remembered])
    func allProviderOutcomesReachLedgerAccountsAndMenuBar(provider: ProviderID, kind: DisplayAccountKind) async throws {
        let fixture = DemoFixture.multiFixture(for: .loading)
        let client = try #require(fixture.providers.first { $0.id == provider })
        let original = await client.fetchSnapshot()
        let windows = original.windows.isEmpty ? [
            UsageWindow(kind: .weekly, utilization: 18, resetsAt: DemoFixture.now.addingTimeInterval(86_400)),
        ] : original.windows
        let store = UsageStore(providers: [client], preferences: Preferences(defaults: DemoMemoryDefaults()))
        let account = ProviderAccount.builtIn(for: provider)
        let row = DisplayAccount(account: account, kind: kind)
        let failures: [FailureReason] = [
            .transient("Offline"), .needsReauth("Sign in again"), .scopeDenied("Usage access denied"),
            .decode("Unreadable response"), .notLoggedIn("Sign in to begin"),
        ] + ProviderSetupOutcome.allCases.map(FailureReason.providerSetup)

        for freshness in [Freshness.live, .pending] + failures.map(Freshness.stale) {
            let snapshot = UsageSnapshot(providerID: provider, windows: freshness == .pending ? [] : windows,
                                         planLabel: nil, capturedAt: DemoFixture.now, freshness: freshness)
            let health = store.accountHealth(for: row, snapshot: snapshot)
            let entry = ProviderAccountEntry(account: account, snapshot: snapshot, kind: kind)
            let recipe = LedgerSectionView.recipe(for: entry, percentageMode: .remaining,
                                                  now: DemoFixture.now, paceTolerance: .default)
            let ledger = LedgerAccountPresentation(recipe: recipe)
            let settings = AccountsSettingsTile.AccountStatus(health: health)
            let meter = store.popoverMeter(for: row, at: DemoFixture.now, snapshot: snapshot)
            let detail = Comment(rawValue: "\(provider.raw), \(kind), \(freshness)")

            #expect(ledger.health == settings.health, detail)
            #expect(meter.health == settings.health, detail)
            #expect(meter.summary.needsAttention == ledger.needsSetupAttention, detail)
            #expect(ledger.showsStaleBadge == (settings.health.shortLabel == "Stale"), detail)
            if row.isRemembered {
                #expect(settings.health == .remembered, detail)
                #expect(!meter.isLiveReading, detail)
            }
            if meter.health?.confirmsSignOut == true {
                #expect(settings.health.shortLabel == "Signed out", detail)
                #expect(!meter.isLiveReading, detail)
                if meter.fill != nil {
                    #expect(meter.accessibilityReading?.contains("last reading,") == true, detail)
                }
            }
        }
    }

    @Test func setupAndPlanStatusUseTheSamePopoverFlagsAsTheAccountAndMeter() {
        let account = ProviderAccount.builtIn(for: .opencode)
        let row = DisplayAccount(account: account, kind: .engine)
        let store = UsageStore(providers: [], preferences: Preferences(defaults: DemoMemoryDefaults()))
        let pending = UsageSnapshot.pending(for: .opencode)
        let noPlan = UsageSnapshot(providerID: .opencode, windows: [], planLabel: nil,
                                   capturedAt: DemoFixture.now, freshness: .live, planStatus: .noActivePlan)
        let formatChanged = UsageSnapshot.stale(for: .opencode, reason: .providerSetup(.opencodeFormatChanged))
        let blocked = AccountHealth(snapshot: pending, setup: .blockedByProviderLogin(providerID: .opencode, active: account.key))
        for (snapshot, health, label) in [
            (pending, blocked, "Needs action"),
            (noPlan, noPlan.accountHealth, "No Go plan"),
            (formatChanged, formatChanged.accountHealth, "Needs action"),
        ] {
            let entry = ProviderAccountEntry(account: account, snapshot: snapshot)
            let recipe = LedgerSectionView.recipe(for: entry, percentageMode: .remaining,
                                                  now: DemoFixture.now, paceTolerance: .default, health: health)
            let ledger = LedgerAccountPresentation(
                recipe: recipe, recovery: LedgerAccountRow.recovery(for: entry, health: health, capabilityMessage: nil)
            )
            let accounts = AccountsSettingsTile.AccountStatus(health: health)
            let meter = store.popoverMeter(for: row, at: DemoFixture.now, snapshot: snapshot, health: health)
            #expect(ledger.health == accounts.health)
            #expect(ledger.health == meter.health)
            #expect(ledger.needsSetupAttention && !ledger.showsStaleBadge)
            #expect(meter.summary.needsAttention)
            #expect(accounts.health.shortLabel == label)
            #expect(ledger.message?.isEmpty == false)
        }
    }
}
