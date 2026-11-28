import Foundation

/// What later packages read (§1 API). Pure reads of the in-memory state.
@MainActor
public protocol UsageHistoryReading: AnyObject {
    func series(owner: HistoryOwner, windowID: String) -> HistorySeries?
    func previousCycle(owner: HistoryOwner, windowID: String) -> HistoryCycleSummary?
}

/// The one serialized writer, off the main actor (R10). It encodes a state copy and replaces
/// the file. A write older than the newest erase is dropped (the generation barrier), so a
/// queued write can never recreate data Forget History erased.
actor UsageHistoryWriter {
    private let persistence: any UsageHistoryPersisting
    private var barrier: UInt64

    init(persistence: any UsageHistoryPersisting, barrier: UInt64) {
        self.persistence = persistence
        self.barrier = barrier
    }

    /// False when the replacement failed; the store marks itself dirty again.
    func write(_ state: UsageHistoryState) -> Bool {
        guard !(state.generation < barrier) else { return true }
        barrier = state.generation
        do {
            try persistence.replace(with: UsageHistoryCodec.encode(state))
            return true
        } catch {
            return false
        }
    }

    /// Forget History: an empty envelope at the new generation, written even over a file
    /// this build could not read, because the user asked for it to go.
    func erase(generation: UInt64) -> Bool {
        barrier = max(barrier, generation)
        do {
            try persistence.replace(with: UsageHistoryCodec.encode(UsageHistoryState(generation: generation)))
            return true
        } catch {
            return false
        }
    }
}

/// The shared usage history (§1, R1, R10). Main-actor state, mutated only by `UsageStore`'s
/// accepted live merges and its ownership transitions, written by `UsageHistoryWriter` at most
/// once per `maxDirtyAge` plus on sleep, quit and Forget History.
@MainActor
public final class UsageHistoryStore: UsageHistoryReading {
    public private(set) var state: UsageHistoryState
    /// The stored envelope has a version or body this build cannot read. Nothing is recorded
    /// or written until Forget History replaces it.
    public private(set) var isBlocked: Bool
    /// Replay harness and tests: called after each observation is recorded.
    public var didRecord: (@MainActor (HistorySeriesRef, HistoryObservation, HistoryRecordOutcome) -> Void)?

    private let writer: UsageHistoryWriter
    private let maxDirtyAge: Duration
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async -> Void
    private var isDirty = false
    private var flushTask: Task<Void, Never>?
    private var writeChain: Task<Void, Never>?

    /// Loads synchronously: the worst case decodes well inside 50 ms (tested), and recording
    /// must not begin before the stored series are in memory.
    public init(
        persistence: any UsageHistoryPersisting,
        maxDirtyAge: TimeInterval = 60,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        var loaded = UsageHistoryState()
        var blocked = false
        do {
            if let data = try persistence.read() {
                switch UsageHistoryCodec.decode(data) {
                case .state(let state): loaded = state
                case .blocked: blocked = true
                }
            }
        } catch {
            // Unreadable right now (permissions, a locked volume): do not risk writing over it.
            blocked = true
        }
        loaded.prune(now: now())
        state = loaded
        isBlocked = blocked
        writer = UsageHistoryWriter(persistence: persistence, barrier: loaded.generation)
        self.maxDirtyAge = .seconds(maxDirtyAge)
        self.now = now
        self.sleep = sleep
    }

    // MARK: Reading

    public func series(owner: HistoryOwner, windowID: String) -> HistorySeries? {
        state.series[HistorySeriesKey(owner: owner, windowID: windowID)]
    }

    public func previousCycle(owner: HistoryOwner, windowID: String) -> HistoryCycleSummary? {
        series(owner: owner, windowID: windowID)?.previous
    }

    public func series(owner: HistoryOwner) -> [HistorySeries] {
        state.series.values.filter { $0.owner == owner }.sorted { $0.windowID < $1.windowID }
    }

    // MARK: Recording (UsageStore.merge only)

    @discardableResult
    public func record(_ observations: [HistoryObservation], for ref: HistorySeriesRef) -> [HistoryRecordOutcome] {
        guard !isBlocked else { return [] }
        var outcomes: [HistoryRecordOutcome] = []
        for observation in observations {
            let outcome = state.record(observation, owner: ref.owner)
            outcomes.append(outcome)
            if outcome.recorded { markDirty() }
            didRecord?(ref, observation, outcome)
        }
        return outcomes
    }

    // MARK: Ownership (R1)

    public func handOver(from source: HistoryOwner, to target: HistoryOwner) {
        guard !isBlocked else { return }
        let before = state.series.count
        state.handOver(from: source, to: target)
        if state.series.count != before || state.owners.contains(target) { markDirty() }
    }

    /// Account deletion, reset, or a replaced extra (R10: bumps the generation barrier).
    public func purge(owner: HistoryOwner) {
        guard !isBlocked, state.owners.contains(owner) else { return }
        state.purge(owner: owner)
        state.generation &+= 1
        markDirty()
        flushNow()
    }

    /// Drops every series whose owner nothing references (launch repair and after an
    /// ownership change committed to the default-login records).
    public func retain(owners: Set<HistoryOwner>) {
        guard !isBlocked else { return }
        let orphaned = state.owners.subtracting(owners)
        guard !orphaned.isEmpty else { return }
        state.retain(owners: owners)
        state.generation &+= 1
        markDirty()
        flushNow()
    }

    // MARK: Power (SystemWake seam)

    public func noteSystemDidWake() {
        guard !isBlocked else { return }
        state.noteWake(at: now())
        markDirty()
    }

    public func noteSystemWillSleep() {
        flushNow()
    }

    // MARK: Forget History

    /// Erases every series now, in memory and on disk, and bumps the generation barrier so a
    /// write already queued cannot bring them back.
    public func forgetAll() {
        let generation = state.generation &+ 1
        state = UsageHistoryState(generation: generation)
        isBlocked = false
        isDirty = false
        flushTask?.cancel()
        flushTask = nil
        enqueue { writer in _ = await writer.erase(generation: generation) }
    }

    // MARK: Writing

    /// Writes the current state now (sleep, quit, Settings actions).
    public func flushNow() {
        flushTask?.cancel()
        flushTask = nil
        guard isDirty, !isBlocked else { return }
        isDirty = false
        state.prune(now: now())
        let snapshot = state
        enqueue { [weak self] writer in
            let written = await writer.write(snapshot)
            if !written { await self?.markDirty() }
        }
    }

    /// Quit: write and wait for every queued write.
    public func flushAndWait() async {
        flushNow()
        await waitForPendingWrites()
    }

    /// Awaits every write queued so far. Tests use it to settle.
    public func waitForPendingWrites() async {
        await writeChain?.value
    }

    public var hasUnsavedChanges: Bool { isDirty }

    private func markDirty() {
        isDirty = true
        guard flushTask == nil else { return }
        let delay = maxDirtyAge
        let sleep = self.sleep
        flushTask = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled else { return }
            self?.flushTask = nil
            self?.flushNow()
        }
    }

    /// FIFO: each write waits for the one before it, so an erase queued after a write lands
    /// after it, and a write queued after an erase carries the newer generation.
    private func enqueue(_ operation: @escaping @Sendable (UsageHistoryWriter) async -> Void) {
        let previous = writeChain
        let writer = self.writer
        writeChain = Task {
            await previous?.value
            await operation(writer)
        }
    }
}
