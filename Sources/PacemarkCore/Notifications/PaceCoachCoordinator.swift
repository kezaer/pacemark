import Foundation

// P3/P4 package 2: the delivery contract (R2). proposal → submitted → accepted:
// - proposals are made only from an accepted live merge, after display reconciliation;
// - they wait in a coalescing window (45 s with two or more tracked accounts, none with one);
// - at flush every member is rechecked (owner, cycle, eligibility, mute, switches, scope and
//   the preference revision) and the survivors become at most one banner per category,
//   warnings first, praise deferred when a warning posts in the same wave;
// - cap capacity is reserved while a banner is submitted; deliveries and caps are committed
//   only when the poster accepts, against the members' original owners; a rejected banner
//   commits nothing and its members stay owed.

/// Runs a flush later. Injected so tests and the replay decide when the coalescing window ends.
public protocol PaceCoachScheduling: Sendable {
    @MainActor func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void)
}

public struct TaskPaceCoachScheduler: PaceCoachScheduling {
    public init() {}

    @MainActor public func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            work()
        }
    }
}

@MainActor
public final class PaceCoachCoordinator {
    /// §3.5 / R2: how long proposals wait for others when several accounts are tracked.
    public static let coalescingDelay: TimeInterval = 45

    /// One recorded live observation of one visible window, from the merge that recorded it.
    public struct Input: Sendable {
        public let ref: HistorySeriesRef
        public let observation: HistoryObservation
        public let outcome: HistoryRecordOutcome
        public let kind: WindowKind

        public init(ref: HistorySeriesRef, observation: HistoryObservation, outcome: HistoryRecordOutcome, kind: WindowKind) {
            self.ref = ref
            self.observation = observation
            self.outcome = outcome
            self.kind = kind
        }
    }

    /// What the store knows about the merging account.
    public struct AccountContext: Sendable {
        public let providerName: String
        public let accountLabel: String?
        public let trackedAccounts: Int
        public let settings: PaceCoachSettings

        public init(providerName: String, accountLabel: String?, trackedAccounts: Int, settings: PaceCoachSettings) {
            self.providerName = providerName
            self.accountLabel = accountLabel
            self.trackedAccounts = trackedAccounts
            self.settings = settings
        }
    }

    /// The store's current view at flush and on a banner click: its settings and, for every
    /// engine row the coach may evaluate (attached, not merged away, not being removed), the
    /// owner its readings are recorded under.
    public struct LiveState: Sendable {
        public let settings: PaceCoachSettings
        public let owners: [AccountKey: HistoryOwner]

        public init(settings: PaceCoachSettings, owners: [AccountKey: HistoryOwner]) {
            self.settings = settings
            self.owners = owners
        }
    }

    public let ledger: PaceCoachLedger
    public var liveState: (@MainActor () -> LiveState)?
    /// Replay harness and tests: every evaluation and every banner outcome.
    public var didEvaluate: (@MainActor (PaceLimitRef, PaceCoachReading, [PaceCoachDecision]) -> Void)?
    public var didComplete: (@MainActor (NotificationContent, Bool) -> Void)?
    public var calendar: Calendar

    private let poster: any NotificationPosting
    private let scheduler: any PaceCoachScheduling
    private let now: @Sendable () -> Date
    /// At most one proposal per limit waits; a later evaluation replaces it with fresher copy.
    private(set) var pending: [HistorySeriesKey: PaceCoachMember] = [:]
    private var flushScheduled = false
    private var reserved: [PaceCoachCategory: Int] = [:]
    private var inFlight: Set<String> = []
    private var pendingPosts: [UUID: Task<Void, Never>] = [:]

    public init(
        poster: any NotificationPosting,
        ledger: PaceCoachLedger = PaceCoachLedger(),
        scheduler: any PaceCoachScheduling = TaskPaceCoachScheduler(),
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.poster = poster
        self.ledger = ledger
        self.scheduler = scheduler
        self.calendar = calendar
        self.now = now
    }

