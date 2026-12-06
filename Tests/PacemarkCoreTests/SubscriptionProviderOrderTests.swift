import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct SubscriptionProviderOrderTests {
    @Test func missingProvidersKeepTheirSlotsAndNewProvidersAppendInBuiltInOrder() {
        let missing = ProviderID("retired")
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        preferences.subscriptionProviderOrder = [.codex, missing, .claude, .codex]
        let store = makeStore(preferences)
        #expect(store.registeredProviderOrder == [.codex, .claude, .grok, .antigravity, .copilot, .opencode])
        store.moveProviderCard(.claude, by: -1, in: store.accountSettingsProviderOrder)
        #expect(preferences.subscriptionProviderOrder == [.claude, missing, .codex, .grok, .antigravity, .copilot, .opencode])
    }

    @Test func reenableAndRelaunchRestoreTheSlot() {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        let store = makeStore(preferences)
        var visible = store.providerOrder
        let grok = visible.remove(at: 2)
        visible.insert(grok, at: 0)
        store.reorderProviderCards(visible, from: store.providerOrder)
        store.setSurfaceEnabled(false, for: .claudeSubscription)
        store.moveProviderCard(.codex, by: -1, in: store.providerOrder)
        #expect(Array(store.registeredProviderOrder.prefix(3)) == [.codex, .claude, .grok])
        #expect(Array(store.enabledFirstSettingsOrder.prefix(3)) == [.codex, .claude, .grok])
        #expect(Array(store.providerOrder.prefix(2)) == [.codex, .grok])

        let reopenedDefaults = DemoMemoryDefaults()
        reopenedDefaults.setPersistentDomain(defaults.dictionaryRepresentation(), forName: "provider-order")
        let reopened = makeStore(Preferences(defaults: reopenedDefaults), enableAll: false)
        reopened.setSurfaceEnabled(true, for: .claudeSubscription)
        #expect(Array(reopened.providerOrder.prefix(3)) == [.codex, .claude, .grok])
    }

    @Test func moveActionsStopAtEachEdge() {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        let store = makeStore(preferences)
        let order = store.providerOrder
        store.moveProviderCard(.claude, by: -1, in: order)
        store.moveProviderCard(.opencode, by: 1, in: order)
        store.moveProviderCard(.codex, by: Int.min, in: order)
        #expect(preferences.subscriptionProviderOrder.isEmpty)
        store.moveProviderCard(.claude, by: 1, in: order)
        #expect(Array(store.providerOrder.prefix(2)) == [.codex, .claude])
        store.moveProviderCard(.claude, by: -1, in: store.providerOrder)
        #expect(store.providerOrder == order)
    }

    // P10
    @Test func cardAndMeterGroupMovesShareTheSavedOrder() throws {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        let store = makeStore(preferences)
        let selection = defaults.data(forKey: Preferences.menuBarMetersKey)
        store.moveProviderCard(.grok, by: -2, in: store.providerOrder)
        #expect(meterGroups(store) == store.providerOrder)
        #expect(meterGroups(store).first == .grok)

        let codex = try #require(store.menuBarMeterRows.first { $0.providerGroup == .codex }?.key)
        store.moveMenuBarMeter(codex, by: -1)
        #expect(Array(store.providerOrder.prefix(3)) == [.grok, .codex, .claude])
        #expect(meterGroups(store) == store.providerOrder)
        #expect(defaults.data(forKey: Preferences.menuBarMetersKey) == selection)

        let reopened = makeStore(preferences)
        #expect(meterGroups(reopened) == store.providerOrder)
        #expect(defaults.data(forKey: Preferences.menuBarMetersKey) == selection)
    }

    @Test func enablingAndDisablingProvidersUsesTheirCardSlots() {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.subscriptionProviderOrder = [.codex, .grok, .claude]
        let store = makeStore(preferences, enableAll: false)
        #expect(meterGroups(store) == [.codex, .claude])
        store.setSurfaceEnabled(true, for: .grokSubscription)
        #expect(meterGroups(store) == [.codex, .grok, .claude])
        store.setSurfaceEnabled(false, for: .codexSubscription)
        #expect(meterGroups(store) == [.grok, .claude])
        store.setSurfaceEnabled(true, for: .codexSubscription)
        #expect(meterGroups(store) == [.codex, .grok, .claude])
    }

    @Test func brandingChangesKeepTheReorderedProviderGroup() async throws {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let fixture = DemoFixture.multiFixture(for: .grokBuildBrandX)
        let store = UsageStore(providers: fixture.providers, preferences: preferences, accounts: fixture.accounts,
                               now: { DemoFixture.now })
        await store.refreshAll()

        let grokKey = try #require(store.menuBarMeterRows.first { $0.providerGroup == .grok }?.key)
        let shared = try #require(store.snapshots[grokKey])
        let coding = try #require(DemoFixture.multiFixture(for: .grokBuildBrandGrok).providers.first { $0.id == .grok })
        store.moveMenuBarMeter(grokKey, by: -1)

        let expected: [ProviderID] = [.claude, .grok, .codex]
        let selection = store.menuBarMeterSelection
        let keys = store.menuBarMeterRows.map(\.key)
        #expect(store.subscriptionName(for: .grok) == "X")
        #expect(store.menuBarMeters.first { $0.summary.providerID == .grok }?.glyph == .xSubscription)
        #expect(meterGroups(store) == expected)

        store.snapshots[grokKey] = await coding.fetchSnapshot()
        #expect(store.subscriptionName(for: .grok) == "Grok Build")
        #expect(store.menuBarMeters.first { $0.summary.providerID == .grok }?.glyph == .providerMark(.grok))
        #expect(store.providerOrder == expected)
        #expect(meterGroups(store) == expected)
        #expect(store.menuBarMeterRows.map(\.key) == keys)
        #expect(store.menuBarMeterSelection == selection)
        #expect(Array(preferences.subscriptionProviderOrder.prefix(3)) == expected)

        store.snapshots[grokKey] = shared
        #expect(store.subscriptionName(for: .grok) == "X")
        #expect(meterGroups(store) == expected)
    }

    @Test func accountRowsAndMetersSharePersistentOrderWithoutChangingPrimaryOrLimit() throws {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        let fixture = DemoFixture.multiFixture(for: .multiThree)
        func open() -> UsageStore {
            UsageStore(providers: fixture.providers, preferences: preferences, accounts: fixture.accounts)
        }
        let store = open()
        let accounts = store.displayAccounts(for: .claude).map(\.key)
        let primary = try #require(accounts.first)
        let studio = try #require(accounts.last)
        let row = try #require(store.menuBarMeterRows.first { $0.key == studio })
        store.setMenuBarWindow(.limit(WindowKind.weekly.persistentID), for: row)
        let selection = store.menuBarMeterSelection

        store.moveDisplayedAccount(studio, past: primary)
        #expect(store.displayAccounts(for: .claude).map(\.key) == [studio] + accounts.dropLast())
        #expect(store.menuBarMeterRows.filter { $0.providerGroup == .claude }.map(\.key) == [studio] + accounts.dropLast())
        #expect(store.displayPrimaryKey(for: .claude) == primary)
        #expect(store.menuBarMeterSelection == selection)

        let reopened = open()
        #expect(reopened.displayAccounts(for: .claude).first?.key == studio)
        reopened.moveMenuBarMeter(studio, by: 2)
        #expect(reopened.displayAccounts(for: .claude).map(\.key) == accounts)
        #expect(open().displayAccounts(for: .claude).map(\.key) == accounts)
        #expect(reopened.menuBarMeterSelection == selection)
    }

    @Test func mergedGrokSourcesMoveAsOneAccountAndKeepBothSlots() async throws {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let now = DemoFixture.now
        let sources = [ProviderAccount.builtIn(for: .grok), ProviderAccount.builtIn(for: .cursor)]
        let providers = sources.map { account in
            let snapshot = UsageSnapshot(providerID: account.providerID, windows: [
                .init(kind: .weekly, utilization: 30, resetsAt: now.addingTimeInterval(86_400)),
            ], planLabel: "Pro", capturedAt: now, freshness: .live,
               identity: AccountIdentity.grokBuild(userID: "fixture-shared", source: account.providerID).map(AccountIdentityOutcome.known))
            return DemoUsageProvider(id: account.providerID, displayName: "Grok Build", snapshot: snapshot)
        }
        let work = ProviderAccount(id: AccountID("work"), providerID: .grok, label: "Work")
        let workSource = DemoUsageProvider(id: .grok, displayName: "Grok Build", snapshot: .pending(for: .grok),
                                          accountID: work.id)
        let store = UsageStore(providers: providers + [workSource], preferences: preferences,
                               accounts: sources + [work], now: { now })
        await store.refreshAll()
        let projection = store.displayProjection(for: .grok)
        let merged = try #require(projection.rows.first { $0.key != work.key }?.key)
        #expect(projection.rows.count == 2)
        #expect(store.displayGroupKeys(for: merged).count == 2)

        store.moveDisplayedAccount(work.key, past: merged)
        #expect(store.displayAccounts(for: .grok).map(\.key) == [work.key, merged])
        #expect(store.menuBarMeterRows.filter(\.isShown).map(\.key) == [work.key, merged])

        store.displayMergeMaps[.grok] = nil
        #expect(store.displayAccounts(for: .grok).first?.key == work.key)
        #expect(Set(store.displayAccounts(for: .grok).dropFirst().map(\.key)) == Set(sources.map(\.key)))
    }

    private func meterGroups(_ store: UsageStore) -> [ProviderID] {
        store.menuBarMeters.compactMap { $0.summary.providerID?.subscriptionCardID }.uniqued()
    }

    private func makeStore(_ preferences: Preferences, enableAll: Bool = true) -> UsageStore {
        let fixture = DemoFixture.multiFixture(for: .sixProviders)
        if enableAll {
            for provider in fixture.providers {
                if let surface = UsageSurface.subscription(for: provider.id) {
                    preferences.setSurfaceEnabled(true, for: surface)
                }
            }
        }
        return UsageStore(providers: fixture.providers, preferences: preferences, accounts: fixture.accounts)
    }
}
