import Foundation
import Observation
import Testing
@testable import PacemarkCore

// PR #9 fix round 2. Astra's re-check probes (RecheckProbes.swift, ExactCrashReview.swift on
// d05f9ac) ported as regression tests, plus the round's own tests. Each fails at runtime on
// d05f9ac unless its comment says otherwise.

/// Round-trips a state through the codec; a handover must never produce a file the next
/// launch rejects (H3).
func expectRoundTrips(_ state: UsageHistoryState, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) == .state(state), sourceLocation: sourceLocation)
}

@MainActor
struct UsageHistoryRoundTwoStorageTests {
    let f = UsageHistoryFormatTests()
    let s = UsageHistoryStoreTests()

    // MARK: H1 permission failures

    /// H1 (probe `protectedFileIsNotReportedErased`): a folder without search permission is
    /// not "already gone".
    @Test func aProtectedFolderIsNotReportedErased() async throws {
        let folder = try UsageHistoryStoreTests.temporaryFolder()
        let directory = folder.appendingPathComponent("history")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let disk = FileUsageHistoryPersistence(url: directory.appendingPathComponent("history.bin"))
        let history = s.store(disk)
        history.record([s.observation(at: 0, used: 30)], for: s.ref)
        await history.flushAndWait()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: directory.path)
        let erased = await history.forgetAll()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        #expect(!erased)
        #expect(history.pendingErase != nil)
        // Not erased yet, and honest about it: a relaunch still finds the reading.
        #expect(s.store(disk).state.series.count == 1)
        // With permission back, the pending erase succeeds on the next flush.
        await history.flushAndWait()
        #expect(history.pendingErase == nil)
        #expect(s.store(disk).state.series.isEmpty)
    }

    /// H1: a history that cannot be read for permission reasons is blocked, never treated as
    /// empty (which the next write would overwrite).
    @Test func anUnreadableHistoryIsBlockedNotEmpty() async throws {
        let folder = try UsageHistoryStoreTests.temporaryFolder()
        let directory = folder.appendingPathComponent("history")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let disk = FileUsageHistoryPersistence(url: directory.appendingPathComponent("history.bin"))
        let history = s.store(disk)
        history.record([s.observation(at: 0, used: 30)], for: s.ref)
        await history.flushAndWait()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: directory.path)
        let relaunched = s.store(disk)
        #expect(relaunched.isBlocked)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        #expect(s.store(disk).state.series.count == 1)
        // A file that is simply missing is an empty history, not a blocked one.
        let missing = FileUsageHistoryPersistence(url: folder.appendingPathComponent("none/history.bin"))
        #expect(!s.store(missing).isBlocked)
        try missing.remove()
    }

    // MARK: M9 erase ordering

    /// M9 (probe `repeatedFlushAfterFailedEraseKeepsNewEvidence`): a pending erase is not queued
    /// again behind a newer snapshot write.
    @Test func repeatedFlushesAfterAFailedEraseKeepNewEvidence() async {
        let memory = InMemoryUsageHistoryPersistence()
        let history = s.store(memory)
        memory.failsWrites = true
        memory.failsRemoval = true
        _ = await history.forgetAll()
        memory.failsWrites = false
        memory.failsRemoval = false
        history.record([s.observation(at: 10, used: 45)], for: s.ref)
        history.flushNow()
        await history.flushAndWait()
        #expect(s.store(memory).state.series.count == 1)
        #expect(history.pendingErase == nil)
    }

    // MARK: M10, H3, P6 handover

    /// M10 (probe `restoreWithCompactedSourceCountsUniquePolls`): handing evidence out and back
    /// counts each poll once.
    @Test func aRoundTripHandoverCountsEachPollOnce() {
        let target = HistoryOwner(raw: "t:target")
        var state = UsageHistoryState()
        for index in 0..<96 { state.record(f.observation(at: Double(index) * 5, used: Double(index) / 10), owner: target) }
        state.handOver(from: target, to: f.owner)
        for index in 96..<200 { state.record(f.observation(at: Double(index) * 5, used: Double(index) / 10), owner: f.owner) }
        state.handOver(from: f.owner, to: target)
        #expect(f.series(state, owner: target).livePolls(from: 0, to: 4_000_000_000) == 200)
        expectRoundTrips(state)
    }

    /// H3 (probe `overlapDoesNotBlockRelaunch`): an incoming span overlapping two target spans
    /// keeps the target's observations and an ordered, non-overlapping tail.
    @Test func anOverlappingHandoverStillDecodes() {
        var state = UsageHistoryState()
        let target = HistoryOwner(raw: "t:target")
        state.record(f.observation(at: 0, used: 10), owner: target)
        state.record(f.observation(at: 5, used: 12), owner: target)
        state.record(f.observation(at: 0, used: 10), owner: f.owner)
        state.record(f.observation(at: 10, used: 10), owner: f.owner)
        state.handOver(from: f.owner, to: target)
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) != .blocked)
        expectRoundTrips(state)
        let tail = f.series(state, owner: target).tail
        #expect(tail.map(\.tenths) == [100, 120])
        #expect(zip(tail, tail.dropFirst()).allSatisfy { $0.lastSeen < $1.firstSeen })
    }

    /// P6/M10 (probe `handoverKeepsQuantum`): a same-cycle merge keeps the finest resolution.
    @Test func aHandoverKeepsTheFinestResolution() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 10), owner: s.ref.owner)
        state.record(f.observation(at: 5, used: 10.1, quantum: 1), owner: f.owner)
        state.handOver(from: f.owner, to: s.ref.owner)
        #expect(f.series(state, owner: s.ref.owner).cycle.quantumTenths == 1)
        expectRoundTrips(state)
    }

    // MARK: M11 coverage

    /// M11 (probe `coarseBinDoesNotCountOutsidePoll`): a plateau straddling a bin boundary is
    /// not counted inside one bin.
    @Test func aStraddlingPlateauIsNotCountedInsideOneBin() {
        var state = UsageHistoryState()
        // Weekly bins span 210 minutes. Two equal polls straddle their boundary.
        state.record(f.observation(at: 208, used: 10), owner: f.owner)
        state.record(f.observation(at: 214, used: 10), owner: f.owner)
        for index in 0..<96 { state.record(f.observation(at: 421 + Double(index), used: 30 + Double(index) / 10), owner: f.owner) }
        let series = f.series(state)
        let bin = series.binSpan(1)
        #expect(series.livePolls(from: bin.lowerBound, to: bin.upperBound) <= 1)
    }

    /// M11 (probe `summaryLeavesUnsampledLastFractionEmpty`): readings after the deadline are
    /// not clamped into the last bin, so an unsampled final fraction stays unobserved.
    @Test func anUnsampledFinalFractionHasNoCheckpoint() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 1), owner: f.owner)
        for index in 0..<100 { state.record(f.observation(at: 10_090 + Double(index), used: 20 + Double(index) / 10), owner: f.owner) }
        state.record(f.observation(at: 10_200, used: 0, deadline: 2 * UsageHistoryFormatTests.week), owner: f.owner)
        #expect(f.series(state).previous?.checkpoints.last == HistoryLimits.unobservedTenths)
    }

    /// P5: at the compaction boundary a checkpoint takes the tail's later reading, not the
    /// coarse bin's.
    @Test func aCheckpointPrefersTheTailOverABin() throws {
        var state = UsageHistoryState()
        // 105 readings two minutes apart, all inside the first 3.5-hour fraction.
        for index in 0..<105 { state.record(f.observation(at: Double(index) * 2, used: Double(index) / 10), owner: f.owner) }
        #expect(!f.series(state).bins.isEmpty)
        state.record(f.observation(at: 7 * 1_440 + 5, used: 0, deadline: 2 * UsageHistoryFormatTests.week), owner: f.owner)
        #expect(try #require(f.series(state).previous).checkpoints[0] == 104)
    }

    // MARK: M12 bounds

    /// M12 (probe `growingExistingTailsRespectByteBudget`): growing existing series stays within
    /// the byte budget.
    @Test func growingExistingSeriesRespectsTheByteBudget() {
        let full = UsageHistoryStoreTests.worstCase()
        var state = UsageHistoryState()
        for (index, old) in full.series.values.enumerated() {
            var series = old
            series.windowID = String(repeating: "x", count: 38) + String(index)
            series.tail.removeLast()
            state.series[series.key] = series
        }
        #expect(UsageHistoryCodec.encodedSize(of: state) <= HistoryLimits.maximumBytes)
        for series in Array(state.series.values) {
            let time = Date(historySeconds: series.lastSeen + 1)
            state.record(.init(windowID: series.windowID, observedAt: time, tenths: 700,
                               deadline: series.cycle.deadline.map(Date.init(historySeconds:)), duration: 604_800,
                               effectiveInterval: 300), owner: series.owner)
        }
        #expect(UsageHistoryCodec.encodedSize(of: state) <= HistoryLimits.maximumBytes)
    }

    /// M12 (probe `zeroPollPlateauIsInvalid`): a plateau with no polls is corrupt.
    @Test func aZeroPollPlateauIsRejected() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 10), owner: f.owner)
        state.record(f.observation(at: 5, used: 12), owner: f.owner)
        let key = f.series(state).key
        state.series[key]!.tail[1].livePolls = 0
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) == .blocked)
    }

    // MARK: M13, P3, P4 refill boundaries

    /// M13/P4 (probe `movedButStillElapsedDeadlineIsNotRefill`): an inferred new deadline must
    /// lie ahead.
    @Test func aMovedButStillElapsedDeadlineIsNotARefill() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 80, deadline: 18_000, duration: 18_000), owner: f.owner)
        let outcome = state.record(f.observation(at: 7 * 60, used: 20, deadline: 21_600, duration: 18_000), owner: f.owner)
        #expect(outcome.cycle == .began(.unknown))
    }

    /// M13/P4 (probe `resetInstantStartsAvailableCycle`): a fall at the exact reset second starts
    /// the new cycle, matching the meter's elapsed rule.
    @Test func aFallAtTheResetInstantStartsTheAvailableCycle() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 80, deadline: 18_000, duration: 18_000), owner: f.owner)
        let outcome = state.record(f.observation(at: 300, used: 0, deadline: nil, duration: 18_000), owner: f.owner)
        #expect(outcome.cycle == .began(.refill))
    }

    /// P3: adopting the first prompt's deadline onto an Available cycle moves its anchor, so
    /// the idle stretch's bins are dropped rather than remapped into the session.
    @Test func adoptingADeadlineDropsIdleBins() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 80, deadline: 18_000, duration: 18_000, interval: 60), owner: f.owner)
        // Available for ten hours, one reading every six minutes with a changing value.
        for index in 0..<100 {
            state.record(f.observation(at: 301 + Double(index) * 6, used: Double(index % 2), deadline: nil,
                                       duration: 18_000, interval: 60), owner: f.owner)
        }
        #expect(f.series(state).cycle.deadline == nil)
        #expect(f.series(state).bins.contains { $0.isObserved })
        let prompt = 301.0 + 100 * 6
        state.record(f.observation(at: prompt, used: 2, deadline: prompt * 60 + 18_000, duration: 18_000, interval: 60),
                     owner: f.owner)
        #expect(f.series(state).cycle.deadline != nil)
        #expect(!f.series(state).bins.contains { $0.isObserved })
        expectRoundTrips(state)
    }
}