    public var pendingMembers: [PaceCoachMember] { pending.values.sorted { $0.id < $1.id } }
    public var hasScheduledFlush: Bool { flushScheduled }

    // MARK: Evaluation

    /// One accepted live merge of `account`: advance each limit's decision state, then propose
    /// what is owed and allowed. Only the store calls this, and only for an evaluable row.
    public func receive(account: AccountKey, inputs: [Input], context: AccountContext, now: Date) {
        for input in inputs {
            let reading = PaceCoachReading(observation: input.observation, outcome: input.outcome)
            let ref = PaceLimitRef(slot: input.ref.slot, owner: input.ref.owner, windowID: input.observation.windowID)
            var record = ledger.record(for: ref.seriesKey)
                ?? PaceCoachLimitRecord(key: ref.seriesKey, duration: reading.duration, now: reading.observedAt)
            let gap = TimeInterval(HistoryLimits.gapThreshold(effectiveInterval: input.observation.effectiveInterval))
            let decisions = PaceCoachRules.advance(&record, with: reading, tolerance: context.settings.tolerance, evaluationGap: gap)
            ledger.update(record)
            didEvaluate?(ref, reading, decisions)
            propose(record: record, ref: ref, kind: input.kind, reading: reading, context: context, now: now)
        }
        ledger.prune(now: now)
        guard !pending.isEmpty, !flushScheduled else { return }
        if context.trackedAccounts > 1 {
            flushScheduled = true
            scheduler.schedule(after: Self.coalescingDelay) { [weak self] in self?.flush() }
        } else {
            flush()
        }
    }

    private func propose(
        record: PaceCoachLimitRecord, ref: PaceLimitRef, kind: WindowKind, reading: PaceCoachReading,
        context: AccountContext, now: Date
    ) {
        let candidates = record.owed.filter {
            context.settings.allows($0.moment, kind: kind, slot: ref.slot) && PaceCoachRules.isProposable($0, in: record, now: now)
        }
        guard let owed = PaceCoachRules.strongest(candidates) else {
            pending.removeValue(forKey: ref.seriesKey)
            return
        }
        let member = PaceCoachMember(
            ref: ref, moment: owed.moment, cycleIndex: record.cycleIndex, stintStartedAt: owed.stintStartedAt,
            evidenceAt: owed.evidenceAt, kind: kind, providerName: context.providerName,
            accountLabel: context.accountLabel, reading: reading, direction: owed.direction,
            revision: context.settings.revision
        )
        guard !inFlight.contains(member.id) else { return }
        pending[ref.seriesKey] = member
    }

    // MARK: Flush and delivery

    /// Ends the coalescing window. Public for the scheduler and for tests.
    public func flush() {
        flushScheduled = false
        let waiting = pending.values.sorted { $0.id < $1.id }
        pending = [:]
        guard let live = liveState?() else { return }
        let date = now()
        let valid = waiting.filter { isStillValid($0, live: live, now: date) }
        var warningSubmitted = false
        for category in PaceCoachCategory.allCases {
            let members = valid.filter { $0.moment.category == category }
            guard !members.isEmpty else { continue }
            // §3.5: praise waits for a later wave when a warning posts in this one; it stays owed.
            if category == .praise, warningSubmitted { continue }
            let used = ledger.acceptedToday(category, now: date, calendar: calendar) + reserved[category, default: 0]
            guard used < category.dailyCap else { continue }
            submit(members, category: category, now: date)
            if category == .warning { warningSubmitted = true }
        }
    }

    /// R2: the flush recheck. A member whose row changed login, merged away or left; whose cycle
    /// moved on; whose moment is no longer owed or allowed; that is muted; or that was proposed
    /// under other preferences is dropped.
    func isStillValid(_ member: PaceCoachMember, live: LiveState, now: Date) -> Bool {
        guard live.owners[member.ref.slot] == member.ref.owner,
              member.revision == live.settings.revision,
              live.settings.allows(member.moment, kind: member.kind, slot: member.ref.slot),
              !inFlight.contains(member.id),
              let record = ledger.record(for: member.ref.seriesKey), record.cycleIndex == member.cycleIndex,
              let owed = record.owed.first(where: { $0.moment == member.moment && $0.stintStartedAt == member.stintStartedAt })
        else { return false }
        return PaceCoachRules.isProposable(owed, in: record, now: now)
    }

