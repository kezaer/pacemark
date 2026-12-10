import Foundation
import Testing
@testable import PacemarkCore

/// A clock the test moves between fetches.
private final class SpendTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date) { current = date }
    var now: Date { lock.withLock { current } }
    func set(_ date: Date) { lock.withLock { current = date } }
}

private struct SpendTestCursorSource: CursorUsageSource {
    let results: SpendTestCursorResults
    func capturePanel() async -> CursorPanelResult { results.next() }
}

private final class SpendTestCursorResults: @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [CursorPanelResult]
    init(_ queued: [CursorPanelResult]) { self.queued = queued }
    func next() -> CursorPanelResult {
        lock.withLock { queued.count > 1 ? queued.removeFirst() : queued[0] }
    }
}

private actor HeldSpend: APISpendProvider {
    nonisolated let id: ProviderID
    nonisolated let displayName = "API Spend fixture"
    private(set) var periods: [APISpendPeriod] = []
    private let first: APISpendSnapshot?
    private let started = AsyncStream<Void>.makeStream()
    private let release = AsyncStream<Void>.makeStream()

    init(id: ProviderID, first: APISpendSnapshot? = nil) {
        self.id = id
        self.first = first
    }

    func waitForFirstRequest() async {
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func resume() { release.continuation.finish() }

    func fetchSpend(period: APISpendPeriod) async -> APISpendSnapshot {
        periods.append(period)
        if periods.count == 1 {
            started.continuation.yield(())
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
            if let first { return first }
        }
        return .stale(
            providerID: id, displayName: displayName, periodLabel: period.label, reason: .transient("fixture"),
            readPeriod: period.range(now: Date()).readPeriod
        )
    }
}

/// B2 (audit 04, finding 5): a spend total kept from an earlier fetch is shown only while
/// the period it was read for is still the period on screen. Driven through the store with
/// the real vendor providers, so each provider's own reading decides the period.
@MainActor
@Suite struct APISpendRetentionTests {
    @Test func aPeriodChangeDuringAFetchReadsTheLatestSelectionOnce() async {
        let source = HeldSpend(id: .codex)
        let store = UsageStore(
            providers: [], apiSpendProviders: [source], preferences: preferences(enabling: .openAIAPI)
        )
        let running = Task { await store.refreshAPISpendOnly() }
        await source.waitForFirstRequest()
        for period in [APISpendPeriod.rolling30Days, .currentMonth, .rolling30Days] {
            store.setAPISpendPeriod(period)
            await store.refreshAPISpendOnly()
        }
        await source.resume()
        await running.value

        #expect(await source.periods == [.currentMonth, .rolling30Days])
        #expect(store.apiSpendSnapshot(for: .codex).periodLabel == APISpendPeriod.rolling30Days.label)
        #expect(!store.apiSpendSnapshot(for: .codex).isPending)
    }

    @Test func aBillingCutoffHidesTheCachedTotalAndRejectsAnOlderInFlightTotal() async {
        let cutoff = Date(timeIntervalSince1970: 2_000_000_000)
        let capturedAt = cutoff.addingTimeInterval(-120)
        let clock = SpendTestClock(capturedAt)
        let cached = APISpendSnapshot(
            providerID: .cursor, displayName: "Grok Build on-demand", amount: 12.5, currency: "usd",
            periodLabel: "Cycle", capturedAt: capturedAt, freshness: .live, readPeriod: .billingCycle(endsAt: cutoff)
        )
        let late = APISpendSnapshot(
            providerID: .cursor, displayName: cached.displayName, amount: 18, currency: "usd",
            periodLabel: cached.periodLabel, capturedAt: capturedAt, freshness: .live, readPeriod: cached.readPeriod
        )
        let source = HeldSpend(id: .cursor, first: late)
        let store = UsageStore(
            providers: [], apiSpendProviders: [source], preferences: preferences(enabling: .cursorAPI), now: { clock.now }
        )
        store.seedCapturedDemo(results: [:], spend: [cached], at: capturedAt)
        #expect(store.apiSpendSnapshot(for: .cursor).amount == 12.5)
        let running = Task { await store.refreshAPISpendOnly() }
        await source.waitForFirstRequest()
        clock.set(cutoff)
        #expect(store.apiSpendSnapshot(for: .cursor).amount == nil)

        await source.resume()
        await running.value
        #expect(store.apiSpendSnapshots[.cursor]?.amount == 12.5)
        #expect(store.apiSpendSnapshot(for: .cursor).amount == nil)
    }

    private func preferences(enabling surface: UsageSurface) -> Preferences {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: surface)
        return preferences
    }

    private func credentials(_ provider: APIKeyProvider) -> CredentialStore {
        CredentialStore(
            apiKeyStore: MockAPIKeyStore(keys: [provider: "key"])
        )
    }

    /// A local wall-clock time, because "Current month" starts at local midnight.
    private func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static let openAI512 = #"{"data":[{"results":[{"amount":{"value":512,"currency":"usd"}}]}],"has_more":false}"#
    private static let anthropic512 = #"{"data":[{"results":[{"amount":"51200","currency":"USD"}]}],"has_more":false}"#
    private static let networkDown: Result<HTTPResult, FailureReason> = .failure(.transient("offline"))

    // MARK: - Case 1: the month turns while fetches fail

    @Test func aNovemberTotalIsNotKeptUnderDecemberWhenDecemberFetchesFail() async {
        let clock = SpendTestClock(local(2026, 11, 30, 23, 50))
        let fetcher = MockFetcher(status: 200, body: Self.openAI512)
        let store = UsageStore(
            providers: [],
            apiSpendProviders: [OpenAIAPISpendProvider(credentials: credentials(.openAI), http: fetcher, now: { clock.now })],
            preferences: preferences(enabling: .openAIAPI),
            now: { clock.now }
        )

        await store.refreshAPISpendOnly()
        #expect(store.apiSpendSnapshot(for: .codex).amount == 512)

        clock.set(local(2026, 12, 1, 0, 10))
        fetcher.responses = [Self.networkDown]
        await store.refreshAPISpendOnly()

        let row = store.apiSpendSnapshot(for: .codex)
        #expect(row.amount == nil)
        #expect(row.freshness == .stale(.transient("offline")))
    }

    @Test func aFailureInsideTheSameMonthStillKeepsTheTotal() async {
        let clock = SpendTestClock(local(2026, 11, 30, 23, 50))
        let fetcher = MockFetcher(status: 200, body: Self.openAI512)
        let store = UsageStore(
            providers: [],
            apiSpendProviders: [OpenAIAPISpendProvider(credentials: credentials(.openAI), http: fetcher, now: { clock.now })],
            preferences: preferences(enabling: .openAIAPI),
            now: { clock.now }
        )

        await store.refreshAPISpendOnly()
        clock.set(local(2026, 11, 30, 23, 58))
        fetcher.responses = [Self.networkDown]
        await store.refreshAPISpendOnly()

        let row = store.apiSpendSnapshot(for: .codex)
        #expect(row.amount == 512)
        #expect(row.freshness == .stale(.transient("offline")))
    }

    @Test func anthropicDropsLastMonthsTotalAtTheMonthTurnToo() async {
        let clock = SpendTestClock(local(2026, 11, 30, 23, 50))
        let fetcher = MockFetcher(status: 200, body: Self.anthropic512)
        let store = UsageStore(
            providers: [],
            apiSpendProviders: [AnthropicAPISpendProvider(credentials: credentials(.anthropic), http: fetcher, now: { clock.now })],
            preferences: preferences(enabling: .anthropicAPI),
            now: { clock.now }
        )

        await store.refreshAPISpendOnly()
        #expect(store.apiSpendSnapshot(for: .claude).amount == 512)

        clock.set(local(2026, 12, 1, 0, 10))
        fetcher.responses = [Self.networkDown]
        await store.refreshAPISpendOnly()

        #expect(store.apiSpendSnapshot(for: .claude).amount == nil)
    }

    // MARK: - Case 2: the user switches period and the new period's fetch fails

    @Test func switchingToLast30DaysDoesNotKeepTheCurrentMonthTotal() async {
        let clock = SpendTestClock(local(2026, 11, 20, 12, 0))
        let fetcher = MockFetcher(status: 200, body: Self.anthropic512)
        let prefs = preferences(enabling: .anthropicAPI)
        let store = UsageStore(
            providers: [],
            apiSpendProviders: [AnthropicAPISpendProvider(credentials: credentials(.anthropic), http: fetcher, now: { clock.now })],
            preferences: prefs,
            now: { clock.now }
        )

        await store.refreshAPISpendOnly()
        #expect(store.apiSpendSnapshot(for: .claude).amount == 512)

        store.setAPISpendPeriod(.rolling30Days)
        #expect(store.apiSpendSnapshot(for: .claude).isPending)
        fetcher.responses = [Self.networkDown]
        await store.refreshAPISpendOnly()

        let row = store.apiSpendSnapshot(for: .claude)
        #expect(row.amount == nil)
        #expect(row.periodLabel == APISpendPeriod.rolling30Days.label)
    }

    @Test func switchingBackToCurrentMonthDoesNotKeepTheLast30DaysTotal() async {
        let clock = SpendTestClock(local(2026, 11, 20, 12, 0))
        let fetcher = MockFetcher(status: 200, body: Self.openAI512)
        let prefs = preferences(enabling: .openAIAPI)
        prefs.apiSpendPeriod = .rolling30Days
        let store = UsageStore(
            providers: [],
            apiSpendProviders: [OpenAIAPISpendProvider(credentials: credentials(.openAI), http: fetcher, now: { clock.now })],
            preferences: prefs,
            now: { clock.now }
        )

        await store.refreshAPISpendOnly()
        #expect(store.apiSpendSnapshot(for: .codex).amount == 512)

        store.setAPISpendPeriod(.currentMonth)
        fetcher.responses = [Self.networkDown]
        await store.refreshAPISpendOnly()

        #expect(store.apiSpendSnapshot(for: .codex).amount == nil)
    }

    @Test func last30DaysKeepsItsTotalAcrossAMonthTurn() async {
        let clock = SpendTestClock(local(2026, 11, 30, 23, 50))
        let fetcher = MockFetcher(status: 200, body: Self.openAI512)
        let prefs = preferences(enabling: .openAIAPI)
        prefs.apiSpendPeriod = .rolling30Days
        let store = UsageStore(
            providers: [],
            apiSpendProviders: [OpenAIAPISpendProvider(credentials: credentials(.openAI), http: fetcher, now: { clock.now })],
            preferences: prefs,
            now: { clock.now }
        )

        await store.refreshAPISpendOnly()
        clock.set(local(2026, 12, 1, 0, 10))
        fetcher.responses = [Self.networkDown]
        await store.refreshAPISpendOnly()

        // A rolling window has no boundary to cross: it is the same period, still kept.
        #expect(store.apiSpendSnapshot(for: .codex).amount == 512)
    }

    // MARK: - Balance and vendor billing cycles

    @Test func anXAIBalanceIsStillKeptAcrossAMonthTurnAndAPeriodSwitch() async {
        let clock = SpendTestClock(local(2026, 11, 30, 23, 50))
        let fetcher = MockFetcher([
            .success(HTTPResult(status: 200, body: Data(#"{"scope":"SCOPE_TEAM","scopeId":"team-123"}"#.utf8))),
            .success(HTTPResult(status: 200, body: Data(#"{"total":{"val":"-4210"}}"#.utf8))),
        ])
        let store = UsageStore(
            providers: [],
            apiSpendProviders: [XAIAPISpendProvider(credentials: credentials(.xAI), http: fetcher, now: { clock.now })],
            preferences: preferences(enabling: .xaiAPI),
            now: { clock.now }
        )

        await store.refreshAPISpendOnly()
        #expect(store.apiSpendSnapshot(for: .grok).amount == 42.10)

        clock.set(local(2026, 12, 1, 0, 10))
        store.setAPISpendPeriod(.rolling30Days)
        fetcher.responses = [Self.networkDown]
        await store.refreshAPISpendOnly()

        let row = store.apiSpendSnapshot(for: .grok)
        #expect(row.kind == .balance)
        #expect(row.amount == 42.10)
        #expect(row.freshness == .stale(.transient("offline")))
    }

    @Test func cursorOnDemandIsKeptInsideItsCycleAndDroppedOnceTheCycleTurns() async {
        let panel = """
        Usage • Pro+ Resets Sep 1
        Monthly plan and on-demand usage
        Included 1% used
        On-Demand $12.50 / $100.00
        """
        let clock = SpendTestClock(ISO8601DateFormatter().date(from: "2026-08-10T12:00:00Z")!)
        let results = SpendTestCursorResults([.panel(panel), .transientCapture])
        let store = UsageStore(
            providers: [],
            apiSpendProviders: [CursorOnDemandSpendProvider(source: SpendTestCursorSource(results: results), now: { clock.now })],
            preferences: preferences(enabling: .cursorAPI),
            now: { clock.now }
        )

        await store.refreshAPISpendOnly()
        #expect(store.apiSpendSnapshot(for: .cursor).amount == 12.5)

        clock.set(ISO8601DateFormatter().date(from: "2026-08-25T12:00:00Z")!)
        await store.refreshAPISpendOnly()
        #expect(store.apiSpendSnapshot(for: .cursor).amount == 12.5)

        clock.set(ISO8601DateFormatter().date(from: "2026-09-02T12:00:00Z")!)
        await store.refreshAPISpendOnly()
        #expect(store.apiSpendSnapshot(for: .cursor).amount == nil)
    }
}
