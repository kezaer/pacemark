import Foundation
import Observation
import Testing
@testable import PacemarkCore

/// U2 of the 2026-09-19 polling plan: the per-lane due-queue through the store's public
/// surface — ordering, priority requests, backoff, the user-only refreshing flag, and
/// provider-scoped dispatch. All providers are doubles; nothing waits on a real clock.
@MainActor
struct AccountProbeSchedulerTests {
    private let reset = Date(timeIntervalSince1970: 3_000_000)
    private let t0 = Date(timeIntervalSince1970: 2_000_000_000)

    private func preferences() -> Preferences {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.pollIntervalMinutes = 5
        return preferences
    }

    /// Wait for observable store state when the test deliberately keeps a probe in flight.
    /// The deadline lets the assertion report a missing update and release the held probe.
    private func waitForObservedState(_ condition: () -> Bool) async {
        let (changes, continuation) = AsyncStream<Void>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(60))
            continuation.finish()
        }
        defer {
            timeout.cancel()
            continuation.finish()
        }
        var iterator = changes.makeAsyncIterator()
        while !withObservationTracking(condition, onChange: { _ = continuation.yield(()) }) {
            guard await iterator.next() != nil else { return }
        }
    }

    /// Called from the doubles' `@Sendable` result closures off the main actor.
    nonisolated private func liveSnapshot(_ id: ProviderID, at capturedAt: Date? = nil) -> UsageSnapshot {
        UsageSnapshot(
            providerID: id,
            windows: [UsageWindow(kind: .fiveHour, utilization: 10, resetsAt: reset)],
            planLabel: nil,
            capturedAt: capturedAt ?? Date(),
            freshness: .live
        )
    }

    // MARK: Ordering (AE1, AE4)

    @Test func primaryIsProbedBeforeAnOverdueExtraInASerialLane() async {
        let order = ProbeOrder()
        let extraID = AccountID("work")
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: .serial("claude-cli"), order: order,
                              result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude)) })
        // Providers listed extra-first so registry order, not array order, must decide.
        let store = UsageStore(
            providers: [extra, primary],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")]
        )

        await store.refreshAll()

        #expect(order.keys.first == primary.accountKey)
        #expect(order.keys.count == 2)
    }

    // MARK: User-requested probe flag

    @Test func setupCheckProbeCarriesTheUserRequestedFlag() async {
        let recorder = UserRequestFlagRecorder()
        let probe = flagRecordingProbe(recorder)
        let store = UsageStore(providers: [probe], preferences: preferences(), accounts: [.builtIn(for: .claude)])

        await store.refreshAccount(probe.accountKey, origin: .setupCheck)

        #expect(recorder.values == [true])
    }

    @Test func fullRefreshProbeCarriesTheUserRequestedFlag() async {
        let recorder = UserRequestFlagRecorder()
        let probe = flagRecordingProbe(recorder)
        let store = UsageStore(providers: [probe], preferences: preferences(), accounts: [.builtIn(for: .claude)])

        await store.refreshAll()

        #expect(recorder.values == [true])
    }

    @Test func timerProbeDoesNotCarryTheUserRequestedFlag() async {
        let recorder = UserRequestFlagRecorder()
        let probe = flagRecordingProbe(recorder)
        let store = UsageStore(providers: [probe], preferences: preferences(), accounts: [.builtIn(for: .claude)])

        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()

        #expect(recorder.values == [false])
    }

    @Test func popoverOpenProbeDoesNotCarryTheUserRequestedFlag() async {
        let clock = MutableDateSource(t0)
        let recorder = UserRequestFlagRecorder()
        let probe = flagRecordingProbe(recorder, clock: clock)
        let store = UsageStore(
            providers: [probe], preferences: preferences(), accounts: [.builtIn(for: .claude)], now: clock.now
        )
        await store.refreshAll()

        clock.set(t0.addingTimeInterval(5 * 60 + 1))
        store.refreshOnPopoverOpen()
        await store.scheduler.waitUntilLanesIdle()

        #expect(recorder.values == [true, false])
    }

    @Test func userRequestForOneAccountLeavesItsTimerSiblingUnflagged() async {
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primaryFlags = UserRequestFlagRecorder()
        let extraFlags = UserRequestFlagRecorder()
        let primary = LaneProbe(
            id: .claude, accountID: .primary, lane: lane, order: order,
            onFetch: { primaryFlags.record(UserRequestedProbeContext.isUserRequested) },
            result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) }
        )
        let extra = LaneProbe(
            id: .claude, accountID: extraID, lane: lane, order: order,
            onFetch: { extraFlags.record(UserRequestedProbeContext.isUserRequested) },
            result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) }
        )
        primary.suspendNextFetch()
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")],
            now: clock.now
        )

        store.dispatchDueNow()
        await primary.waitUntilStarted()
        store.refreshAccountNow(extra.accountKey, origin: .setupCheck)
        primary.release()
        await store.scheduler.waitUntilLanesIdle()

        #expect(primaryFlags.values == [false])
        #expect(extraFlags.values == [true])
    }

    @Test(arguments: [true, false])
    func userRequestDuringATimerProbeGetsAFreshProbeOnlyFromACachingProvider(reusesCache: Bool) async {
        let recorder = UserRequestFlagRecorder()
        let probe = LaneProbe(
            id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder(),
            reusesCachedStatusOnTimerProbes: reusesCache,
            onFetch: { recorder.record(UserRequestedProbeContext.isUserRequested) },
            result: { .init(snapshot: self.liveSnapshot(.claude)) }
        )
        probe.suspendNextFetch()
        let store = UsageStore(providers: [probe], preferences: preferences(), accounts: [.builtIn(for: .claude)])

        store.dispatchDueNow()
        await probe.waitUntilStarted()
        store.refreshAccountNow(probe.accountKey, origin: .accountAction)
        probe.release()
        await store.scheduler.waitUntilLanesIdle()

        #expect(recorder.values == (reusesCache ? [false, true] : [false]))
    }

    /// A provider can tell a full refresh from an account's own action or a setup check.
    @Test func theProbeSeesWhichOriginsAskedForIt() async {
        let recorder = OriginRecorder()
        let probe = LaneProbe(
            id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder(),
            onFetch: { recorder.record(UserRequestedProbeContext.origins) },
            result: { .init(snapshot: self.liveSnapshot(.claude)) }
        )
        let store = UsageStore(providers: [probe], preferences: preferences(), accounts: [.builtIn(for: .claude)])

        await store.refreshAll()
        await store.refreshAccount(probe.accountKey, origin: .accountAction)
        await store.refreshAccount(probe.accountKey, origin: .setupCheck)

        #expect(recorder.values == [[.fullRefresh], [.accountAction], [.setupCheck]])
    }

    nonisolated private func flagRecordingProbe(
        _ recorder: UserRequestFlagRecorder,
        clock: MutableDateSource? = nil
    ) -> LaneProbe {
        LaneProbe(
            id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder(),
            onFetch: { recorder.record(UserRequestedProbeContext.isUserRequested) },
            result: { .init(snapshot: self.liveSnapshot(.claude, at: clock?.now())) }
        )
    }

    @Test func priorityRequestIsServedRightAfterTheInFlightProbe() async {
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let ids = ["a", "b", "c"].map(AccountID.init)
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude)) })
        primary.suspendNextFetch()
        let extras = ids.map { id in
            LaneProbe(id: .claude, accountID: id, lane: lane, order: order,
                      result: { .init(snapshot: self.liveSnapshot(.claude)) })
        }
        let accounts: [ProviderAccount] = [.builtIn(for: .claude)]
            + ids.map { ProviderAccount(id: $0, providerID: .claude, label: $0.raw) }
        let store = UsageStore(providers: [primary] + extras, preferences: preferences(), accounts: accounts)

        let refresh = Task { await store.refreshAll() }
        await primary.waitUntilStarted()
        let requested = AccountKey(providerID: .claude, accountID: ids[2])
        store.refreshAccountNow(requested)
        primary.release()
        await refresh.value

        #expect(order.keys.first == primary.accountKey)
        #expect(order.keys.dropFirst().first == requested)
        #expect(order.keys.count == 4)
    }

    @Test func latestPriorityLocatorGenerationCrossesTheSchedulerTaskHop() async {
        let order = ProbeOrder()
        let generations = LocatorGenerationRecorder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primary = LaneProbe(
            id: .claude,
            accountID: .primary,
            lane: lane,
            order: order,
            result: { .init(snapshot: self.liveSnapshot(.claude)) }
        )
        primary.suspendNextFetch()
        let extra = LaneProbe(
            id: .claude,
            accountID: extraID,
            lane: lane,
            order: order,
            onFetch: { generations.record(CLIExecutableRefreshContext.generation) },
            result: { .init(snapshot: self.liveSnapshot(.claude)) }
        )
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [
                .builtIn(for: .claude),
                ProviderAccount(id: extraID, providerID: .claude, label: "Work"),
            ]
        )

        let fleet = Task { await store.refreshAll() }
        await primary.waitUntilStarted()
        let first = UUID()
        let latest = UUID()
        CLIExecutableRefreshContext.$generation.withValue(first) {
            store.refreshAccountNow(extra.accountKey)
        }
        CLIExecutableRefreshContext.$generation.withValue(latest) {
            store.refreshAccountNow(extra.accountKey)
        }
        primary.release()
        await fleet.value

        #expect(extra.fetchCount == 1)
        #expect(generations.values == [latest])
    }

    // MARK: Concurrent lane and backoff (AE8)

    @Test func repeatedPopoverOpensDoNotStarveOverdueSiblingsBehindTheGate() async {
        let clock = MutableDateSource(t0)
        let prefs = preferences()
        prefs.pollIntervalMinutes = 2
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let accounts = [.builtIn(for: .claude)] + (1..<20).map {
            ProviderAccount(id: AccountID("account-\($0)"), providerID: .claude, label: "Account \($0)")
        }
        let providers = accounts.map { account in
            LaneProbe(id: .claude, accountID: account.id, lane: lane, order: order,
                      onFetch: { clock.set(clock.now().addingTimeInterval(20)) }) {
                .init(snapshot: self.liveSnapshot(.claude, at: clock.now()))
            }
        }
        let store = UsageStore(providers: providers, preferences: prefs, accounts: accounts, now: clock.now)
        await store.refreshAll()

        // Each pass runs the real lane gate against the simulated clock. Other accounts
        // must keep their place while the earlier registered accounts become overdue again.
        for _ in 0..<40 {
            clock.set(clock.now().addingTimeInterval(60))
            store.refreshOnPopoverOpen()
            await store.scheduler.waitUntilLanesIdle()
        }
        #expect(providers.allSatisfy { $0.fetchCount > 1 })
    }

    @Test func aSignedOutExtraKeepsItsTimerTurnsUnderContinuousFreshnessRequests() async throws {
        let clock = MutableDateSource(t0)
        let prefs = preferences()
        prefs.pollIntervalMinutes = 2
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let accounts = [.builtIn(for: .claude)] + (1..<20).map {
            ProviderAccount(id: AccountID("account-\($0)"), providerID: .claude, label: "Account \($0)")
        }
        let extra = try #require(accounts.last)
        let opensStart = t0.addingTimeInterval(20 * 20)
        let signsInAt = opensStart.addingTimeInterval(120 * 60)
        let providers = accounts.map { account in
            LaneProbe(id: .claude, accountID: account.id, lane: lane, order: order,
                      onFetch: { clock.set(clock.now().addingTimeInterval(20)) }) {
                if account.key == extra.key, clock.now() < signsInAt {
                    return .init(snapshot: .stale(for: .claude, reason: .providerSetup(.claudeLoginRequired)))
                }
                return .init(snapshot: self.liveSnapshot(.claude, at: clock.now()))
            }
        }
        let signedOut = try #require(providers.last)
        let store = UsageStore(providers: providers, preferences: prefs, accounts: accounts, now: clock.now)
        await store.refreshAll()
        #expect(signedOut.fetchCount == 1)

        var previousCount = signedOut.fetchCount
        for minute in 1...240 {
            clock.set(max(clock.now(), opensStart.addingTimeInterval(Double(minute * 60))))
            store.refreshOnPopoverOpen()
            await store.scheduler.waitUntilLanesIdle()
            if minute.isMultiple(of: 30), minute < 120 {
                #expect(signedOut.fetchCount > previousCount, "No timer turn in the half hour ending at minute \(minute)")
                previousCount = signedOut.fetchCount
            }
            if minute == 140 {
                #expect(store.snapshot(for: extra.key).freshness == .live)
            }
        }
        #expect(store.snapshot(for: extra.key).freshness == .live)
    }

    @Test func accountResetGivesTheNewLoginItsOwnQuickRetry() async {
        let clock = MutableDateSource(t0)
        let failed = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder()) {
            .init(snapshot: .stale(for: .claude, reason: .transient("offline")))
        }
        let store = UsageStore(providers: [failed], preferences: preferences(), now: clock.now)
        await store.refreshAll()
        #expect(store.scheduler.wakeDelay() == 30)

        clock.set(t0.addingTimeInterval(10))
        store.invalidateUsageForAccountReset(failed.accountKey)
        await store.refreshAccount(failed.accountKey)
        #expect(failed.fetchCount == 2)
        #expect(store.scheduler.wakeDelay() == 30)

        clock.set(t0.addingTimeInterval(40))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 3)
    }

    @Test func accountResetRearmsARecoveryTriggerSpentByThePreviousLogin() async {
        let clock = MutableDateSource(t0)
        let failed = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder()) {
            .init(snapshot: .stale(for: .claude, reason: .transient("offline")))
        }
        let store = UsageStore(providers: [failed], preferences: preferences(), now: clock.now)
        await store.refreshAll()

        clock.set(t0.addingTimeInterval(30))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        clock.set(t0.addingTimeInterval(60))
        store.networkDidRestore()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 3)

        clock.set(t0.addingTimeInterval(70))
        store.invalidateUsageForAccountReset(failed.accountKey)
        await store.refreshAccount(failed.accountKey)
        clock.set(t0.addingTimeInterval(100))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 5)

        clock.set(t0.addingTimeInterval(130))
        store.networkDidRestore()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 6)
    }

    @Test func transientFailureRetriesShortlyAfterTheProbeFinishes() async {
        let clock = MutableDateSource(t0)
        let failUntil = t0.addingTimeInterval(80)
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder()) {
            clock.now() < failUntil
                ? .init(snapshot: .stale(for: .claude, reason: .transient("retry")))
                : .init(snapshot: self.liveSnapshot(.claude, at: clock.now()))
        }
        let store = UsageStore(providers: [provider], preferences: preferences(), now: clock.now)
        provider.suspendNextFetch()
        store.dispatchDueNow()
        await provider.waitUntilStarted()
        clock.set(t0.addingTimeInterval(50))
        provider.release()
        await store.scheduler.waitUntilLanesIdle()

        #expect(store.scheduler.wakeDelay() == 30)
        clock.set(t0.addingTimeInterval(79))
        store.dispatchDueNow()
        #expect(store.scheduler.allLanesIdle)
        clock.set(failUntil)
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 2)
        #expect(store.snapshot(for: provider.accountKey).freshness == .live)
    }

    @Test func openingPopoverCanRecoverTheOnlyStaleRowDuringBackoff() async {
        let clock = MutableDateSource(t0)
        let date = t0
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder()) {
            let elapsed = clock.now().timeIntervalSince(date)
            if (300..<360).contains(elapsed) {
                return .init(snapshot: .stale(for: .claude, reason: .providerSetup(.claudeTransientCapture)))
            }
            return .init(snapshot: UsageSnapshot(
                providerID: .claude,
                windows: [UsageWindow(kind: .weekly, utilization: 45, resetsAt: date.addingTimeInterval(86_400))],
                planLabel: nil, capturedAt: clock.now(), freshness: .live
            ))
        }
        let store = UsageStore(providers: [provider], preferences: preferences(), now: clock.now)
        await store.refreshAll()
        for elapsed: TimeInterval in [300, 330] {
            clock.set(t0.addingTimeInterval(elapsed))
            store.dispatchDueNow()
            await store.scheduler.waitUntilLanesIdle()
        }
        #expect(store.snapshot(for: provider.accountKey).capturedAt == t0)
        #expect(store.snapshot(for: provider.accountKey).freshness == .stale(.providerSetup(.claudeTransientCapture)))

        clock.set(t0.addingTimeInterval(360))
        store.refreshOnPopoverOpen()
        store.refreshOnPopoverOpen()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 4)
        #expect(store.snapshot(for: provider.accountKey).freshness == .live)
        #expect(!store.isRefreshing)
    }

    // P13
    @Test(arguments: [PollFreshnessTrigger.systemWake, .networkRestored])
    func recoveryEventDispatchesDueAndBackedOffAccountsOnce(trigger: PollFreshnessTrigger) async {
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let failed = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: order) {
            .init(snapshot: .stale(for: .claude, reason: .transient("offline")))
        }
        let due = LaneProbe(id: .codex, accountID: .primary, lane: .concurrent, order: order) {
            .init(snapshot: self.liveSnapshot(.codex, at: clock.now()))
        }
        let store = UsageStore(providers: [failed, due], preferences: preferences(), now: clock.now)
        await store.refreshAll()
        clock.set(t0.addingTimeInterval(30))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 2)

        clock.set(t0.addingTimeInterval(300))
        func recover() {
            if trigger == .systemWake { store.systemDidWake() }
            else { store.networkDidRestore() }
        }
        recover()
        recover()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 3 && due.fetchCount == 2)

        // This reading is still stale. More events of the same kind honor its backoff.
        clock.set(t0.addingTimeInterval(420))
        recover()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 3 && due.fetchCount == 2)
    }

    @Test func automaticRefreshEventsRespectTheMeasuredLaneBudget() async {
        let clock = MutableDateSource(t0)
        let deadline = t0.addingTimeInterval(320)
        let prefs = preferences()
        prefs.pollIntervalMinutes = 2
        let failed = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder()) {
            clock.now() < deadline
                ? .init(snapshot: .stale(for: .claude, reason: .transient("timeout")))
                : .init(snapshot: self.liveSnapshot(.claude, at: clock.now()))
        }
        failed.suspendNextFetch()
        let store = UsageStore(providers: [failed], preferences: prefs, now: clock.now)
        store.dispatchDueNow()
        await failed.waitUntilStarted()
        clock.set(t0.addingTimeInterval(200))
        failed.release()
        await store.scheduler.waitUntilLanesIdle()

        clock.set(t0.addingTimeInterval(230))
        store.refreshOnPopoverOpen()
        store.systemDidWake()
        store.networkDidRestore()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 1)
        #expect(store.scheduler.wakeDelay() == 90)

        clock.set(deadline)
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 2)
        #expect(store.snapshot(for: failed.accountKey).freshness == .live)
    }

    // P13
    @Test func networkReturnDuringAStaleProbeIsServedIfThatProbeFails() async {
        let clock = MutableDateSource(t0)
        let recoveryAt = t0.addingTimeInterval(70)
        let failed = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder()) {
            clock.now() < recoveryAt
                ? .init(snapshot: .stale(for: .claude, reason: .transient("offline")))
                : .init(snapshot: self.liveSnapshot(.claude, at: clock.now()))
        }
        let store = UsageStore(providers: [failed], preferences: preferences(), now: clock.now)
        await store.refreshAll()

        clock.set(t0.addingTimeInterval(30))
        failed.suspendNextFetch()
        store.dispatchDueNow()
        await failed.waitUntilStarted()
        clock.set(t0.addingTimeInterval(40))
        store.networkDidRestore()
        store.networkDidRestore()
        #expect(failed.fetchCount == 2)
        failed.release()
        await store.scheduler.waitUntilLanesIdle()
        #expect(store.scheduler.wakeDelay() == 30)

        clock.set(recoveryAt)
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failed.fetchCount == 3)
        #expect(store.snapshot(for: failed.accountKey).freshness == .live)
    }

    @Test(arguments: [ProviderPollingLane.concurrent, .serial("codex-app-server")])
    func oneSlowLaunchProbeDoesNotDelayAnotherAccountsRetry(blockedLane: ProviderPollingLane) async {
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let retryAt = t0.addingTimeInterval(30)
        let failed = LaneProbe(id: .claude, accountID: .primary, lane: .concurrent, order: order) {
            clock.now() < retryAt
                ? .init(snapshot: .stale(for: .claude, reason: .transient("offline")))
                : .init(snapshot: self.liveSnapshot(.claude, at: clock.now()))
        }
        let blocked = LaneProbe(id: .codex, accountID: .primary, lane: blockedLane, order: order) {
            .init(snapshot: self.liveSnapshot(.codex, at: clock.now()))
        }
        blocked.suspendNextFetch()
        let store = UsageStore(providers: [failed, blocked], preferences: preferences(), now: clock.now)
        let launch = Task { await store.start() }
        await blocked.waitUntilStarted()
        await store.scheduler.waitForCompletion(of: failed.accountKey)
        #expect(store.snapshot(for: failed.accountKey).freshness == .stale(.transient("offline")))
        #expect(store.engine?.secondsUntilNextPoll == 30)

        clock.set(retryAt)
        store.dispatchDueNow()
        await waitForObservedState { store.snapshot(for: failed.accountKey).freshness == .live }
        #expect(failed.fetchCount == 2)
        #expect(store.snapshot(for: failed.accountKey).freshness == .live)
        #expect(blocked.fetchCount == 1 && store.probingAccounts.contains(blocked.accountKey))
        blocked.release()
        await launch.value
    }

    @Test func codexAccountsFetchConcurrentlyAndOnlyTheFailingOneBacksOff() async {
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let healthyID = AccountID("healthy")
        let failingID = AccountID("failing")
        let primary = LaneProbe(id: .codex, accountID: .primary, lane: .concurrent, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.codex, at: clock.now())) })
        let healthy = LaneProbe(id: .codex, accountID: healthyID, lane: .concurrent, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.codex, at: clock.now())) })
        let failing = LaneProbe(id: .codex, accountID: failingID, lane: .concurrent, order: order,
                                result: { .init(snapshot: .stale(for: .codex, reason: .transient("retry"))) })
        primary.suspendNextFetch()
        healthy.suspendNextFetch()
        let store = UsageStore(
            providers: [primary, healthy, failing],
            preferences: preferences(),
            accounts: [
                .builtIn(for: .codex),
                ProviderAccount(id: healthyID, providerID: .codex, label: "Healthy"),
                ProviderAccount(id: failingID, providerID: .codex, label: "Failing"),
            ],
            now: clock.now
        )

        let refresh = Task { await store.refreshAll() }
        // Both suspended fetches are in flight at once: the HTTP lane does not serialize.
        await primary.waitUntilStarted()
        await healthy.waitUntilStarted()
        #expect(primary.fetchCount == 1 && healthy.fetchCount == 1)
        primary.release()
        healthy.release()
        await refresh.value
        #expect(failing.fetchCount == 1)

        // The failing account gets the quick retry while its healthy siblings aren't due.
        clock.set(t0.addingTimeInterval(30))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failing.fetchCount == 2)
        #expect(healthy.fetchCount == 1 && primary.fetchCount == 1)

        // One interval on: the healthy accounts are due, the failing one is backing off.
        clock.set(t0.addingTimeInterval(5 * 60 + 1))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(healthy.fetchCount == 2 && primary.fetchCount == 2)
        #expect(failing.fetchCount == 2)

        // Two intervals after the quick retry (5 × 2¹ = 10 min): due again.
        clock.set(t0.addingTimeInterval(10 * 60 + 30))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(failing.fetchCount == 3)
    }

    @Test func priorityAtConcurrentDispatchBoundaryCoalescesWithTheDispatchedProbe() async {
        let order = ProbeOrder()
        let provider = LaneProbe(
            id: .codex,
            accountID: .primary,
            lane: .concurrent,
            order: order,
            result: { .init(snapshot: self.liveSnapshot(.codex)) }
        )
        provider.suspendNextFetch()
        let store = UsageStore(providers: [provider], preferences: preferences())

        // Keep this sequence synchronous: dispatch has reserved the account, but its task
        // has not started. A user request in this boundary must share that dispatched probe.
        store.scheduler.markAllDue()
        store.scheduler.dispatchDue()
        store.scheduler.requestPriority(provider.accountKey)

        await provider.waitUntilStarted()
        provider.release()
        await store.scheduler.waitUntilUserWorkDrains()
        await store.scheduler.waitUntilLanesIdle()

        #expect(provider.fetchCount == 1)
    }

    @Test func concurrentReservationClearsWhenTheAccountBecomesIneligibleBeforeTaskStart() async {
        let order = ProbeOrder()
        let provider = LaneProbe(
            id: .codex,
            accountID: .primary,
            lane: .concurrent,
            order: order,
            result: { .init(snapshot: self.liveSnapshot(.codex)) }
        )
        let store = UsageStore(providers: [provider], preferences: preferences())

        // Both calls stay on the main actor without suspension, so the surface turns off
        // after dispatch reserves the key and before the scheduler task can start it.
        store.scheduler.markAllDue()
        store.scheduler.dispatchDue()
        store.setSurfaceEnabled(false, for: .codexSubscription)
        await store.scheduler.waitUntilLanesIdle()

        #expect(provider.fetchCount == 0)
        #expect(store.scheduler.allLanesIdle)
    }

    @Test func neverSignedInExtraWaitsFourIntervalsWhileThePrimaryStaysOnCadence() async {
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: lane, order: order,
                              result: { .init(snapshot: .stale(for: .claude, reason: .notLoggedIn("sign in"))) })
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")],
            now: clock.now
        )
        await store.refreshAll()
        #expect(primary.fetchCount == 1 && extra.fetchCount == 1)

        clock.set(t0.addingTimeInterval(5 * 60 + 1))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(primary.fetchCount == 2)
        #expect(extra.fetchCount == 1)

        // Fifteen minutes: past two doublings of backoff, still short of four intervals.
        clock.set(t0.addingTimeInterval(15 * 60 + 1))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(primary.fetchCount == 3)
        #expect(extra.fetchCount == 1)

        clock.set(t0.addingTimeInterval(20 * 60 + 1))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(extra.fetchCount == 2)
    }

    // MARK: Refreshing flag and spend refreshes (KTD2)

    @Test func timerPassLeavesIsRefreshingFalseButAUserRefreshSetsIt() async {
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: order,
                                 result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let store = UsageStore(providers: [provider], preferences: preferences(), now: clock.now)
        await store.refreshAll()

        clock.set(t0.addingTimeInterval(5 * 60 + 1))
        provider.suspendNextFetch()
        store.dispatchDueNow()
        await provider.waitUntilStarted()
        #expect(!store.isRefreshing)

        let refresh = Task { await store.refreshAll() }
        await waitForObservedState { store.isRefreshing }
        #expect(store.isRefreshing)
        provider.release()
        await refresh.value
        #expect(!store.isRefreshing)
        // KTD7: the in-flight probe answered the refresh; it was not probed a second time.
        #expect(provider.fetchCount == 2)
    }

    @Test func spendOnlyRefreshRunsWhileAClaudeLaneIsDraining() async {
        let order = ProbeOrder()
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: order,
                                 result: { .init(snapshot: self.liveSnapshot(.claude)) })
        provider.suspendNextFetch()
        let spend = StubSpendProvider(id: .claude)
        let prefs = preferences()
        prefs.setSurfaceEnabled(true, for: .anthropicAPI)
        let store = UsageStore(providers: [provider], apiSpendProviders: [spend], preferences: prefs)

        let refresh = Task { await store.refreshAll() }
        await provider.waitUntilStarted()
        await store.refreshAPISpendOnly()
        #expect(spend.fetchCount == 1)

        provider.release()
        await refresh.value
    }

    // MARK: Provider-scoped dispatch (KTD11)

    @Test func enablingASurfaceDispatchesOnlyThatProvider() async {
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let claude = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: order,
                               result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let grok = LaneProbe(id: .grok, accountID: .primary, lane: .serial("grok-cli"), order: order,
                             result: { .init(snapshot: self.liveSnapshot(.grok, at: clock.now())) })
        let store = UsageStore(providers: [claude, grok], preferences: preferences(), now: clock.now)
        await store.refreshAll()
        #expect(claude.fetchCount == 1)
        #expect(grok.fetchCount == 0)

        // Claude is overdue by now, so only the provider scoping keeps it out of this dispatch.
        clock.set(t0.addingTimeInterval(5 * 60 + 1))
        store.setSurfaceEnabled(true, for: .grokSubscription)
        store.dispatchDueNow(for: .grok)
        await store.scheduler.waitUntilLanesIdle()
        #expect(grok.fetchCount == 1)
        #expect(claude.fetchCount == 1)

        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(claude.fetchCount == 2)
    }

    @Test func disablingASurfaceMidRefreshReleasesTheRefreshInsteadOfStrandingIt() async {
        // KTD11: a queued user request for an account that can no longer be scheduled must
        // not pin `isRefreshing` and a full refresh open until the surface comes back.
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: lane, order: order,
                              result: { .init(snapshot: self.liveSnapshot(.claude)) })
        primary.suspendNextFetch()
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")]
        )

        let refresh = Task { await store.refreshAll() }
        await primary.waitUntilStarted()
        store.setSurfaceEnabled(false, for: .claudeSubscription)
        primary.release()
        await refresh.value

        #expect(!store.isRefreshing)
        #expect(extra.fetchCount == 0)
    }

    @Test func aSingleAccountRequestDoesNotWakeTimerDueSiblings() async {
        // KTD7 / AGENTS.md: Check Now, Make Main and a setup check refresh only their account;
        // siblings that are merely due wait for the timer.
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: lane, order: order,
                              result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")]
        )

        await store.refreshAccount(extra.accountKey)
        await store.scheduler.waitUntilLanesIdle()
        #expect(extra.fetchCount == 1)
        #expect(primary.fetchCount == 0)

        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(primary.fetchCount == 1)
        #expect(extra.fetchCount == 1)
    }

    @Test func aRequestAfterAHandoffBoundaryIsNotAnsweredByTheProbeThatPredatesIt() async {
        // KTD7: the running probe's result will be rejected at the boundary, so the request
        // queues a follow-up instead of coalescing onto it.
        let order = ProbeOrder()
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: order,
                                 result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let store = UsageStore(providers: [provider], preferences: preferences())
        provider.suspendNextFetch()
        store.dispatchDueNow()
        await provider.waitUntilStarted()

        store.invalidateUsageForHandoffBoundary(provider.accountKey)
        store.refreshAccountNow(provider.accountKey)
        provider.release()
        await store.scheduler.waitUntilLanesIdle()

        #expect(provider.fetchCount == 2)
        #expect(store.snapshot(for: provider.accountKey).freshness == .live)
    }

    @Test func theGateHoldsTimerWorkAfterALongProbeButNeverUserWork() async {
        // KTD4 / R8 through the store: a 200 s probe in a 240 s window closes the gate for
        // timer work until enough of it ages out; a user refresh runs regardless.
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let prefs = preferences()
        prefs.pollIntervalMinutes = 2
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: order,
                                 result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let store = UsageStore(providers: [provider], preferences: prefs, now: clock.now)

        provider.suspendNextFetch()
        let launch = Task { await store.refreshAll() }
        await provider.waitUntilStarted()
        clock.set(t0.addingTimeInterval(200))
        provider.release()
        await launch.value
        #expect(provider.fetchCount == 1)

        clock.set(t0.addingTimeInterval(201))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 1)

        await store.refreshAll()
        #expect(provider.fetchCount == 2)

        // The 200 s span's excess (80 s) plus the window: reopens at t0 + 320.
        clock.set(t0.addingTimeInterval(321))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 3)
        #expect(!store.pollCadence(for: .claude).isStretched)
    }

    // MARK: Time asleep and clock changes

    @Test func aBusySpanDoesNotReturnAfterAWallClockRollback() async {
        let wall = MutableDateSource(t0)
        let budget = MutableDateSource(t0)
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder(),
                                 result: { .init(snapshot: self.liveSnapshot(.claude, at: wall.now())) })
        let store = UsageStore(providers: [provider], preferences: preferences(), now: wall.now, budgetNow: budget.now)
        provider.suspendNextFetch()
        let initial = Task { await store.refreshAccount(provider.accountKey) }
        await provider.waitUntilStarted()
        wall.set(t0.addingTimeInterval(375))
        budget.set(wall.now())
        provider.release()
        await initial.value
        await store.scheduler.waitUntilLanesIdle()
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 1)

        wall.set(t0.addingTimeInterval(-3_600))
        store.systemClockDidChange()
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 1)

        // The wall clock has returned to the old span, but the monotonic window has moved on.
        wall.set(t0.addingTimeInterval(360))
        budget.set(t0.addingTimeInterval(4_335))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 2)
    }

    /// A Mac asleep for eight hours: the wall clock moves, the awake clock does not. The
    /// first probe after wake must not report the night as the lane's interval.
    @Test func anEightHourSuspensionBetweenAttemptsLeavesTheChosenInterval() async {
        let clock = MutableDateSource(t0)
        let awake = MutableAwakeClock(1_000)
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder(),
                                 result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let store = UsageStore(providers: [provider], preferences: preferences(), now: clock.now, awakeTime: awake.now)
        await store.refreshAll()

        clock.set(t0.addingTimeInterval(8 * 3600))
        awake.advance(2)
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 2)
        #expect(store.pollCadence(for: .claude).effectiveInterval == 5 * 60)
        #expect(!store.pollCadence(for: .claude).isStretched)
    }

    /// The same eight hours spent awake is a genuinely slow lane and still reads as one.
    @Test func anEightHourGapWhileAwakeStillStretchesTheLane() async {
        let clock = MutableDateSource(t0)
        let awake = MutableAwakeClock(1_000)
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder(),
                                 result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let store = UsageStore(providers: [provider], preferences: preferences(), now: clock.now, awakeTime: awake.now)
        await store.refreshAll()

        clock.set(t0.addingTimeInterval(8 * 3600))
        awake.advance(8 * 3600)
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 2)
        #expect(store.pollCadence(for: .claude).effectiveInterval == 8 * 3600)
    }

    /// A probe in flight when the Mac slept ends after wake. Its span must count only its
    /// awake time, so the gate stays open for the next timer probe.
    @Test func aProbeSpanningASuspensionDoesNotCloseTheGate() async {
        let clock = MutableDateSource(t0)
        let awake = MutableAwakeClock(1_000)
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: lane, order: order,
                              result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")],
            now: clock.now,
            awakeTime: awake.now
        )
        await store.refreshAll()
        #expect(primary.fetchCount == 1 && extra.fetchCount == 1)

        // A timer probe of the main account starts, then the Mac sleeps for eight hours.
        clock.set(t0.addingTimeInterval(5 * 60 + 1))
        awake.advance(5 * 60 + 1)
        primary.suspendNextFetch()
        store.dispatchDueNow()
        await primary.waitUntilStarted()
        clock.set(t0.addingTimeInterval(8 * 3600))
        awake.advance(2)
        primary.release()
        await store.scheduler.waitUntilLanesIdle()
        // The extra was due long ago; an eight-hour busy span would have held it back. The
        // main account's pre-sleep attempt is also an interval old by now, so it reads again.
        #expect(extra.fetchCount == 2)
        #expect(primary.fetchCount == 3)
        #expect(!store.pollCadence(for: .claude).isStretched)
    }

    /// The clock set back three hours after a poll: the account is next due one interval
    /// from the change, not three hours and an interval later.
    @Test func aBackwardClockChangeLeavesAccountsDueOnSchedule() async {
        let clock = MutableDateSource(t0)
        let provider = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: ProbeOrder(),
                                 result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now())) })
        let store = UsageStore(providers: [provider], preferences: preferences(), now: clock.now)
        await store.refreshAll()
        #expect(provider.fetchCount == 1)

        let setBack = t0.addingTimeInterval(-3 * 3600)
        clock.set(setBack)
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 1)

        clock.set(setBack.addingTimeInterval(5 * 60 + 1))
        store.dispatchDueNow()
        await store.scheduler.waitUntilLanesIdle()
        #expect(provider.fetchCount == 2)
        #expect(!store.pollCadence(for: .claude).isStretched)
    }

    @Test func aTimerPassAppliesTheNewestCapabilityVerdictAtItsEnd() async {
        // KTD8: an earlier path miss in the pass is cleared by a later account that found the
        // CLI, and nothing is applied before the pass ends.
        let clock = MutableDateSource(t0)
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                                reportsProviderCapability: true,
                                result: { .init(snapshot: .stale(for: .claude, reason: .transient("cli missing")),
                                                capability: .inconclusive(.shellTimeout)) })
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: lane, order: order,
                              reportsProviderCapability: true,
                              result: { .init(snapshot: self.liveSnapshot(.claude, at: clock.now()), capability: .available) })
        extra.suspendNextFetch()
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")],
            now: clock.now
        )

        store.dispatchDueNow()
        await extra.waitUntilStarted()
        #expect(store.providerCapabilities[.claude]?.state == .discovering)

        extra.release()
        await store.waitForAccountProbesToFinish()
        #expect(store.providerCapabilities[.claude]?.state == .available)
    }


    @Test func pollCadenceReportsChosenIntervalAndAccountCount() async {
        let order = ProbeOrder()
        let extraID = AccountID("work")
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: .serial("claude-cli"), order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: .serial("claude-cli"), order: order,
                              result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")]
        )
        await store.refreshAll()
        let cadence = store.pollCadence(for: .claude)
        #expect(cadence.chosenInterval == 5 * 60)
        #expect(cadence.effectiveInterval == 5 * 60)
        #expect(cadence.accountCount == 2)
        #expect(!cadence.isStretched)
    }

    // MARK: Menu-bar slosh and the refresh receipt (Oct 2026)

    /// Round-3 S2: a pill sloshes while its provider's main account is being probed, timer
    /// passes included, and only then; an extra account's probe moves nothing.
    @Test func probingAccountsTrackRunningProbesAndOnlyAMainAccountMovesItsPill() async {
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: lane, order: order,
                              result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")]
        )
        #expect(store.probingAccounts.isEmpty)

        primary.suspendNextFetch()
        extra.suspendNextFetch()
        store.dispatchDueNow()
        await primary.waitUntilStarted()
        #expect(store.probingAccounts == [primary.accountKey])
        // A timer pass is not user work, so there is no receipt.
        #expect(store.refreshProgress == nil)

        primary.release()
        await extra.waitUntilStarted()
        #expect(store.probingAccounts == [extra.accountKey])

        extra.release()
        await store.scheduler.waitUntilLanesIdle()
        #expect(store.probingAccounts.isEmpty)
    }

    /// W4: a user refresh reports each account as it finishes, then clears once drained so
    /// the footer hands back to the stamp.
    @Test func refreshProgressCountsLandedAccountsAndClearsWhenDrained() async {
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let primary = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                                result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let extra = LaneProbe(id: .claude, accountID: extraID, lane: lane, order: order,
                              result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let store = UsageStore(
            providers: [primary, extra],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work")]
        )
        primary.suspendNextFetch()
        extra.suspendNextFetch()
        let refresh = Task { await store.refreshAll() }
        await primary.waitUntilStarted()
        #expect(store.refreshProgress == RefreshProgress(total: 2, completed: 0, lastLanded: nil))

        primary.release()
        await extra.waitUntilStarted()
        #expect(store.refreshProgress == RefreshProgress(total: 2, completed: 1, lastLanded: primary.accountKey))

        extra.release()
        await refresh.value
        #expect(store.refreshProgress == nil)
        #expect(store.probingAccounts.isEmpty)
    }

    @Test func receiptTitleNamesTheAccountOnlyOnceAProviderHasSeveral() async {
        let order = ProbeOrder()
        let lane = ProviderPollingLane.serial("claude-cli")
        let extraID = AccountID("work")
        let claude = LaneProbe(id: .claude, accountID: .primary, lane: lane, order: order,
                               result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let work = LaneProbe(id: .claude, accountID: extraID, lane: lane, order: order,
                             result: { .init(snapshot: self.liveSnapshot(.claude)) })
        let codex = LaneProbe(id: .codex, accountID: .primary, lane: .concurrent, order: order,
                              result: { .init(snapshot: self.liveSnapshot(.codex)) })
        let store = UsageStore(
            providers: [claude, work, codex],
            preferences: preferences(),
            accounts: [.builtIn(for: .claude), ProviderAccount(id: extraID, providerID: .claude, label: "Work"),
                       .builtIn(for: .codex)]
        )
        #expect(store.refreshReceiptTitle(for: work.accountKey) == "Claude Work")
        #expect(store.refreshReceiptTitle(for: codex.accountKey) == "ChatGPT")
    }
}

// MARK: - Doubles

/// Records the order in which fetches started across every double in a test.
/// A clock that stops while the machine sleeps: tests advance it only for time awake.
final class MutableAwakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ value: TimeInterval) { self.value = value }

    func now() -> TimeInterval { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

final class ProbeOrder: @unchecked Sendable {
    private let lock = NSLock()
    private var _keys: [AccountKey] = []
    var keys: [AccountKey] { lock.withLock { _keys } }
    func record(_ key: AccountKey) { lock.withLock { _keys.append(key) } }
}

final class LocatorGenerationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [UUID?] = []
    var values: [UUID?] { lock.withLock { recorded } }
    func record(_ generation: UUID?) { lock.withLock { recorded.append(generation) } }
}

