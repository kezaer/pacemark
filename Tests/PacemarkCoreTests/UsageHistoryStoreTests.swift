import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 §1, R10 and fix round 1: the envelope, its bounds, the serialized writer and Forget
/// History. Every file here lives in a fresh temporary folder; nothing touches Application Support.
@MainActor
struct UsageHistoryStoreTests {
    nonisolated static let start = Date(timeIntervalSince1970: 1_798_934_400)
    let ref = HistorySeriesRef(slot: AccountKey(providerID: .codex, accountID: .primary), owner: HistoryOwner(raw: "t:test"))

    func observation(at minutes: Double, used: Double, window: String = "weekly") -> HistoryObservation {
        HistoryObservation(windowID: window, observedAt: Self.start.addingTimeInterval(minutes * 60),
                           tenths: UInt16((used * 10).rounded()), deadline: Self.start.addingTimeInterval(7 * 86_400),
                           duration: 7 * 86_400, effectiveInterval: 300)
    }

    func store(_ persistence: any UsageHistoryPersisting, sleep: @escaping @Sendable (Duration) async -> Void = { _ in
        // Never fires on its own: tests flush explicitly.
        try? await Task.sleep(for: .seconds(3_600))
    }) -> UsageHistoryStore {
        UsageHistoryStore(persistence: persistence, now: { Self.start.addingTimeInterval(3_600) }, sleep: sleep)
    }

    static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-history-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The worst case §1 names: 140 accounts × 6 windows, every series at every bound.
    nonisolated static func worstCase() -> UsageHistoryState {
        var state = UsageHistoryState(lastWakeAt: start.historySeconds, generation: 7)
        let windows = ["fiveHour", "weekly", "billing:Monthly", "other:Weekly (Fable)", "other:Weekly (Opus)", "other:GPT-5 Weekly"]
        let base = start.historySeconds
        for account in 0..<140 {
            let owner = HistoryOwner.mint()
            for window in windows {
                let tail = (0..<HistoryLimits.tailCapacity).map { index in
                    HistoryPlateau(firstSeen: base + Int64(index) * 6_000, lastSeen: base + Int64(index) * 6_000 + 5_999,
                                   tenths: UInt16(index * 10 % 1_001), livePolls: 255, afterGap: index % 7 == 0, limited: false)
                }
                let series = HistorySeries(
                    owner: owner, windowID: window,
                    cycle: HistoryCycle(deadline: base + 604_800, duration: 604_800, firstObserved: base - 86_400,
                                        start: .refill, behavior: .scheduled, precision: .exact, quantumTenths: 10,
                                        nonMonotone: account % 2 == 0, maxGapSeconds: 3_600, binAnchor: base),
                    tail: tail,
                    bins: (0..<HistoryLimits.binCount).map {
                        HistoryBin(maxTenths: UInt16($0 * 20), minTenths: UInt16($0 * 10), livePolls: 999, afterGap: true)
                    },
                    previous: HistoryCycleSummary(
                        deadline: base, duration: 604_800, start: .unknown, endedBy: .refill,
                        firstObservedAt: base - 604_000, lastObservedAt: base - 60, lastTenths: 1_000, quantumTenths: 1,
                        sawExhaustion: true, nonMonotone: false, maxGapSeconds: 28_800,
                        checkpoints: (0..<HistoryLimits.checkpointCount).map { UInt16($0 * 20) }
                    )
                )
                state.series[series.key] = series
            }
        }
        return state
    }

    // MARK: Envelope

