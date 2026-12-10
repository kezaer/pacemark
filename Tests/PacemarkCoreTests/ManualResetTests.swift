import Foundation
import Synchronization
import Testing
@testable import PacemarkCore

@MainActor
struct ManualResetTests {
    private typealias Outcome = CodexManualResetTransport.Outcome
    private typealias Reply = Result<Outcome, FailureReason>

    @Test(arguments: [
        Reply.success(.reset), .success(.alreadyRedeemed), .success(.nothingToReset), .success(.noCredit),
        .failure(.needsReauth("fixture")), .failure(.providerSetup(.codexAppServerUnsupported)),
    ])
    private func keepsKeyAcrossLostReplyAndClearsItAfterDefinitiveReply(settled: Reply) async throws {
        let consumer = Consumer([.failure(.transient("fixture timeout")), settled, .success(.noCredit)])
        let account = ProviderAccount(id: .primary, providerID: .codex, label: "Main", isBuiltIn: true)
        let now = Date.now
        let provider = RefreshFixture(reading: Self.reading(capturedAt: now.addingTimeInterval(1)), failsFirst: false)
        let store = makeStore(accounts: [account], consumer: consumer, providers: [provider],
                              reading: Self.reading(capturedAt: now))
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        await store.useManualReset(offer)
        #expect(store.manualResetFeedback(for: account.key) == "Couldn’t use the reset. Try again.")
        let refresh = await store.useManualReset(offer, refreshBudget: .seconds(90))
        await refresh?.value
        await store.useManualReset(offer)
        let keys = await consumer.keys
        try #require(keys.count == 3)
        #expect(keys[0] == keys[1])
        #expect(keys[1] != keys[2])
    }

