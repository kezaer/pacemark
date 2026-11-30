import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct RefreshDuringAccountRemovalTests {
    @Test func spendRefreshRemainsVisibleWhenPendingMainIsDetached() async throws {
        let anchor = Date(timeIntervalSince1970: 2_000_000_000)
        let clock = MutableDateSource(anchor)
        let defaults = DemoMemoryDefaults()
        let prefs = Preferences(defaults: defaults)
        prefs.setSurfaceEnabled(true, for: .anthropicAPI)
        let accounts = [ProviderAccount.builtIn(for: .claude),
            ProviderAccount(id: AccountID("backup"), providerID: .claude, label: "Backup")]
        let registry = AccountRegistry(defaults: defaults)
        registry.seed(accounts)
        let probes = accounts.map { account in
            LaneProbe(id: .claude, accountID: account.id, lane: .concurrent, order: ProbeOrder(), result: {
                UsageProviderFetchResult(snapshot: UsageSnapshot(providerID: .claude,
                    windows: [UsageWindow(kind: .weekly, utilization: 30, resetsAt: anchor.addingTimeInterval(86_400))],
                    planLabel: "Demo", capturedAt: clock.now(), freshness: .live))
            })
        }
        let spend = RefreshRemovalSpendProbe()
        let store = UsageStore(providers: probes, apiSpendProviders: [spend], preferences: prefs,
            accounts: accounts, accountRegistry: registry, accountStorage: RefreshRemovalStorage(),
            providerFactory: { _ in probes[1] }, now: clock.now)
        await store.refreshAll()
        clock.set(anchor.addingTimeInterval(2))
        store.clearExpiredUserRefreshRun(at: clock.now())
        probes[0].suspendNextFetch()
        store.refreshAccountNow(accounts[0].key)
        await probes[0].waitUntilStarted()
        clock.set(anchor.addingTimeInterval(2.3))
        spend.gate.suspendNextFetch()
        let refresh = Task { await store.refreshAPISpendOnly() }
        await spend.gate.waitUntilStarted()
        #expect(store.visibleRefreshWork.isInFlight)
        #expect(await store.stopTrackingBuiltInAccount(for: .claude) == .removed)
        #expect(store.primaryAccount(for: .claude)?.key == accounts[1].key)
        #expect(store.userRefreshRun?.entries[accounts[1].key] == nil)
        #expect(store.visibleRefreshWork.isInFlight)
        probes[0].release()
        spend.gate.release()
        await refresh.value
        await store.scheduler.waitUntilLanesIdle()
    }
}

private struct RefreshRemovalStorage: AccountStorageManaging {
    func ensureDirectories(for account: PacemarkOwnedHome) -> Result<Void, AccountStorageFailure> { .success(()) }
    func removeDirectories(for account: PacemarkOwnedHome) async -> Result<Void, AccountStorageFailure> { .success(()) }
}

private final class RefreshRemovalSpendProbe: APISpendProvider, @unchecked Sendable {
    let id = ProviderID.claude
    let displayName = "Demo spend"
    let gate = FetchGate()
    func fetchSpend(period: APISpendPeriod) async -> APISpendSnapshot {
        await gate.enter()
        return .stale(providerID: id, displayName: displayName, periodLabel: period.label, reason: .transient("Demo"))
    }
}