    @Test func theEnvelopeRoundTrips() {
        let state = Self.worstCase()
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) == .state(state))
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(UsageHistoryState())) == .state(UsageHistoryState()))
        #expect(UsageHistoryCodec.encodedSize(of: state) == UsageHistoryCodec.encode(state).count)
    }

    /// §1: the worst case encodes < 1.5 MB. Its load time is budgeted in
    /// `UsageHistoryLoadBudgetTests`, which CI runs on its own (M8).
    @Test func theWorstCaseEncodesUnderOneAndAHalfMegabytes() {
        let state = Self.worstCase()
        #expect(state.series.count == HistoryLimits.maximumSeries)
        let data = UsageHistoryCodec.encode(state)
        #expect(data.count < 1_500_000, "\(data.count) bytes")
        #expect(data.count < HistoryLimits.maximumBytes)
        #expect(HistoryLimits.maximumSeries * UsageHistoryCodec.maximumSeriesBytes < 1_500_000)
    }

    /// Mirrors `UsageContinuityCache.recordState`: a version this build does not know is
    /// never written over, and nothing is recorded meanwhile.
    @Test func anUnknownVersionIsNeverOverwritten() async {
        var future = UsageHistoryCodec.encode(UsageHistoryState())
        future[4] = 9
        let persistence = InMemoryUsageHistoryPersistence(data: future)
        let history = store(persistence)
        #expect(history.isBlocked)
        #expect(history.record([observation(at: 0, used: 10)], for: ref).isEmpty)
        history.purge(owner: ref.owner)
        history.noteSystemDidWake()
        await history.flushAndWait()
        #expect(persistence.data == future)
        #expect(persistence.writeCount == 0)
    }

    @Test func aTruncatedOrForeignFileIsBlockedToo() {
        let data = UsageHistoryCodec.encode(Self.worstCase())
        #expect(UsageHistoryCodec.decode(data.prefix(data.count - 3)) == .blocked)
        #expect(UsageHistoryCodec.decode(Data("not history".utf8)) == .blocked)
        #expect(UsageHistoryCodec.decode(data + Data([0])) == .blocked)
    }

    /// M2: a current-version file whose times, lengths or counts are corrupt is blocked, and
    /// loading it neither traps on overflow nor prunes anything.
    @Test func aCorruptCurrentVersionFileIsBlockedSafely() async {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10), owner: ref.owner)
        let good = UsageHistoryCodec.encode(state)
        // Offsets of the first series' fields: header (32) + strings (2 × (2 + length)).
        let strings = 4 + ref.owner.raw.utf8.count + "weekly".utf8.count
        let series = 32 + strings - 4 + 4
        func corrupt(at offset: Int, with value: Int64) -> Data {
            var data = good
            withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(offset..<(offset + 8), with: $0) }
            return data
        }
        // owner u32, window u32, deadline i64, duration i64, firstObserved i64, …, base i64.
        let cases = [
            corrupt(at: series + 8, with: .max - 10),        // deadline near overflow
            corrupt(at: series + 16, with: -5),              // negative window length
            corrupt(at: series + 24, with: .max),            // first observation near overflow
            corrupt(at: series + 8 + 24 + 5 + 4, with: .max - 1), // plateau base near overflow
        ]
        for data in cases {
            #expect(UsageHistoryCodec.decode(data) == .blocked)
            let persistence = InMemoryUsageHistoryPersistence(data: data)
            let history = store(persistence)
            #expect(history.isBlocked)
            await history.flushAndWait()
            #expect(persistence.data == data)
        }
        #expect(UsageHistoryCodec.decode(good) == .state(state))
    }

    /// M2: the series and byte limits hold after a load as well as after recording.
    @Test func theLimitsAreEnforcedOnLoad() {
        var state = Self.worstCase()
        let extra = HistoryOwner.mint()
        for window in 0..<20 {
            var series = state.series.values.first!
            series.owner = extra
            series.windowID = "extra-\(window)"
            series.tail = series.tail.map { var plateau = $0; plateau.lastSeen += 1; return plateau }
            state.series[series.key] = series
        }
        let history = store(InMemoryUsageHistoryPersistence(data: UsageHistoryCodec.encode(state)))
        #expect(history.state.series.count <= HistoryLimits.maximumSeries)
        #expect(UsageHistoryCodec.encodedSize(of: history.state) <= HistoryLimits.maximumBytes)
        #expect(history.hasUnsavedChanges)
    }

    @Test func overLongWindowIdsAreNotRecorded() {
        var state = UsageHistoryState()
        let long = String(repeating: "w", count: HistoryLimits.maximumStringBytes + 1)
        #expect(state.record(observation(at: 0, used: 10, window: long), owner: ref.owner) == .ignored)
        #expect(state.series.isEmpty)
    }

    // MARK: File persistence

    @Test func theFileIsWrittenAtomicallyWithOwnerOnlyPermissions() async throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Pacemark").appendingPathComponent(FileUsageHistoryPersistence.fileName)
        let persistence = FileUsageHistoryPersistence(url: url)
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        await history.flushAndWait()
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == [FileUsageHistoryPersistence.fileName])
        // Cold load in a new store.
        #expect(store(persistence).series(owner: ref.owner, windowID: "weekly")?.tail.count == 1)
    }

    /// R10: an interrupted replacement leaves the previous file whole; the stray temporary
    /// file is never read and the next write clears it.
    @Test func anInterruptedReplacementKeepsThePreviousFile() async throws {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(FileUsageHistoryPersistence.fileName)
        let persistence = FileUsageHistoryPersistence(url: url)
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        await history.flushAndWait()
        let before = try Data(contentsOf: url)
        // A crash mid-write: half a new envelope in a temporary file beside the real one.
        let stray = folder.appendingPathComponent(".usage-history.v1.\(UUID().uuidString).tmp")
        try UsageHistoryCodec.encode(Self.worstCase()).prefix(1_000).write(to: stray)

        let relaunched = store(persistence)
        #expect(!relaunched.isBlocked)
        #expect(try Data(contentsOf: url) == before)
        relaunched.record([observation(at: 5, used: 11)], for: ref)
        await relaunched.flushAndWait()
        #expect(!FileManager.default.fileExists(atPath: stray.path))
        #expect(store(persistence).series(owner: ref.owner, windowID: "weekly")?.tail.count == 2)
    }

    @Test func aFailedWriteKeepsTheOldBytesAndRetries() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        await history.flushAndWait()
        let saved = persistence.data
        persistence.failsWrites = true
        history.record([observation(at: 5, used: 11)], for: ref)
        await history.flushAndWait()
        #expect(persistence.data == saved)
        #expect(history.hasUnsavedChanges)
        persistence.failsWrites = false
        await history.flushAndWait()
        #expect(store(persistence).series(owner: ref.owner, windowID: "weekly")?.tail.count == 2)
    }

    // MARK: Debounce and load

    /// §1/R10: at most one write per dirty period; the timer flushes once.
    @Test func writesAreDebouncedToTheMaximumDirtyAge() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let gate = AsyncGate()
        let history = UsageHistoryStore(persistence: persistence, maxDirtyAge: 60, now: { Self.start },
                                        sleep: { delay in
                                            #expect(delay == .seconds(60))
                                            await gate.wait()
                                        })
        for minute in 0..<10 { history.record([observation(at: Double(minute), used: Double(minute))], for: ref) }
        #expect(persistence.writeCount == 0)
        await gate.open()
        await waitForCondition { persistence.writeCount == 1 }
        await history.waitForPendingWrites()
        #expect(persistence.writeCount == 1)
        #expect(!history.hasUnsavedChanges)
    }

    @Test func sleepFlushesAtOnce() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        history.noteSystemWillSleep()
        await history.waitForPendingWrites()
        #expect(persistence.writeCount == 1)
    }

    @Test func loadingPrunesSeriesPastRetention() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        await history.flushAndWait()
        #expect(UsageHistoryStore(persistence: persistence, now: { Self.start.addingTimeInterval(13 * 86_400) })
            .state.series.count == 1)
        let later = UsageHistoryStore(persistence: persistence, now: { Self.start.addingTimeInterval(14 * 86_400) })
        #expect(later.state.series.isEmpty)
    }

    /// M3: a cold load that pruned something writes the pruned state back.
    @Test func aColdLoadThatPrunesWritesThePrunedStateBack() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        await history.flushAndWait()
        let writes = persistence.writeCount
        let later = UsageHistoryStore(persistence: persistence, now: { Self.start.addingTimeInterval(14 * 86_400) },
                                      sleep: { _ in })
        await waitForCondition { persistence.writeCount > writes }
        await later.waitForPendingWrites()
        #expect(UsageHistoryCodec.decode(persistence.data!) == .state(UsageHistoryState()))
        // An unchanged load writes nothing.
        let unchanged = InMemoryUsageHistoryPersistence(data: persistence.data)
        let quiet = UsageHistoryStore(persistence: unchanged, now: { Self.start }, sleep: { _ in })
        await quiet.waitForPendingWrites()
        #expect(unchanged.writeCount == 0)
        #expect(!quiet.hasUnsavedChanges)
    }

    // MARK: Forget History (A1, generation barrier)

    @Test func forgetHistoryDuringAPendingWriteLeavesNothingAcrossRelaunch() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        history.flushNow()        // queued, not yet written
        let erased = await history.forgetAll()
        #expect(erased)
        #expect(history.state.series.isEmpty)
        #expect(history.pendingErase == nil)

        let relaunched = store(persistence)
        #expect(relaunched.state.series.isEmpty)
        #expect(relaunched.state.generation == 1)
        // Recording resumes after Forget, at the new generation.
        relaunched.record([observation(at: 10, used: 12)], for: ref)
        await relaunched.flushAndWait()
        #expect(store(persistence).state.series.count == 1)
    }

    /// A1: a failing replacement does not report success; removing the file erases instead,
    /// so the old reading does not return at the next launch.
    @Test func forgetWithAFailingReplacementStillErasesAcrossRelaunch() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        await history.flushAndWait()
        persistence.failsWrites = true
        #expect(await history.forgetAll())
        #expect(store(persistence).state.series.isEmpty)
    }

    /// A1: when the erase cannot reach the disk at all, Forget reports failure, the erase
    /// stays pending, and the next flush (here: quit) finishes it once the disk recovers.
    @Test func aFailedEraseIsReportedKeptPendingAndRetried() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        await history.flushAndWait()
        persistence.failsWrites = true
        persistence.failsRemoval = true
        #expect(await history.forgetAll() == false)
        #expect(history.pendingErase == 1)
        #expect(history.hasUnsavedChanges)
        #expect(history.state.series.isEmpty)
        // Still failing: a flush retries and keeps it pending.
        await history.flushAndWait()
        #expect(history.pendingErase == 1)
        persistence.failsWrites = false
        persistence.failsRemoval = false
        await history.flushAndWait()
        #expect(history.pendingErase == nil)
        #expect(store(persistence).state.series.isEmpty)
    }

    @Test func aWriteOlderThanTheNewestEraseIsDropped() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let writer = UsageHistoryWriter(persistence: persistence, barrier: 0)
        var stale = UsageHistoryState()
        stale.record(observation(at: 0, used: 10), owner: ref.owner)
        #expect(await writer.erase(generation: 3))
        #expect(await writer.write(stale))
        #expect(UsageHistoryCodec.decode(persistence.data!) == .state(UsageHistoryState(generation: 3)))
        stale.generation = 3
        #expect(await writer.write(stale))
        #expect(UsageHistoryCodec.decode(persistence.data!) == .state(stale))
    }

    /// Forget History is the user's explicit request, so it replaces even a file this build
    /// could not read, and the store records again afterwards.
    @Test func forgetHistoryReplacesABlockedFile() async {
        var future = UsageHistoryCodec.encode(UsageHistoryState())
        future[4] = 9
        let persistence = InMemoryUsageHistoryPersistence(data: future)
        let history = store(persistence)
        #expect(await history.forgetAll())
        #expect(!history.isBlocked)
        #expect(UsageHistoryCodec.decode(persistence.data!) == .state(UsageHistoryState(generation: 1)))
    }

    /// R10: account deletion bumps the generation and reaches the disk at once.
    @Test func purgingAnOwnerBumpsTheGenerationAndWritesNow() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        history.purge(owner: ref.owner)
        await history.waitForPendingWrites()
        #expect(history.state.generation == 1)
        #expect(store(persistence).state.series.isEmpty)
    }

    @Test func aStoreThatAcceptsNoRecordingsRecordsNothing() {
        let history = UsageHistoryStore(persistence: InMemoryUsageHistoryPersistence(), acceptsRecordings: false)
        #expect(history.record([observation(at: 0, used: 10)], for: ref).isEmpty)
        #expect(history.state.series.isEmpty)
    }

    @Test func theReadingSurfaceExposesSeriesPerOwnerAndTheLastWake() {
        let history = store(InMemoryUsageHistoryPersistence())
        let reader: any UsageHistoryReading = history
        history.record([observation(at: 0, used: 10), observation(at: 0, used: 20, window: "fiveHour")], for: ref)
        history.noteSystemDidWake()
        #expect(reader.series(owner: ref.owner).map(\.windowID) == ["fiveHour", "weekly"])
        #expect(reader.lastWakeAt == Self.start.addingTimeInterval(3_600))
    }
}

