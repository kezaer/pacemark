import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct ManualResetTests {
    private typealias Outcome = CodexManualResetTransport.Outcome
    private typealias Reply = Result<Outcome, FailureReason>

    @Test(arguments: [
        Reply.success(.nothingToReset), .success(.noCredit),
        .failure(.needsReauth("fixture")), .failure(.providerSetup(.codexAppServerUnsupported)),
    ])
    private func keepsKeyAcrossLostReplyAndClearsItAfterDefinitiveReply(settled: Reply) async throws {
        let consumer = Consumer([.failure(.transient("fixture timeout")), settled, .success(.noCredit)])
        let account = ProviderAccount(id: .primary, providerID: .codex, label: "Main", isBuiltIn: true)
        let store = makeStore(accounts: [account], consumer: consumer)
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        await store.useManualReset(offer)
        #expect(store.manualResetFeedback(for: account.key) == "Couldn’t use the reset. Try again.")
        await store.useManualReset(offer)
        await store.useManualReset(offer)
        let keys = await consumer.keys
        try #require(keys.count == 3)
        #expect(keys[0] == keys[1])
        #expect(keys[1] != keys[2])
    }

    @Test func sameAccountCannotSendTwiceAndAttachedHomeIsReadOnly() async throws {
        let consumer = Consumer([.success(.noCredit)])
        consumer.gate.suspendNextFetch()
        let main = ProviderAccount(id: .primary, providerID: .codex, label: "Main", isBuiltIn: true)
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/attached"))
        let attached = ProviderAccount(borrowing: .init(path: path, source: .manual), providerID: .codex, label: "Attached")
        let owned = ProviderAccount(id: AccountID("owned"), providerID: .codex, label: "Work")
        let store = makeStore(accounts: [main, attached, owned], consumer: consumer)
        #expect(store.manualResetStatus(for: attached.key) == nil)
        #expect(store.manualResetStatus(for: owned.key) != nil)
        guard case .available(let offer) = store.manualResetStatus(for: main.key) else {
            Issue.record("Missing reset offer")
            return
        }
        let first = Task { await store.useManualReset(offer) }
        await consumer.gate.waitUntilStarted()
        #expect(store.manualResetStatus(for: main.key) == .using)
        await store.useManualReset(offer)
        #expect(await consumer.keys.count == 1)
        consumer.gate.release()
        await first.value
        #expect(store.manualResetFeedback(for: main.key) == "No resets left")
        #expect(store.manualResetStatus(for: main.key) == .available(offer))
    }

    @Test(arguments: [
        (Reply.success(.reset), nil),
        (.success(.alreadyRedeemed), nil),
        (.success(.nothingToReset), "No limit to refill right now"),
        (.success(.noCredit), "No resets left"),
        (.failure(.providerSetup(.codexAppServerUnsupported)), "Update Codex to use resets."),
        (.failure(.needsReauth("fixture")), "Couldn’t use the reset. Try again."),
    ] as [(Reply, String?)])
    private func outcomesUseInlineCopyOnlyWhenNeeded(reply: Reply, message: String?) {
        #expect(UsageStore.manualResetMessage(reply) == message)
    }

    @Test func refreshRetriesTheReadingBeforePostingTheResetCallout() async throws {
        let account = ProviderAccount(id: .primary, providerID: .codex, label: "Main", isBuiltIn: true)
        let consumer = Consumer([.success(.reset)])
        let defaults = DemoMemoryDefaults()
        let poster = RecordingNotificationPoster()
        let notifications = NotificationCoordinator(poster: poster, defaults: defaults)
        let checkedAt = Date.now
        let reading = Self.reading(capturedAt: checkedAt)
        let provider = RefreshFixture(reading: Self.reading(capturedAt: checkedAt.addingTimeInterval(1)))
        let store = makeStore(accounts: [account], consumer: consumer, providers: [provider],
                              notificationCoordinator: notifications, reading: reading)
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        await store.useManualReset(offer)
        await notifications.waitForPendingPosts()
        #expect(await provider.fetches == 2)
        #expect(store.snapshot(for: account.key).capturedAt != reading.capturedAt)
        let calls = poster.posted.filter { $0.calloutText == "Used a reset" }
        #expect(calls.map { $0.target?.account } == [account.key])
    }

    private func makeStore(
        accounts: [ProviderAccount], consumer: Consumer, providers: [any UsageProvider] = [],
        notificationCoordinator: NotificationCoordinator? = nil, reading: UsageSnapshot = Self.reading()
    ) -> UsageStore {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        prefs.setSurfaceEnabled(true, for: .codexSubscription)
        let fixtures = accounts.map { account in
            providers.first { $0.accountKey == account.key } ?? DemoUsageProvider(
                id: .codex, displayName: "Codex", snapshot: reading, accountID: account.id
            )
        }
        let store = UsageStore(providers: fixtures, preferences: prefs, accounts: accounts,
                               notificationCoordinator: notificationCoordinator,
                               consumeManualReset: { _, key in await consumer.consume(key) })
        for account in accounts {
            _ = store.schedulerMerge(key: account.key, result: .init(snapshot: reading), attachmentGeneration: 0)
        }
        return store
    }

    private nonisolated static func reading(capturedAt: Date = .now) -> UsageSnapshot {
        UsageSnapshot(providerID: .codex, windows: DemoFixture.codexSnapshot.windows, planLabel: "Pro", bankedResets: 2,
                      capturedAt: capturedAt, freshness: .live)
    }

    private actor Consumer {
        nonisolated let gate = FetchGate()
        var keys: [UUID] = []
        var replies: [Reply]

        init(_ replies: [Reply]) { self.replies = replies }

        func consume(_ key: UUID) async -> Reply {
            keys.append(key)
            await gate.enter()
            return replies.removeFirst()
        }
    }

    private actor RefreshFixture: UsageProvider {
        let id = ProviderID.codex
        let displayName = "Codex"
        let reading: UsageSnapshot
        private(set) var fetches = 0

        init(reading: UsageSnapshot) { self.reading = reading }

        func fetchSnapshot() async -> UsageSnapshot {
            fetches += 1
            if fetches == 1 { return .stale(for: .codex, reason: .transient("Fixture read failed")) }
            return reading
        }
    }
}