/// A provider that, like OpenCode, cannot name a login (probe `KeyOnlyProvider`).
private struct KeyOnlyProvider: UsageProvider {
    let id: ProviderID = .opencode
    let accountID: AccountID
    let displayName = "OpenCode"
    let reportsAccountIdentity = false
    func fetchSnapshot() async -> UsageSnapshot {
        .live(id, windows: [UsageWindow(kind: .weekly, utilization: 37,
                                        resetsAt: Date(timeIntervalSince1970: 1_790_355_600).addingTimeInterval(600))],
              at: Date(timeIntervalSince1970: 1_790_355_600))
    }
}

@MainActor
struct UsageHistoryRoundTwoOwnershipTests {
    func keyOnlyStore() -> (UsageStore, UsageHistoryStore, ProviderAccount) {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        preferences.setSurfaceEnabled(true, for: UsageSurface.subscription(for: .opencode)!)
        let registry = AccountRegistry(defaults: defaults)
        let extra = ProviderAccount(id: AccountID("work"), providerID: .opencode, label: "Work")
        registry.seed([.builtIn(for: .opencode), extra])
        let history = UsageHistoryStore(persistence: InMemoryUsageHistoryPersistence(),
                                        now: { Date(timeIntervalSince1970: 1_790_355_600) })
        let store = UsageStore(
            providers: [KeyOnlyProvider(accountID: .primary), KeyOnlyProvider(accountID: extra.id)], preferences: preferences,
            accountRegistry: registry, accountStorage: DemoAccountStorage(), providerFactory: { KeyOnlyProvider(accountID: $0.id) },
            defaultLoginRecords: DemoDefaultLoginRecordStore(), usageHistory: history,
            now: { Date(timeIntervalSince1970: 1_790_355_600) }
        )
        return (store, history, extra)
    }

