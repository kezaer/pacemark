import Foundation

/// What later packages read (§1 API, S2). Pure reads of the in-memory state.
@MainActor
public protocol UsageHistoryReading: AnyObject {
    func series(owner: HistoryOwner, windowID: String) -> HistorySeries?
    func series(owner: HistoryOwner) -> [HistorySeries]
    func previousCycle(owner: HistoryOwner, windowID: String) -> HistoryCycleSummary?
    /// The last system wake: no tick or silence evidence spans it.
    var lastWakeAt: Date? { get }
}

/// The one serialized writer, off the main actor (R10). It encodes a state copy and replaces
/// the file. A write older than the newest erase or write is dropped (the generation barrier),
/// so a queued write can never recreate data Forget History erased.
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

    /// Forget History: an empty envelope at the new generation, written even over a file this
    /// build could not read, because the user asked for it to go. If the replacement fails
    /// (a full disk), removing the file erases just as well. False only when both fail.
    func erase(generation: UInt64) -> Bool {
        barrier = max(barrier, generation)
        do {
            try persistence.replace(with: UsageHistoryCodec.encode(UsageHistoryState(generation: generation)))
            return true
        } catch {
            do {
                try persistence.remove()
                return true
            } catch {
                return false
            }
        }
    }
}

/// The shared usage history (§1, R1, R10). Main-actor state, mutated only by `UsageStore`'s
/// accepted live merges and its ownership transitions, written by `UsageHistoryWriter` at most
/// once per `maxDirtyAge` plus on sleep, quit, purge and Forget History.
@MainActor
public final class UsageHistoryStore: UsageHistoryReading {
    public private(set) var state: UsageHistoryState
    /// The stored envelope has a version or body this build cannot read. Nothing is recorded
    /// or written until Forget History replaces it.
    public private(set) var isBlocked: Bool
    /// A Forget History whose erase has not reached the disk yet (A1). Every flush retries it
    /// before anything else is written.
    public private(set) var pendingErase: UInt64? {
        didSet { if (oldValue == nil) != (pendingErase == nil) { onErasePendingChange?(pendingErase != nil) } }
    }
    /// L2: told when an erase becomes pending or finally reaches the disk, so Settings can
    /// clear its failure message after an automatic retry succeeds.
    public var onErasePendingChange: (@MainActor (Bool) -> Void)?
    /// M9: the erase already queued on the writer, so a second flush does not queue the same
    /// generation's erase again behind a newer snapshot write.
    private var queuedErase: UInt64?
    /// R1 (fix round 3): the newest generation an erase or a write actually put on disk. A
    /// Forget superseded by a newer one reports success only if this covers it.
    private var durableGeneration: UInt64
    /// False for a store that exists only so Settings can offer Forget History (QA fixtures);
    /// it never records.
    public let acceptsRecordings: Bool
    /// Replay harness and tests: called after each observation is recorded.
    public var didRecord: (@MainActor (HistorySeriesRef, HistoryObservation, HistoryRecordOutcome) -> Void)?

    private let writer: UsageHistoryWriter
    private let maxDirtyAge: Duration
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async -> Void
    private var isDirty = false
    private var flushTask: Task<Void, Never>?
    private var writeChain: Task<Void, Never>?

