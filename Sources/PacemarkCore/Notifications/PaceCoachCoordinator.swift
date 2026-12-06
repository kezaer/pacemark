import Foundation

// P3/P4 package 2: the delivery contract (R2). proposal → submitted → accepted:
// - proposals are made only from an accepted live merge, after display reconciliation;
// - they wait in a coalescing window (45 s with two or more tracked accounts, none with one);
// - at flush every member is rechecked against the CURRENT state (A3: the row is displayed,
//   its surface enabled and its window live in the same cycle; owner, record lifetime, cycle,
//   eligibility, mute, switches, scope and the preference revision), relabelled from the
//   display, and the survivors become at most one banner per category, warnings first,
//   praise deferred when a warning posts in the same wave;
// - cap capacity and each limit's W1 allowance are reserved while a banner is submitted (A6);
//   deliveries, caps and the banner's membership are committed in one update only when the
//   poster accepts, against the members' original owners and record lifetimes; a rejected
//   banner commits nothing and its members stay owed.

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
        /// A4 / N3: the history cycle the observation was recorded in (its identity is
        /// `firstObserved`), and the previous cycle's summary for package 3's P4 and F1.
        public let historyCycle: HistoryCycle?
        public let previousCycle: HistoryCycleSummary?

        public init(
            ref: HistorySeriesRef, observation: HistoryObservation, outcome: HistoryRecordOutcome, kind: WindowKind,
            historyCycle: HistoryCycle? = nil, previousCycle: HistoryCycleSummary? = nil
        ) {
            self.ref = ref
            self.observation = observation
            self.outcome = outcome
            self.kind = kind
            self.historyCycle = historyCycle
            self.previousCycle = previousCycle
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

    /// One window of a row as the display shows it now (A3).
    public struct LiveWindow: Sendable, Equatable {
        public let deadline: Date?
        public let isLive: Bool
        public let precision: ResetPrecision
        /// H1 (fix round 2): the window's current reading, as the meter shows it, so the flush
        /// recomputes the moment against it and the flush's clock.
        public let current: PaceCoachReading?

        public init(deadline: Date?, isLive: Bool, precision: ResetPrecision = .exact, current: PaceCoachReading? = nil) {
            self.deadline = deadline
            self.isLive = isLive
            self.precision = precision
            self.current = current
        }
    }

    /// One engine row the coach may evaluate or act on right now: displayed (not merged away,
    /// not remembered, not being removed), its surface enabled, attached to `owner`.
    public struct LiveRow: Sendable, Equatable {
        public let owner: HistoryOwner
        public let accountLabel: String?
        public let windows: [String: LiveWindow]
        public let providerName: String?

        public init(owner: HistoryOwner, accountLabel: String?, windows: [String: LiveWindow],
                    providerName: String? = nil) {
            self.owner = owner
            self.accountLabel = accountLabel
            self.windows = windows
            self.providerName = providerName
        }
    }

    /// The store's current view at flush and on a banner click.
    public struct LiveState: Sendable {
        public let settings: PaceCoachSettings
        public let rows: [AccountKey: LiveRow]

        public init(settings: PaceCoachSettings, rows: [AccountKey: LiveRow]) {
            self.settings = settings
            self.rows = rows
        }

        public var owners: [AccountKey: HistoryOwner] { rows.mapValues(\.owner) }
    }

    public let ledger: PaceCoachLedger
    public var liveState: (@MainActor () -> LiveState)?
    var hasUseItUpReminder: (@MainActor (PaceCoachMember) -> Bool)?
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
    /// A6: W1 banners in flight per limit, counted against its cooldown and allowance.
    private var reservedVeryFast: [HistorySeriesKey: [Date]] = [:]
    private var inFlight: [String: PaceCoachMember] = [:]
    private var pendingPosts: [UUID: Task<Void, Never>] = [:]
    /// Fix round 4 (M6): the sweep in flight, and whether another was asked for meanwhile.
    private var sweeping = false
    private var sweepAgain = false
    /// H3: the last evaluation of each limit, so a settled submission can re-propose what it
    /// held back without waiting for another poll.
    private var lastContext: [HistorySeriesKey: (ref: PaceLimitRef, kind: WindowKind, reading: PaceCoachReading,
                                                 context: AccountContext)] = [:]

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
    /// L2: the limits whose last evaluation is kept for a recheck (tests).
    var contextKeys: Set<HistorySeriesKey> { Set(lastContext.keys) }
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
            let decisions = PaceCoachRules.advance(&record, with: reading, tolerance: context.settings.tolerance,
                                                   evaluationGap: gap)
            lastContext[ref.seriesKey] = (ref, input.kind, reading, context)
            ledger.update(record)
            didEvaluate?(ref, reading, decisions)
            if decisions.contains(where: { if case .baselined = $0 { true } else if case .rebaselined = $0 { true } else { false } }) {
                // M1: proposals made before a new baseline do not survive it.
                pending.removeValue(forKey: ref.seriesKey)
            }
            propose(record: record, ref: ref, kind: input.kind, reading: reading, context: context, now: now)
        }
        ledger.prune(now: now)
        // L2 (fix round 3): contexts live only as long as their records.
        lastContext = lastContext.filter { ledger.records[$0.key] != nil }
        // M6 (fix round 4): every evaluation pass also checks queued callouts.
        reconcileQueuedPaceCallouts()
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
        let reservedW1 = reservedVeryFast[ref.seriesKey] ?? []
        let candidates = record.owed.filter {
            context.settings.allows($0.moment, kind: kind, slot: ref.slot)
                && PaceCoachRules.isProposable($0, in: record, now: now, reservedVeryFast: reservedW1)
        }
        guard let owed = PaceCoachRules.strongest(candidates) else {
            pending.removeValue(forKey: ref.seriesKey)
            return
        }
        let member = PaceCoachMember(
            ref: ref, moment: owed.moment, lifetime: record.lifetime, cycleIndex: record.cycleIndex,
            stintStartedAt: owed.stintStartedAt, evidenceAt: owed.evidenceAt, kind: kind,
            providerName: context.providerName, accountLabel: context.accountLabel, reading: reading,
            direction: owed.direction, revision: context.settings.revision
        )
        guard inFlight[member.id] == nil else { return }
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
        // A3: relabelled from the display immediately before submission. H1: the copy is
        // written from the current reading at the flush's clock.
        let valid = waiting.compactMap { member -> PaceCoachMember? in
            guard isStillValid(member, live: live, now: date), let row = live.rows[member.ref.slot],
                  let current = row.windows[member.ref.windowID]?.current
            else { return nil }
            return member.relabelled(row.accountLabel, providerName: row.providerName).withReading(current.at(date))
        }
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

    /// R2 / A3: the flush recheck against the current state.
    func isStillValid(_ member: PaceCoachMember, live: LiveState, now: Date) -> Bool {
        guard let row = live.rows[member.ref.slot], row.owner == member.ref.owner,
              let window = row.windows[member.ref.windowID], window.isLive,
              Self.sameCycle(member.reading.deadline, window.deadline, precision: window.precision),
              let current = window.current,
              PaceCoachRules.holds(member.moment, current: current, at: now, tolerance: live.settings.tolerance),
              member.revision == live.settings.revision,
              live.settings.allows(member.moment, kind: member.kind, slot: member.ref.slot),
              inFlight[member.id] == nil,
              let record = ledger.record(for: member.ref.seriesKey), record.lifetime == member.lifetime,
              record.cycleIndex == member.cycleIndex,
              let owed = record.owed.first(where: { $0.moment == member.moment && $0.stintStartedAt == member.stintStartedAt })
        else { return false }
        if member.moment == .usingVerySlowly, hasUseItUpReminder?(member.withReading(current)) == true { return false }
        return PaceCoachRules.isProposable(owed, in: record, now: now,
                                           reservedVeryFast: reservedVeryFast[member.ref.seriesKey] ?? [])
    }

    /// Give a nudge time to stand on its own without spending any of the user's reminder rules.
    func delaysUseItUp(for key: HistorySeriesKey, deadline: Date, precision: ResetPrecision, now: Date) -> Bool {
        if inFlight.values.contains(where: {
            $0.moment == .usingVerySlowly && $0.ref.seriesKey == key
                && Self.sameCycle($0.reading.deadline, deadline, precision: precision)
        }) { return true }
        guard let record = ledger.record(for: key),
              Self.sameCycle(record.cycleDeadline, deadline, precision: precision),
              let delivered = record.cycleDeliveries[.usingVerySlowly]?.last
        else { return false }
        return now < delivered.addingTimeInterval(min(3_600, record.duration / 7))
    }

    static func sameCycle(_ a: Date?, _ b: Date?, precision: ResetPrecision) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case (let a?, let b?): !(abs(a.timeIntervalSince(b)) > UseItUpLedger.cycleTolerance + precision.slack)
        default: false
        }
    }

    private func submit(_ members: [PaceCoachMember], category: PaceCoachCategory, now: Date) {
        let locale = calendar.locale ?? .current
        guard let content = PaceCoachContent.banner(members, now: now, timeZone: calendar.timeZone, locale: locale) else { return }
        let individual = members.count == 1 ? [content] : PaceCoachContent.individualAlerts(
            members, now: now, timeZone: calendar.timeZone, locale: locale
        )
        reserved[category, default: 0] += 1
        for member in members { inFlight[member.id] = member }
        for member in members where member.moment == .usingVeryFast {
            reservedVeryFast[member.ref.seriesKey, default: []].append(now)
        }
        let poster = poster
        let id = UUID()
        // Main-actor isolated, so the body cannot run before this assignment lands.
        pendingPosts[id] = Task { @MainActor in
            let accepted = await poster.postPace(content, individual: individual)
            self.complete(members, category: category, content: content, submittedAt: now, accepted: accepted)
            self.pendingPosts[id] = nil
        }
    }

    private func complete(
        _ members: [PaceCoachMember], category: PaceCoachCategory, content: NotificationContent,
        submittedAt: Date, accepted: Bool
    ) {
        reserved[category, default: 1] -= 1
        for member in members { inFlight.removeValue(forKey: member.id) }
        for member in members where member.moment == .usingVeryFast {
            if var dates = reservedVeryFast[member.ref.seriesKey], let index = dates.firstIndex(of: submittedAt) {
                dates.remove(at: index)
                reservedVeryFast[member.ref.seriesKey] = dates.isEmpty ? nil : dates
            }
        }
        if accepted {
            // Against the original owner and record lifetime (R2, A5), in one update (N1). H3:
            // a delivery dates from its submission, the same origin as its reservation, so the
            // cooldown never restarts when a slow poster finally answers.
            let acceptedAt = now()
            ledger.commitAcceptance(
                category, at: acceptedAt, calendar: calendar,
                deliveries: members.map { member in
                    (member.ref.seriesKey, member.lifetime, { record in
                        guard record.cycleIndex == member.cycleIndex else { return }
                        PaceCoachRules.commitDelivery(
                            &record, moment: member.moment, stint: member.stintStartedAt,
                            at: member.moment == .usingVerySlowly ? acceptedAt : submittedAt
                        )
                    })
                }
            )
        }
        didComplete?(content, accepted)
        // M6: a banner accepted while one of its limits was being muted goes right away.
        if accepted { reconcileQueuedPaceCallouts() }
        recheck(Set(members.map(\.ref.seriesKey)), excluding: Set(members.map(\.id)))
    }

    /// H3: once a submission settles, the limits it held back are proposed again from their
    /// last evaluation (a rejected W1 frees its reservation for a later stint's W1).
    /// The members the settled banner carried are not proposed again here: a rejected one
    /// waits for the next live reading, as before.
    private func recheck(_ keys: Set<HistorySeriesKey>, excluding settled: Set<String>) {
        let date = now()
        var tracked = 1
        for key in keys {
            guard let last = lastContext[key], let record = ledger.record(for: key), pending[key] == nil else { continue }
            propose(record: record, ref: last.ref, kind: last.kind, reading: last.reading, context: last.context, now: date)
            if let member = pending[key], settled.contains(member.id) { pending.removeValue(forKey: key) }
            tracked = max(tracked, last.context.trackedAccounts)
        }
        guard !pending.isEmpty, !flushScheduled else { return }
        if tracked > 1 {
            flushScheduled = true
            scheduler.schedule(after: Self.coalescingDelay) { [weak self] in self?.flush() }
        } else {
            flush()
        }
    }

    /// Awaits every banner submitted so far and its commit. Tests use it to settle.
    public func waitForPendingPosts() async {
        while let post = pendingPosts.values.first {
            await post.value
        }
    }

    // MARK: Withdrawal (M6, fix round 4)

    /// Withdraws queued alerts for muted, removed or stale limits. A request made while a
    /// check is running starts another check after the current one finishes.
    public func reconcileQueuedPaceCallouts() {
        guard !sweeping else {
            sweepAgain = true
            return
        }
        sweeping = true
        let poster = poster
        track { [weak self] in
            let callouts = await poster.queuedCallouts()
            let stale = await MainActor.run { self?.staleCallouts(callouts) ?? [] }
            if !stale.isEmpty { await poster.remove(identifiers: stale) }
            await MainActor.run {
                guard let self else { return }
                self.sweeping = false
                if self.sweepAgain {
                    self.sweepAgain = false
                    self.reconcileQueuedPaceCallouts()
                }
            }
        }
    }

    /// A callout can still be waiting to show, so fresh evidence can also invalidate its moment.
    func staleCallouts(_ callouts: [QueuedCallout]) -> [String] {
        let live = callouts.contains { $0.calloutMoment != nil } ? liveState?() : nil
        return callouts.compactMap { banner in
            guard let limits = banner.payload?.limits, !limits.isEmpty else { return nil }
            let stale = limits.contains { limit in
                guard let record = ledger.record(for: HistorySeriesKey(owner: HistoryOwner(raw: limit.owner),
                                                                       windowID: limit.windowID)),
                      record.lifetime == limit.lifetime
                else { return true }
                if record.isMuted { return true }
                guard let moment = banner.calloutMoment else { return false }
                if record.cycleIndex != limit.cycleIndex { return true }
                guard let live,
                      let row = live.rows.values.first(where: { $0.owner.raw == limit.owner }),
                      let window = row.windows[limit.windowID], window.isLive, let reading = window.current
                else { return false }
                return !PaceCoachRules.holds(moment, current: reading, at: reading.observedAt, tolerance: live.settings.tolerance)
            }
            return stale ? banner.identifier : nil
        }
    }

    private func track(_ work: @escaping @Sendable () async -> Void) {
        let id = UUID()
        pendingPosts[id] = Task { @MainActor in
            await work()
            self.pendingPosts[id] = nil
        }
    }

    // MARK: Actions and lifecycle

    /// The record a payload limit names, if it is still the same lifetime and cycle and its
    /// owner is still recorded by a displayed row (R8, A5).
    private func actionableRecord(_ limit: PaceBannerPayload.Limit, owners: Set<HistoryOwner>) -> PaceCoachLimitRecord? {
        let owner = HistoryOwner(raw: limit.owner)
        guard owners.contains(owner),
              let record = ledger.record(for: HistorySeriesKey(owner: owner, windowID: limit.windowID)),
              record.lifetime == limit.lifetime, record.cycleIndex == limit.cycleIndex
        else { return nil }
        return record
    }

    /// Mutes limits until reset after validating their current owner and cycle.
    /// Withdraws affected callouts and returns the limits that were muted.
    @discardableResult
    public func mute(_ limits: [PaceBannerPayload.Limit], now: Date) -> [PaceBannerPayload.Limit] {
        let owners = Set(liveState?().owners.values.map { $0 } ?? [])
        var muted: [PaceBannerPayload.Limit] = []
        for limit in limits {
            guard let record = actionableRecord(limit, owners: owners), !record.isMuted else { continue }
            ledger.modify(record.key, lifetime: record.lifetime) { record in
                record.mute = PaceCoachMute(cycleIndex: record.cycleIndex, deadline: record.cycleDeadline, mutedAt: now)
            }
            muted.append(limit)
            pending.removeValue(forKey: record.key)
        }
        reconcileQueuedPaceCallouts()
        return muted
    }

    /// H2/M3 (fix round 3): a merged-away row's recorded observations keep its records' cycle
    /// facts current, from the recorder's own transitions, while it is not evaluated.
    public func observeHidden(_ inputs: [Input]) {
        for input in inputs {
            let key = HistorySeriesKey(owner: input.ref.owner, windowID: input.observation.windowID)
            guard let record = ledger.record(for: key) else { continue }
            ledger.modify(key, lifetime: record.lifetime) { record in
                PaceCoachRules.observeHidden(&record, reading: PaceCoachReading(observation: input.observation,
                                                                                outcome: input.outcome))
            }
            pending.removeValue(forKey: key)
        }
    }

    /// A4: a row that comes back from a merge baselines silently; its cycle facts came from
    /// `observeHidden` (a missed transition with no recording is an unknown cycle).
    public func reconcile(owner: HistoryOwner, cycles: [String: HistoryCycle]) {
        for record in ledger.records.values where record.key.owner == owner {
            guard let cycle = cycles[record.key.windowID] else { continue }
            ledger.modify(record.key, lifetime: record.lifetime) { record in
                PaceCoachRules.reconcile(
                    &record, deadline: cycle.deadline.map(Date.init(historySeconds:)), duration: TimeInterval(cycle.duration),
                    precision: cycle.precision, sawExhaustion: false
                )
            }
            pending.removeValue(forKey: record.key)
        }
    }

    public func retain(owners: Set<HistoryOwner>) {
        ledger.retain(owners: owners)
        pending = pending.filter { owners.contains($0.key.owner) }
        lastContext = lastContext.filter { owners.contains($0.key.owner) }
    }

    public func purge(owner: HistoryOwner) {
        ledger.purge(owner: owner)
        pending = pending.filter { $0.key.owner != owner }
        reservedVeryFast = reservedVeryFast.filter { $0.key.owner != owner }
        lastContext = lastContext.filter { $0.key.owner != owner }
    }
}