    /// H2 (probe `removingOpenCodeRowPurgesItsKey`): removing a key-owned row purges its history.
    @Test func removingAKeyOwnedRowPurgesItsHistory() async {
        let (store, history, extra) = keyOnlyStore()
        await store.refreshAll()
        #expect(history.series(owner: .accountKey(extra.key)).count == 1)
        #expect(await store.removeAccount(extra.key) == .removed)
        #expect(history.series(owner: .accountKey(extra.key)).isEmpty)
    }

    /// H2: stop-tracking a key-owned built-in purges its history too.
    @Test func stopTrackingAKeyOwnedBuiltInPurgesItsHistory() async {
        let (store, history, _) = keyOnlyStore()
        await store.refreshAll()
        let builtIn = AccountKey(providerID: .opencode, accountID: .primary)
        #expect(history.series(owner: .accountKey(builtIn)).count == 1)
        #expect(await store.stopTrackingBuiltInAccount(for: .opencode) == .removed)
        #expect(history.series(owner: .accountKey(builtIn)).isEmpty)
    }

    /// H4 (probe `resettingShownExtraKeepsBuiltInHistory`): Sign Out & Set Up Again on the shown
    /// extra hands its evidence back to the hidden built-in before the reset purges it.
    @Test func resettingTheShownExtraKeepsTheBuiltInsHistory() async {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        for value in [30.0, 37, 41] {
            rig.advance(300)
            rig.extras[0].set(rig.reading("same", weeklyUsed: value))
            await rig.read(rig.reading("same", weeklyUsed: value))
        }
        rig.store.invalidateUsageForAccountReset(rig.extras[0].accountKey)
        #expect(rig.series()?.tail.map(\.tenths) == [300, 370, 410])
        expectRoundTrips(rig.history.state)
    }