    /// Loads synchronously: the worst case decodes well inside 50 ms (measured in CI on its
    /// own), and recording must not begin before the stored series are in memory. A loaded
    /// state that pruning or the limits changed is written back (M3).
    public init(
        persistence: any UsageHistoryPersisting,
        maxDirtyAge: TimeInterval = 60,
        acceptsRecordings: Bool = true,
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
        // Pruning and the limits only ever drop whole series, so a count tells whether the
        // load changed anything (a deep comparison would cost more than the decode, M8).
        let decodedCount = loaded.series.count
        // F6 (fix round 4): the generation only orders this process's writes and erases; the
        // file just seeds it. A seed too close to the top to keep increasing starts again
        // from zero, so an erase's generation is always above every durable one.
        if loaded.generation > HistoryLimits.maximumLoadedGeneration { loaded.generation = 0 }
        loaded.prune(now: now())
        loaded.enforceLimits(protecting: nil)
        state = loaded
        isBlocked = blocked
        self.acceptsRecordings = acceptsRecordings
        writer = UsageHistoryWriter(persistence: persistence, barrier: loaded.generation)
        durableGeneration = blocked ? 0 : loaded.generation
        self.maxDirtyAge = .seconds(maxDirtyAge)
        self.now = now
        self.sleep = sleep
        if loaded.series.count != decodedCount { markDirty() }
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

    public var lastWakeAt: Date? { state.lastWakeAt.map(Date.init(historySeconds:)) }

    // MARK: Recording (UsageStore.merge only)

    @discardableResult
    public func record(_ observations: [HistoryObservation], for ref: HistorySeriesRef) -> [HistoryRecordOutcome] {
        guard !isBlocked, acceptsRecordings else { return [] }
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
        let before = state
        state.handOver(from: source, to: target)
        if state != before { markDirty() }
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

    /// A1: erases every series now in memory and returns only once the erase is durable on
    /// disk, true on success. On failure the erase stays pending: every later flush (sleep,
    /// quit, the next minute) retries it first, and Settings offers to try again.
    @discardableResult
    public func forgetAll() async -> Bool {
        let generation = state.generation &+ 1
        state = UsageHistoryState(generation: generation)
        isBlocked = false
        isDirty = false
        flushTask?.cancel()
        flushTask = nil
        pendingErase = generation
        if let result = await enqueueEraseInBackground(generation).value { return result }
        // R1 (fix round 3): superseded before it ran (a newer Forget, or a write since). Only a
        // covering erase or write that actually reached the disk makes this call a success.
        await waitForPendingWrites()
        return !(durableGeneration < generation)
    }

    // MARK: Writing

    /// Writes the current state now (sleep, quit, Settings actions), after any pending erase.
    public func flushNow() {
        flushTask?.cancel()
        flushTask = nil
        if let pendingErase, queuedErase != pendingErase { _ = enqueueEraseInBackground(pendingErase) }
        guard isDirty, !isBlocked else { return }
        isDirty = false
        state.prune(now: now())
        let snapshot = state
        enqueue { [weak self] writer in
            let written = await writer.write(snapshot)
            await self?.didWrite(snapshot.generation, succeeded: written)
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

    public var hasUnsavedChanges: Bool { isDirty || pendingErase != nil }

    private func didWrite(_ generation: UInt64, succeeded: Bool) {
        guard succeeded else { return markDirty() }
        durableGeneration = max(durableGeneration, generation)
        // A durable write of a state at or after the erase's generation erases as well.
        if let pendingErase, !(generation < pendingErase) { self.pendingErase = nil }
    }

    private func eraseIsStillPending(_ generation: UInt64) -> Bool {
        if queuedErase == generation { queuedErase = nil }
        return pendingErase == generation
    }

    private func didErase(_ generation: UInt64, succeeded: Bool) {
        if succeeded {
            durableGeneration = max(durableGeneration, generation)
            if pendingErase == generation { pendingErase = nil }
        } else {
            markDirty()
        }
    }

    /// The erase's own result, or nil when it was skipped because something newer settled it.
    private func enqueueEraseInBackground(_ generation: UInt64) -> Task<Bool?, Never> {
        let previous = writeChain
        let writer = self.writer
        queuedErase = generation
        let task = Task { [weak self] () -> Bool? in
            await previous?.value
            // M9: rechecked when it runs; a durable write since (or a newer Forget) settled it.
            guard await self?.eraseIsStillPending(generation) ?? false else { return nil }
            let erased = await writer.erase(generation: generation)
            await self?.didErase(generation, succeeded: erased)
            return erased
        }
        writeChain = Task { _ = await task.value }
        return task
    }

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