    @Test(arguments: [nil, .manual, .t3Instance(instanceID: "100", displayName: "100")] as [BorrowedHomeSource?])
    func sameAccountCannotSendTwice(source: BorrowedHomeSource?) async throws {
        let consumer = Consumer([.success(.noCredit)])
        consumer.gate.suspendNextFetch()
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/attached"))
        let account = source.map {
            ProviderAccount(borrowing: .init(path: path, source: $0), providerID: .codex, label: "Attached")
        } ?? .builtIn(for: .codex)
        let owned = ProviderAccount(id: AccountID("owned"), providerID: .codex, label: "Work")
        let claude = ProviderAccount.builtIn(for: .claude)
        let store = makeStore(accounts: [account, owned, claude], consumer: consumer)
        #expect(store.snapshot(for: claude.key).bankedResets == 2)
        #expect(store.manualResetStatus(for: claude.key) == nil)
        #expect(store.manualResetStatus(for: owned.key) != nil)
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        let first = Task { await store.useManualReset(offer) }
        await consumer.gate.waitUntilStarted()
        #expect(store.manualResetStatus(for: account.key) == .using)
        await store.useManualReset(offer)
        #expect(await consumer.keys.count == 1)
        consumer.gate.release()
        await first.value
        #expect(store.manualResetFeedback(for: account.key) == "No resets left")
        #expect(store.manualResetStatus(for: account.key) == .available(offer))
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

    @Test(arguments: [Outcome.reset, .alreadyRedeemed, .nothingToReset, .noCredit])
    private func replyEndsTheSpinnerAndShowsFeedbackWhileUsageIsStillRefreshing(outcome: Outcome) async throws {
        let reply = Reply.success(outcome)
        let usedReset = outcome == .reset || outcome == .alreadyRedeemed
        let account = ProviderAccount(id: .primary, providerID: .codex, label: "Main", isBuiltIn: true)
        let consumer = Consumer([reply, .success(.noCredit)])
        consumer.gate.suspendNextFetch()
        let defaults = DemoMemoryDefaults()
        let poster = RecordingNotificationPoster()
        let notifications = NotificationCoordinator(poster: poster, defaults: defaults)
        let checkedAt = Date.now
        let reading = Self.reading(capturedAt: checkedAt)
        let provider = RefreshFixture(reading: Self.reading(capturedAt: checkedAt.addingTimeInterval(1)), failsFirst: usedReset)
        provider.gate.suspendNextFetch()
        let store = makeStore(accounts: [account], consumer: consumer, providers: [provider],
                              notificationCoordinator: notifications, reading: reading)
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        let start = ContinuousClock.now
        let budget: Duration = .seconds(300)
        let action = Task {
            await store.useManualReset(offer, refreshBudget: budget, now: { start }, sleepUntil: { deadline in
                // Keep the budget timer parked and make the stale-reading retry immediate.
                if deadline == start + budget { try await Task.sleep(until: deadline, clock: .continuous) }
            })
        }
        await consumer.gate.waitUntilStarted()
        #expect(store.manualResetStatus(for: account.key) == .using)
        consumer.gate.release()
        let refresh = try #require(await action.value)
        await provider.gate.waitUntilStarted()
        #expect(store.manualResetStatus(for: account.key) == (usedReset ? .updating : .available(offer)))
        #expect(store.manualResetFeedback(for: account.key) == UsageStore.manualResetMessage(reply))
        #expect(store.snapshot(for: account.key).capturedAt == reading.capturedAt)
        await notifications.waitForPendingPosts()
        let calls = poster.posted.filter { $0.calloutText == "Used a reset" }
        #expect(calls.map { $0.target?.account } == (usedReset ? [account.key] : []))
        if usedReset {
            store.clearManualResetFeedback()
            #expect(store.manualResetStatus(for: account.key) == .updating)
            let secondRefresh = await store.useManualReset(offer, refreshBudget: .seconds(90))
            #expect(secondRefresh == nil)
            #expect(await consumer.keys.count == 1)
        }
        provider.gate.release()
        await refresh.value
        #expect(await provider.fetches == (usedReset ? 2 : 1))
        #expect(store.snapshot(for: account.key).capturedAt != reading.capturedAt)
        #expect(store.manualResetStatus(for: account.key) == .available(offer))
        #expect(store.manualResetFeedback(for: account.key) == UsageStore.manualResetMessage(reply))
    }

    @Test(arguments: [FailureReason.transient("Fixture reply lost"), .needsReauth("Fixture auth expired"),
                      .providerSetup(.codexAppServerUnsupported)])
    func consumeFailuresKeepTheirFeedbackWithoutRefreshing(reason: FailureReason) async {
        let account = ProviderAccount.builtIn(for: .codex)
        let provider = RefreshFixture(reading: Self.reading())
        let store = makeStore(accounts: [account], consumer: Consumer([.failure(reason)]), providers: [provider])
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        let refresh = await store.useManualReset(offer, refreshBudget: .seconds(90))
        await refresh?.value
        #expect(refresh == nil)
        #expect(await provider.fetches == 0)
        #expect(await provider.invalidations == 0)
        #expect(store.manualResetStatus(for: account.key) == .available(offer))
        #expect(store.manualResetFeedback(for: account.key) == UsageStore.manualResetMessage(.failure(reason)))
    }

    @Test func refreshBudgetReenablesTheChipEvenWhenCacheInvalidationStalls() async throws {
        let account = ProviderAccount.builtIn(for: .codex)
        let provider = RefreshFixture(reading: Self.reading())
        provider.invalidationGate.suspendNextFetch()
        defer { provider.invalidationGate.release() }
        let store = makeStore(accounts: [account], consumer: Consumer([.success(.reset)]), providers: [provider])
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        let budget: Duration = .seconds(300)
        let clock = Mutex(ContinuousClock.now)
        let timer = FetchGate()
        timer.suspendNextFetch()
        defer { timer.release() }
        let refresh = try #require(await store.useManualReset(offer, refreshBudget: budget,
            now: { clock.withLock { $0 } }, sleepUntil: { _ in await timer.enter() }))
        #expect(store.manualResetStatus(for: account.key) == .updating)
        await provider.invalidationGate.waitUntilStarted()
        clock.withLock { $0 += budget }
        timer.release()
        let deadline = ContinuousClock.now + .seconds(60)
        while store.manualResetStatus(for: account.key) == .updating && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.manualResetStatus(for: account.key) == .available(offer))
        provider.invalidationGate.release()
        await refresh.value
        #expect(await provider.fetches == 0)
    }

    @Test func aFreshZeroBalanceRemovesTheChipAndItsFeedback() async {
        let account = ProviderAccount.builtIn(for: .codex)
        let provider = RefreshFixture(reading: Self.reading(count: 0), failsFirst: false)
        let store = makeStore(accounts: [account], consumer: Consumer([.success(.noCredit)]), providers: [provider])
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        let refresh = await store.useManualReset(offer, refreshBudget: .seconds(90))
        await refresh?.value
        #expect(await provider.fetches == 1)
        #expect(store.snapshot(for: account.key).bankedResets == 0)
        #expect(store.manualResetStatus(for: account.key) == nil)
        #expect(store.manualResetFeedback(for: account.key) == nil)
    }

    @Test(arguments: ["count", "no chip", "signed out", "hidden chip", "popover closed"])
    func feedbackClearsWithItsPresentationAndKeepsAnAmbiguousKey(change: String) async throws {
        let consumer = Consumer(Array(repeating: .failure(.transient("Fixture timeout")), count: 2))
        let account = ProviderAccount.builtIn(for: .codex)
        let store = makeStore(accounts: [account], consumer: consumer)
        let snapshot = store.snapshot(for: account.key)
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        await store.useManualReset(offer)
        #expect(store.manualResetFeedback(for: account.key) != nil)
        switch change {
        case "count", "no chip":
            _ = store.schedulerMerge(key: account.key, result: .init(snapshot: Self.reading(count: change == "count" ? 1 : 0)),
                                     attachmentGeneration: 0)
        case "signed out":
            let signedOut = UsageSnapshot.stale(for: .codex, reason: .notLoggedIn("Fixture signed out"))
            _ = store.schedulerMerge(key: account.key, result: .init(snapshot: signedOut), attachmentGeneration: 0)
        case "hidden chip": store.clearManualResetFeedback(except: [.init(providerID: .codex, accountID: AccountID("other"))])
        default: store.clearManualResetFeedback()
        }
        #expect(store.manualResetFeedback(for: account.key) == nil)
        _ = store.schedulerMerge(key: account.key, result: .init(snapshot: snapshot), attachmentGeneration: 0)
        #expect(store.manualResetFeedback(for: account.key) == nil)
        await store.useManualReset(offer)
        let keys = await consumer.keys
        #expect(keys.count == 2 && keys.first == keys.last)
    }

    @Test func closingThePopoverDuringConsumeSuppressesLateFeedback() async throws {
        let consumer = Consumer([.failure(.transient("Fixture timeout"))])
        consumer.gate.suspendNextFetch()
        let account = ProviderAccount.builtIn(for: .codex)
        let store = makeStore(accounts: [account], consumer: consumer)
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        let action = Task { await store.useManualReset(offer) }
        await consumer.gate.waitUntilStarted()
        store.clearManualResetFeedback()
        consumer.gate.release()
        await action.value
        #expect(store.manualResetFeedback(for: account.key) == nil)
        #expect(store.manualResetStatus(for: account.key) == .available(offer))
    }

    @Test(arguments: [Outcome.reset, .nothingToReset], [false, true])
    private func detachingDuringConsumeDiscardsTheLateOutcome(outcome: Outcome, isT3: Bool) async throws {
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/attached"))
        if isT3 {
            let home = T3CodexHome(instanceID: "100", displayName: "100", path: path, binaryPath: nil)
            _ = T3DiscoveryCache(defaults: defaults).record(.found([home]))
        } else {
            _ = try registry.addBorrowedHome(path, label: "Folder", for: .codex, capacity: 20).get()
        }
        let account = try #require(registry.accounts(for: .codex).first { $0.borrowedHome != nil })
        let consumer = Consumer([.success(outcome)])
        consumer.gate.suspendNextFetch()
        let provider = RefreshFixture(reading: Self.reading(), accountID: account.id)
        let poster = RecordingNotificationPoster()
        let notifications = NotificationCoordinator(poster: poster, defaults: defaults)
        let store = makeStore(accounts: [account], consumer: consumer, providers: [provider],
                              notificationCoordinator: notifications, accountRegistry: registry)
        guard case .available(let offer) = store.manualResetStatus(for: account.key) else {
            Issue.record("Missing reset offer")
            return
        }
        let action = Task { await store.useManualReset(offer) }
        await consumer.gate.waitUntilStarted()
        #expect(store.manualResetStatus(for: account.key) == .using)
        #expect(await store.removeAccount(account.key) == .removed)
        #expect(store.schedulerAttachmentGeneration(for: account.key) != offer.generation)
        consumer.gate.release()
        await action.value
        await store.waitForAccountProbesToFinish()
        await notifications.waitForPendingPosts()

        #expect(await provider.fetches == 0)
        #expect(await provider.invalidations == 0)
        #expect(store.manualResetAttempts[account.key] == nil)
        #expect(store.manualResetFeedback(for: account.key) == nil)
        #expect(store.manualResetStatus(for: account.key) == nil)
        #expect(!poster.posted.contains { $0.calloutText == "Used a reset" })
    }

    @Test(arguments: ["timeout", "withdrawn", "ineligible", "host gone"])
    func queuedRefreshWaitEndsWhenItCannotBeServed(reason: String) async throws {
        let account = ProviderAccount.builtIn(for: .codex)
        let provider = RefreshFixture(reading: Self.reading(), failsFirst: false)
        provider.gate.suspendNextFetch()
        defer { provider.gate.release() }
        var store: UsageStore? = makeStore(accounts: [account], consumer: Consumer([]), providers: [provider])
        let scheduler = try #require(store?.scheduler)
        // The action requests a follow-up behind a probe that started before it.
        scheduler.requestPostAccountAction(account.key)
        await provider.gate.waitUntilStarted()
        let (completions, signal) = AsyncStream.makeStream(of: Bool.self)
        let watchdog = Task.detached {
            do { try await Task.sleep(for: .seconds(60)) }
            catch { return }
            signal.finish()
        }
        defer { watchdog.cancel() }
        let deadline = reason == "timeout" ? ContinuousClock.now + .milliseconds(250) : nil
        scheduler.requestPostAccountAction(account.key, until: deadline) {
            signal.yield($0)
            signal.finish()
        }
        switch reason {
        case "withdrawn": scheduler.withdraw([account.key])
        case "ineligible":
            store?.removingAccounts.insert(account.key)
            provider.gate.release()
        case "host gone": store = nil
        default: break
        }
        var iterator = completions.makeAsyncIterator()
        #expect(await iterator.next() == false, "Expected a scheduler callback before the test watchdog")
        provider.gate.release()
        await scheduler.waitUntilLanesIdle()
    }

    @Test func overlappingResetRefreshesWaitForTheProbeAfterTheNewestAction() async {
        let account = ProviderAccount.builtIn(for: .codex)
        let provider = RefreshFixture(reading: Self.reading(), failsFirst: false)
        provider.gate.suspendNextFetch()
        let store = makeStore(accounts: [account], consumer: Consumer([]), providers: [provider])
        var completions: [Bool] = []
        store.scheduler.requestPostAccountAction(account.key) { completions.append($0) }
        await provider.gate.waitUntilStarted()
        store.scheduler.requestPostAccountAction(account.key) { completions.append($0) }
        #expect(completions.isEmpty)
        provider.gate.release()
        await store.waitForAccountProbesToFinish()
        #expect(await provider.fetches == 2)
        #expect(completions == [true, true])
    }

    @Test func diagnosticsUseFixedNamesForFailuresThatCarryPrivateText() {
        let fixture = "Fixture Name fixture@example.com credit-fixture 1F0D6DBC-2177-42B4-BDB2-A5CA62BE323C"
        let failures: [(FailureReason, String)] = [
            (.transient(fixture), "transient"), (.needsReauth(fixture), "needsReauth"),
            (.scopeDenied(fixture), "scopeDenied"), (.decode(fixture), "decode"), (.notLoggedIn(fixture), "notLoggedIn"),
        ]
        for (failure, label) in failures {
            #expect(CodexResetLog.outcomeLabel(Reply.failure(failure)) == label)
            #expect(CodexResetLog.outcomeLabel(ExpiringResetResult.retry(failure)) == "retry.\(label)")
            #expect(CodexResetLog.outcomeLabel(ExpiringResetResult.unconfirmed(failure)) == "unconfirmed.\(label)")
        }
    }

    private func makeStore(
        accounts: [ProviderAccount], consumer: Consumer, providers: [any UsageProvider] = [],
        notificationCoordinator: NotificationCoordinator? = nil, reading: UsageSnapshot = Self.reading(),
        accountRegistry: AccountRegistry? = nil
    ) -> UsageStore {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        prefs.setSurfaceEnabled(true, for: .codexSubscription)
        prefs.setSurfaceEnabled(true, for: .claudeSubscription)
        let fixtures = accounts.map { account in
            providers.first { $0.accountKey == account.key } ?? DemoUsageProvider(
                id: account.providerID, displayName: account.providerID.displayName, snapshot: reading, accountID: account.id
            )
        }
        let store = UsageStore(providers: fixtures, preferences: prefs, accounts: accounts,
                               accountRegistry: accountRegistry, accountStorage: DemoAccountStorage(),
                               notificationCoordinator: notificationCoordinator,
                               consumeManualReset: { _, key in await consumer.consume(key) })
        for account in accounts {
            let snapshot = account.providerID == .codex ? reading : UsageSnapshot(
                providerID: account.providerID, windows: [], planLabel: nil, bankedResets: 2,
                capturedAt: reading.capturedAt, freshness: .live
            )
            _ = store.schedulerMerge(key: account.key, result: .init(snapshot: snapshot), attachmentGeneration: 0)
        }
        return store
    }

    private nonisolated static func reading(capturedAt: Date = .now, count: Int = 2) -> UsageSnapshot {
        UsageSnapshot(providerID: .codex, windows: DemoFixture.codexSnapshot.windows, planLabel: "Pro", bankedResets: count,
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

    private actor RefreshFixture: UsageProvider, CodexResetDetailsRefreshing {
        let id = ProviderID.codex
        let accountID: AccountID
        let displayName = "Codex"
        let reading: UsageSnapshot
        let failsFirst: Bool
        nonisolated let gate = FetchGate()
        nonisolated let invalidationGate = FetchGate()
        private(set) var fetches = 0
        private(set) var invalidations = 0

        init(reading: UsageSnapshot, failsFirst: Bool = true, accountID: AccountID = .primary) {
            self.reading = reading
            self.failsFirst = failsFirst
            self.accountID = accountID
        }

        func invalidateResetCreditDetails() async {
            invalidations += 1
            await invalidationGate.enter()
        }
        func setResetCreditLead(_ lead: ExpiringResetLeadTime?) async {}

        func fetchSnapshot() async -> UsageSnapshot {
            fetches += 1
            await gate.enter()
            if failsFirst && fetches == 1 { return .stale(for: .codex, reason: .transient("Fixture read failed")) }
            return reading
        }
    }
}