    /// Regression (probe `forgottenStateRearmsOnlyAfterAcceptedReading`): passes on d05f9ac too;
    /// kept so a failed poll can never re-arm Forget history.
    @Test func theForgottenStateRearmsOnlyAfterAnAcceptedReading() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading("a", weeklyUsed: 10))
        #expect(await rig.store.forgetUsageHistory())
        #expect(!rig.store.hasUsageHistorySinceForget)
        rig.advance(120)
        await rig.read(rig.blip)
        #expect(!rig.store.hasUsageHistorySinceForget)
        rig.advance(120)
        await rig.read(rig.reading("a", weeklyUsed: 12))
        #expect(rig.store.hasUsageHistorySinceForget)
    }

    /// L2: an automatic retry that finally erases is observable, so Settings clears its
    /// failure message.
    @Test func aRetriedEraseIsObservableOnTheStore() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading("a", weeklyUsed: 10))
        await rig.history.flushAndWait()
        rig.historyPersistence.failsWrites = true
        rig.historyPersistence.failsRemoval = true
        #expect(await rig.store.forgetUsageHistory() == false)
        #expect(rig.store.isUsageHistoryErasePending)
        final class Flag: @unchecked Sendable { var changed = false }
        let flag = Flag()
        withObservationTracking { _ = rig.store.isUsageHistoryErasePending } onChange: { flag.changed = true }
        rig.historyPersistence.failsWrites = false
        rig.historyPersistence.failsRemoval = false
        await rig.store.flushUsageHistory()
        #expect(!rig.store.isUsageHistoryErasePending)
        #expect(flag.changed)
    }
}

extension UsageHistoryOwnershipTests {
    /// Regression (probe `exactMirrorCrashBeforeFreshHistorySave`, ExactCrashReview.swift):
    /// passes on d05f9ac, confirming round 1's A3 with A's prior history file on disk.
    @Test func theExactMirrorCrashBeforeTheFreshHistorySaveKeepsAsHistory() async throws {
        let journal = JournalingRecordStore(rig: nil)
        let rig = DefaultLoginRig()
        journal.base = rig.records
        rig.launch(recordStore: journal)
        await rig.read(rig.reading(a, weeklyUsed: 10))
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 50))
        let ownerA = try #require(rig.rows.first?.reminders.historyOwner)
        await rig.history.flushAndWait()

        let priorHistory = rig.historyPersistence.data!
        journal.writes = []
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 11))
        await rig.history.flushAndWait()
        let states = journal.writes.compactMap(DefaultLoginRecordsCodec.decode)
        let pendingIndex = try #require(states.firstIndex { $0.slot(for: rig.key)?.pendingMirror != nil })
        let cleared = states[pendingIndex + 1]
        rig.records.write(DefaultLoginRecordsCodec.encode(cleared)!)
        try rig.historyPersistence.replace(with: priorHistory)
        rig.continuity.remove(for: rig.key)
        rig.launch()
        #expect(rig.store.historyOwner(for: rig.key) == ownerA)
        #expect(tenths(rig.history.series(owner: ownerA, windowID: "weekly")) == [100])
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 12))
        #expect(tenths(rig.series()) == [100, 120])
    }
}