    private func submit(_ members: [PaceCoachMember], category: PaceCoachCategory, now: Date) {
        guard let content = PaceCoachContent.banner(members, now: now, timeZone: calendar.timeZone,
                                                    locale: calendar.locale ?? .current) else { return }
        reserved[category, default: 0] += 1
        let ids = Set(members.map(\.id))
        inFlight.formUnion(ids)
        let poster = poster
        let id = UUID()
        // Main-actor isolated, so the body cannot run before this assignment lands.
        pendingPosts[id] = Task { @MainActor in
            let accepted = await poster.post(content)
            self.complete(members, ids: ids, category: category, content: content, accepted: accepted)
            self.pendingPosts[id] = nil
        }
    }

    private func complete(
        _ members: [PaceCoachMember], ids: Set<String>, category: PaceCoachCategory, content: NotificationContent, accepted: Bool
    ) {
        reserved[category, default: 1] -= 1
        inFlight.subtract(ids)
        if accepted {
            let date = now()
            ledger.noteAccepted(category, at: date, calendar: calendar)
            for member in members {
                // Against the original owner (R2); a purged owner's record is not recreated.
                ledger.modify(member.ref.seriesKey) { record in
                    guard record.cycleIndex == member.cycleIndex else { return }
                    PaceCoachRules.commitDelivery(&record, moment: member.moment, stint: member.stintStartedAt, at: date)
                }
            }
        }
        didComplete?(content, accepted)
    }

    /// Awaits every banner submitted so far and its commit. Tests use it to settle.
    public func waitForPendingPosts() async {
        while let post = pendingPosts.values.first {
            await post.value
        }
    }

    // MARK: Actions and lifecycle

    /// §3.9 Mute until reset, from a banner action or the grouped banner's chooser. Each limit
    /// is revalidated (R8): its owner must still be recorded by an evaluable row and its cycle
    /// must be the one the banner was about. Returns the limits that were muted.
    @discardableResult
    public func mute(_ limits: [PaceBannerPayload.Limit], now: Date) -> [PaceBannerPayload.Limit] {
        let owners = Set(liveState?().owners.values.map { $0 } ?? [])
        var muted: [PaceBannerPayload.Limit] = []
        for limit in limits {
            let owner = HistoryOwner(raw: limit.owner)
            let key = HistorySeriesKey(owner: owner, windowID: limit.windowID)
            guard owners.contains(owner) else { continue }
            let changed = ledger.modify(key) { record in
                guard record.cycleIndex == limit.cycleIndex else { return }
                record.mute = PaceCoachMute(cycleIndex: record.cycleIndex, deadline: record.cycleDeadline, mutedAt: now)
            }
            if changed, ledger.record(for: key)?.isMuted == true {
                muted.append(limit)
                pending.removeValue(forKey: key)
            }
        }
        return muted
    }

    /// The limits of a payload that can still be acted on (owner evaluable, same cycle).
    public func actionableLimits(_ limits: [PaceBannerPayload.Limit]) -> [PaceBannerPayload.Limit] {
        let owners = Set(liveState?().owners.values.map { $0 } ?? [])
        return limits.filter { limit in
            let owner = HistoryOwner(raw: limit.owner)
            guard owners.contains(owner),
                  let record = ledger.record(for: HistorySeriesKey(owner: owner, windowID: limit.windowID))
            else { return false }
            return record.cycleIndex == limit.cycleIndex && !record.isMuted
        }
    }

    public func retain(owners: Set<HistoryOwner>) {
        ledger.retain(owners: owners)
        pending = pending.filter { owners.contains($0.key.owner) }
    }

    public func purge(owner: HistoryOwner) {
        ledger.purge(owner: owner)
        pending = pending.filter { $0.key.owner != owner }
    }
}