/// M8: the cold-load budget, measured from a file-backed fixture. CI runs this suite in its
/// one-at-a-time step, not under the parallel test load, so it measures the load and not the
/// runner's contention.
@MainActor
struct UsageHistoryLoadBudgetTests {
    @Test func theWorstCaseLoadsFromAFileUnderFiftyMilliseconds() throws {
        let folder = try UsageHistoryStoreTests.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(FileUsageHistoryPersistence.fileName)
        let state = UsageHistoryStoreTests.worstCase()
        try FileUsageHistoryPersistence(url: url).replace(with: UsageHistoryCodec.encode(state))
        var timings: [Duration] = []
        for _ in 0..<7 {
            let clock = ContinuousClock()
            var loaded: UsageHistoryStore?
            timings.append(clock.measure {
                loaded = UsageHistoryStore(persistence: FileUsageHistoryPersistence(url: url),
                                           now: { UsageHistoryStoreTests.start.addingTimeInterval(3_600) })
            })
            #expect(loaded?.state.series.count == HistoryLimits.maximumSeries)
        }
        let median = timings.sorted()[3]
        #expect(median < .milliseconds(50), "median cold load \(median)")
    }
}

/// A one-shot gate a test opens to let a suspended task continue.
actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

@MainActor
func waitForCondition(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<1_000 where !condition() {
        try? await Task.sleep(for: .milliseconds(2))
    }
}
