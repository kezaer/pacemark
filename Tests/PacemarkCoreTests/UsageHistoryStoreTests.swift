import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 §1 and R10: the envelope, its bounds, the serialized writer and Forget History. Every
/// file here lives in a fresh temporary folder; nothing touches Application Support.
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
    static func worstCase() -> UsageHistoryState {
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
                                        start: .refill, behavior: .scheduled, precision: .exact, nonMonotone: account % 2 == 0),
                    tail: tail,
                    bins: (0..<HistoryLimits.binCount).map { HistoryBin(maxTenths: UInt16($0 * 20), livePolls: 999, afterGap: true) },
                    previous: HistoryCycleSummary(
                        deadline: base, duration: 604_800, start: .unknown, endedBy: .refill, lastObservedAt: base - 60,
                        lastTenths: 1_000, sawExhaustion: true, nonMonotone: false, hadGap: true,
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
    }

    /// §1 test: worst case encodes < 1.5 MB and loads < 50 ms.
    @Test func theWorstCaseEncodesUnderOneAndAHalfMegabytesAndLoadsUnderFiftyMilliseconds() throws {
        let state = Self.worstCase()
        #expect(state.series.count == HistoryLimits.maximumSeries)
        let data = UsageHistoryCodec.encode(state)
        #expect(data.count < 1_500_000, "\(data.count) bytes")
        #expect(HistoryLimits.maximumSeries * UsageHistoryCodec.maximumSeriesBytes < 1_500_000)
        let persistence = InMemoryUsageHistoryPersistence(data: data)
        var timings: [Duration] = []
        for _ in 0..<5 {
            let clock = ContinuousClock()
            var loaded: UsageHistoryStore?
            timings.append(clock.measure { loaded = store(persistence) })
            #expect(loaded?.state.series.count == HistoryLimits.maximumSeries)
        }
        let median = timings.sorted()[2]
        #expect(median < .milliseconds(50), "median load \(median)")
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

    // MARK: Debounce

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

    // MARK: Forget History (generation barrier)

    @Test func forgetHistoryDuringAPendingWriteLeavesNothingAcrossRelaunch() async {
        let persistence = InMemoryUsageHistoryPersistence()
        let history = store(persistence)
        history.record([observation(at: 0, used: 10)], for: ref)
        history.flushNow()        // queued, not yet written
        history.forgetAll()       // queued after it
        #expect(history.state.series.isEmpty)
        await history.waitForPendingWrites()

        let relaunched = store(persistence)
        #expect(relaunched.state.series.isEmpty)
        #expect(relaunched.state.generation == 1)
        // Recording resumes after Forget, at the new generation.
        relaunched.record([observation(at: 10, used: 12)], for: ref)
        await relaunched.flushAndWait()
        #expect(store(persistence).state.series.count == 1)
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
        history.forgetAll()
        await history.waitForPendingWrites()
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