final class OriginRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Set<UserRefreshOrigin>] = []
    var values: [Set<UserRefreshOrigin>] { lock.withLock { recorded } }
    func record(_ origins: Set<UserRefreshOrigin>) { lock.withLock { recorded.append(origins) } }
}

final class UserRequestFlagRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []
    var values: [Bool] { lock.withLock { recorded } }
    func record(_ flag: Bool) { lock.withLock { recorded.append(flag) } }
}

/// Provider double for scheduler tests: a fixed lane, a result closure, a shared start
/// order, and a one-shot suspend gate the test releases.
final class LaneProbe: UsageProvider, @unchecked Sendable {
    let id: ProviderID
    let accountID: AccountID
    let displayName: String
    let pollingLane: ProviderPollingLane
    let reportsProviderCapability: Bool
    let reusesCachedStatusOnTimerProbes: Bool
    private let result: @Sendable () -> UsageProviderFetchResult
    private let onFetch: @Sendable () -> Void
    private let order: ProbeOrder
    private let gate = FetchGate()
    private let lock = NSLock()
    private var count = 0

    init(
        id: ProviderID,
        accountID: AccountID,
        lane: ProviderPollingLane,
        order: ProbeOrder,
        reportsProviderCapability: Bool = false,
        reusesCachedStatusOnTimerProbes: Bool = false,
        onFetch: @escaping @Sendable () -> Void = {},
        result: @escaping @Sendable () -> UsageProviderFetchResult
    ) {
        self.id = id
        self.accountID = accountID
        self.displayName = id.displayName
        self.pollingLane = lane
        self.order = order
        self.reportsProviderCapability = reportsProviderCapability
        self.reusesCachedStatusOnTimerProbes = reusesCachedStatusOnTimerProbes
        self.onFetch = onFetch
        self.result = result
    }

    var fetchCount: Int { lock.withLock { count } }

    /// The next fetch blocks until `release()`.
    func suspendNextFetch() { gate.suspendNextFetch() }
    func waitUntilStarted() async { await gate.waitUntilStarted() }
    func release() { gate.release() }

    func fetchSnapshot() async -> UsageSnapshot { await fetchResult().snapshot }

    func fetchResult() async -> UsageProviderFetchResult {
        lock.withLock { count += 1 }
        order.record(accountKey)
        onFetch()
        await gate.enter()
        return result()
    }
}

final class StubSpendProvider: APISpendProvider, @unchecked Sendable {
    let id: ProviderID
    let displayName = "Spend"
    private let lock = NSLock()
    private var count = 0
    var fetchCount: Int { lock.withLock { count } }

    init(id: ProviderID) { self.id = id }

    func fetchSpend(period: APISpendPeriod) async -> APISpendSnapshot {
        lock.withLock { count += 1 }
        return .stale(providerID: id, displayName: displayName, periodLabel: period.label, reason: .transient("offline"))
    }
}
