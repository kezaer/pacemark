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
        #expect(store.registeredProviderOrder == [.codex, .claude, .grok, .cursor, .antigravity, .copilot, .opencode])
        store.moveProviderCard(.claude, by: -1, in: store.accountSettingsProviderOrder)
        #expect(preferences.subscriptionProviderOrder == [.claude, missing, .codex, .grok, .cursor, .antigravity, .copilot, .opencode])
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
    @Test func cardMovesLeaveTheMenuBarOrderAlone() throws {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        let store = makeStore(preferences)
        let meters = store.menuBarMeterRows.filter(\.isShown).map(\.key)
        store.moveProviderCard(.grok, by: -2, in: store.providerOrder)
        #expect(store.menuBarMeterRows.filter(\.isShown).map(\.key) == meters)

        let codex = try #require(meters.first { $0.providerID == .codex })
        let cardOrder = store.providerOrder
        store.moveMenuBarMeter(codex, by: -1)
        #expect(store.providerOrder == cardOrder)
        let moved = store.menuBarMeterRows.filter(\.isShown).map(\.key)
        #expect(moved.first == codex)
        store.moveProviderCard(.claude, by: 1, in: store.providerOrder)
        let reopened = makeStore(preferences)
        #expect(reopened.menuBarMeterRows.filter(\.isShown).map(\.key) == moved)

        reopened.resetMenuBarOrder()
        #expect(reopened.menuBarMeterRows.filter(\.isShown).map(\.key) == meters)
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
