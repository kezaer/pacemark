import Foundation

/// Whether the running probe answers a user action. `UsageProvider.fetchResult()` takes no
/// arguments, so a provider that rate-limits an expensive read learns here when it must read
/// anyway: a timer can wait, but someone who pressed Check Now or finished a sign-in cannot.
public enum UserRequestedProbeContext {
    @TaskLocal public static var isUserRequested = false
    @TaskLocal public static var origins: Set<UserRefreshOrigin> = []
    @TaskLocal static var antigravitySelection: AntigravityProbeSelection = .configured
}

/// What the scheduler needs from the store. Kept as a protocol so the scheduler holds no
/// snapshot, provider, or export logic of its own (2026-09-19 polling plan, KTD1).
@MainActor
protocol AccountProbeSchedulerHost: AnyObject {
    var schedulerNow: Date { get }
    var schedulerAwakeTime: TimeInterval? { get }
    var schedulerBudgetNow: Date { get }
    var schedulerChosenInterval: TimeInterval { get }
    func schedulerStartsNewUserRun(origin: UserRefreshOrigin) -> Bool
    func schedulerUserRunDidChange(_ run: UserRefreshRun)
    func schedulerProvider(for key: AccountKey) -> (any UsageProvider)?
    func schedulerAntigravitySelection(for key: AccountKey) -> AntigravityProbeSelection
    /// Attached, not being removed, and its subscription surface is on.
    func schedulerIsEligible(_ key: AccountKey) -> Bool
    func schedulerIsPrimary(_ key: AccountKey) -> Bool
    func schedulerFreshness(for key: AccountKey) -> Freshness?
    /// The account's earliest tracked reset deadline later than `after`.
    func schedulerResetDeadline(for key: AccountKey, after: Date) -> Date?
    func schedulerAttachmentGeneration(for key: AccountKey) -> UInt64
    func schedulerBeginCapabilityRefresh(for providers: [any UsageProvider]) -> [ProviderID: UInt64]
    func schedulerApplyCapability(_ state: ProviderCapabilityState, for providerID: ProviderID, generation: UInt64?)
    /// Merges the result with continuity and exports compact surfaces when the key is a
    /// primary (KTD9). Returns whether the result was accepted.
    func schedulerMerge(key: AccountKey, result: UsageProviderFetchResult, attachmentGeneration: UInt64) -> Bool
    /// A serial pass ended or a concurrent result changed the account's next deadline.
    func schedulerScheduleDidChange()
    /// User-initiated work started or drained (KTD2).
    func schedulerUserWorkDidChange(hasPending: Bool)
    /// An account's probe started or ended, timer and user work alike. The refresh animation for
    /// a provider's main account sloshes in between (Oct 2026, round-3 S2).
    func schedulerProbeDidStart(_ key: AccountKey)
    func schedulerProbeDidEnd(_ key: AccountKey)
    /// User-requested work moved on: `completed` of the `total` accounts requested since it
    /// began, and the account that just finished, if any (Oct 2026, round-4 W4 receipt).
    func schedulerUserProgressDidChange(total: Int, completed: Int, landed: AccountKey?)
}

@MainActor
extension AccountProbeSchedulerHost {
    var schedulerAwakeTime: TimeInterval? { nil }
    var schedulerBudgetNow: Date { schedulerNow }
    func schedulerAntigravitySelection(for key: AccountKey) -> AntigravityProbeSelection { .configured }
}

/// Per-lane due-queue engine (2026-09-19 polling plan, KTD1, KTD2, KTD6–KTD9, KTD11).
///
/// Each CLI lane drains one probe at a time, most overdue first, behind a measured
/// duty-cycle gate; the HTTP lane fetches its due accounts concurrently. The scheduler owns
/// the attempt clock (KTD3), the per-lane probe log (KTD4), and the priority requests that
/// let user actions jump the queue (KTD7). Everything that touches snapshots goes back
/// through the host.
@MainActor
final class AccountProbeScheduler {
    private static let freshnessBurstLimit = 3

    private struct LaneState {
        var draining = false
        /// KTD7: a pass a user request started serves user work only; timer-due siblings
        /// wait for the timer, so Check Now, Make Main and a setup check never fan out.
        var userOnly = false
        var inFlight: Set<AccountKey> = []
        /// Ordered, unique: a repeated request for an account already waiting is coalesced (KTD7).
        var priority: [AccountKey] = []
        var log: [LaneSchedule.ProbeSpan] = []
        /// A closed gate can end a pass after one probe. Keep the count across passes
        /// so the oldest overdue timer account gets the next permitted turn.
        var consecutiveFreshnessTurns = 0
        var passCapability: [ProviderID: UInt64] = [:]
        var newestCapability: [ProviderID: ProviderCapabilityState] = [:]
    }

    /// The scheduler is created inside the store's initializer, before `self` can be
    /// captured, so the host attaches right after.
    weak var host: (any AccountProbeSchedulerHost)?

    private var records: [AccountKey: LaneSchedule.AccountRecord] = [:]
    // Agent diagnostics use the wall-clock start, independent of cadence corrections.
    private var probeStarts: [AccountKey: Date] = [:]
    private var probeCapabilities: [AccountKey: ProviderCapabilityState] = [:]
    private var laneOf: [AccountKey: ProviderPollingLane] = [:]
    /// Registration order (registry display order, primary first): the tie-break among
    /// equally overdue accounts, so a launch pass fills rows in the order the user sees.
    private var order: [AccountKey] = []
    /// All accounts requested by the same event enter together. Subsequent events
    /// leave each waiting account's place intact even if the wall clock changes.
    private var freshnessRequestOrder: UInt64 = 0
    /// The attachment generation each in-flight probe started under. A request that
    /// arrives after a reset or handoff boundary cannot be answered by that probe.
    private var inFlightAttachment: [AccountKey: UInt64] = [:]
    /// Wake or reconnect can arrive while a probe begun earlier is still waiting.
    private var recoveryAfterInFlight: [AccountKey: Set<PollFreshnessTrigger>] = [:]
    /// In-flight probes that started under `UserRequestedProbeContext`.
    private var inFlightUserRequested: Set<AccountKey> = []
    private var lanes: [ProviderPollingLane: LaneState] = [:]
    /// Accounts a user action marked due and that have not merged yet (KTD2).
    private var userPending: Set<AccountKey> = []
    private var userRun: UserRefreshRun?
    /// KTD2/R5: a ladder check after a user landing is current setup work, not a new
    /// request to fade/print the retained user entry during its spend tail.
    private var setupPendingPreservingLanding: Set<AccountKey> = []
    /// Every origin that asked for an account since its last probe started, so a setup check
    /// coalesced with a full refresh is still seen as a setup check by the probe that serves it.
    private var pendingOrigins: [AccountKey: Set<UserRefreshOrigin>] = [:]
    /// W4: how many accounts the current run of user work asked for and has finished. Both
    /// restart when user work begins from nothing pending.
    private var userTotal = 0
    private var userCompleted = 0
    /// A user action may perform provider-wide setup before queueing its account probe.
    /// Preserve that task-local discovery generation across the scheduler's own task hop so
    /// the probe can reuse the setup result instead of starting a second CLI search.
    private var priorityLocatorGeneration: [AccountKey: UUID] = [:]
    /// KTD2 (default-login plan): consecutive readings refused because the account's
    /// identity could not be read on both sides of the usage read. At the bound the next
    /// one is merged as an ordinary transient failure, so a permanently unreadable
    /// identity file ends in a stale row with normal backoff, not an endless retry.
    private var identityRefusals: [AccountKey: Int] = [:]
    static let identityRefusalBound = 2
    /// Accounts whose refused reading was already re-queued inside the current user work.
    private var identityRequeued: Set<AccountKey> = []
    /// Refusals since launch, per account. Diagnostics only: how often the after-read
    /// meets a file the CLI is rewriting is unmeasured.
    private(set) var identityRefusalTotals: [AccountKey: Int] = [:]
    private var userWaiters: [CheckedContinuation<Void, Never>] = []
    private var completionWaiters: [AccountKey: [CheckedContinuation<Void, Never>]] = [:]
    private struct PostActionWaiter {
        let complete: (Bool) -> Void
        let timeout: Task<Void, Never>?
    }
    private var postActionWaiters: [AccountKey: [UUID: PostActionWaiter]] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    // MARK: Membership

    func register(_ provider: any UsageProvider) {
        let key = provider.accountKey
        guard records[key] == nil else { return }
        records[key] = LaneSchedule.AccountRecord(key: key)
        laneOf[key] = provider.pollingLane
        order.append(key)
        if lanes[provider.pollingLane] == nil { lanes[provider.pollingLane] = LaneState() }
    }

    func unregister(_ key: AccountKey) {
        records.removeValue(forKey: key)
        probeStarts.removeValue(forKey: key)
        probeCapabilities.removeValue(forKey: key)
        order.removeAll { $0 == key }
        if let lane = laneOf.removeValue(forKey: key) {
            lanes[lane]?.priority.removeAll { $0 == key }
        }
        priorityLocatorGeneration.removeValue(forKey: key)
        identityRefusals.removeValue(forKey: key)
        recoveryAfterInFlight.removeValue(forKey: key)
        finish(key, outcome: .dropped)
    }

    /// KTD11: a re-enabled or newly attached account is due now once, with no history, so
    /// its first gap can neither stretch the displayed interval nor read as overdue.
    func markDueNow(_ keys: [AccountKey]) {
        for key in keys where !isInFlight(key) {
            guard var record = records[key] else { continue }
            record.lastAttempt = nil
            record.previousAttempt = nil
            record.lastAttemptAwake = nil
            record.lastGapSuspended = 0
            record.forcedDue = true
            record.freshnessRequestOrder = nil
            record.expeditedDue = nil
            records[key] = record
        }
    }

    /// A reset keeps the lane's measured log and the slot's normal spacing, but ends
    /// the previous login's retry streak and pending automatic recovery.
    func resetAccount(_ key: AccountKey) {
        probeStarts.removeValue(forKey: key)
        probeCapabilities.removeValue(forKey: key)
        guard var record = records[key] else { return }
        record.consecutiveFailures = 0
        record.lastFailureEnd = nil
        record.expeditedDue = nil
        record.expeditedBy.removeAll()
        record.freshnessRequestOrder = nil
        records[key] = record
        recoveryAfterInFlight.removeValue(forKey: key)
        identityRefusals.removeValue(forKey: key)
        identityRequeued.remove(key)
    }

    // MARK: Requests

    /// KTD2: a user asked for everything. Every eligible account is due now and bypasses
    /// the duty-cycle gate; `waitUntilUserWorkDrains()` returns when all of them merged.
    func markAllDue(origin: UserRefreshOrigin = .fullRefresh) {
        guard let host else { return }
        for key in order where host.schedulerIsEligible(key) {
            insertUserPending(key, origin: origin)
            // KTD7 parity with `requestPriority`: a probe already running answers the
            // request unless it started before a reset or handoff boundary.
            if isInFlight(key) {
                if !inFlightAnswers(key) { enqueuePriority(key) }
                continue
            }
            records[key]?.forcedDue = true
        }
    }

    /// KTD7: front of the account's lane; served after the in-flight probe.
    func requestPriority(_ key: AccountKey, origin: UserRefreshOrigin = .accountAction) {
        guard let host, records[key] != nil, host.schedulerIsEligible(key) else { return }
        insertUserPending(key, origin: origin)
        if isInFlight(key) {
            // The running probe answers the request; one that predates a reset or handoff
            // boundary cannot (its result will be rejected), so a follow-up is queued.
            if !inFlightAnswers(key) {
                enqueuePriority(key, locatorGeneration: CLIExecutableRefreshContext.generation)
            }
            return
        }
        enqueuePriority(key, locatorGeneration: CLIExecutableRefreshContext.generation)
        if let lane = laneOf[key] { dispatchUserWork(in: lane) }
    }

    /// Read after a paid turn or a reset, even if a probe started before it completed.
    func requestPostAccountAction(_ key: AccountKey) {
        guard let host, let lane = laneOf[key], host.schedulerIsEligible(key) else { return }
        lanes[lane]?.priority.removeAll { $0 == key }
        lanes[lane]?.priority.insert(key, at: 0)
        if !isInFlight(key) { dispatchUserWork(in: lane) }
    }

    func refreshAfterAccountAction(_ key: AccountKey, until deadline: ContinuousClock.Instant) async -> Bool {
        await withCheckedContinuation { continuation in
            requestPostAccountAction(key, until: deadline) { continuation.resume(returning: $0) }
        }
    }

    func requestPostAccountAction(
        _ key: AccountKey, until deadline: ContinuousClock.Instant? = nil, complete: @escaping (Bool) -> Void
    ) {
        guard laneOf[key] != nil, host?.schedulerIsEligible(key) == true else { complete(false); return }
        if let deadline, !(ContinuousClock.now < deadline) || Task.isCancelled { complete(false); return }
        let id = UUID()
        let timeout = deadline.map { deadline in
            Task { @MainActor [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                guard let self, let waiter = postActionWaiters[key]?.removeValue(forKey: id) else { return }
                if postActionWaiters[key]?.isEmpty == true { postActionWaiters[key] = nil }
                waiter.complete(false)
            }
        }
        // A newer action can queue a follow-up while an older action is still waiting.
        postActionWaiters[key, default: [:]][id] = PostActionWaiter(complete: complete, timeout: timeout)
        requestPostAccountAction(key)
    }

    private func finishPostActionWait(_ key: AccountKey, completed: Bool) {
        guard let waiters = postActionWaiters.removeValue(forKey: key) else { return }
        for waiter in waiters.values {
            waiter.timeout?.cancel()
            waiter.complete(completed)
        }
    }

    func hostDidDeallocate() {
        guard host == nil else { return }
        for key in Set(postActionWaiters.keys).union(completionWaiters.keys) {
            finish(key, outcome: .dropped)
        }
    }

    /// Put stale or aged readings ahead of timer work. A foreground or recovery event
    /// still uses ordinary probe semantics and the measured lane budget.
    func prioritizeFreshness(_ keys: Set<AccountKey>, trigger: PollFreshnessTrigger) -> Bool {
        guard !keys.isEmpty, let host else { return false }
        freshnessRequestOrder += 1
        let now = host.schedulerNow
        let chosen = host.schedulerChosenInterval
        var deadlineMoved = false
        for (lane, state) in lanes {
            let eligible = liveRecords(in: lane)
            let effective = effectiveInterval(in: lane, records: eligible, chosen: chosen)
            for var record in eligible where keys.contains(record.key) {
                if state.inFlight.contains(record.key) {
                    if trigger != .popoverOpen, !record.expeditedBy.contains(trigger),
                       inFlightAttachment[record.key] == host.schedulerAttachmentGeneration(for: record.key) {
                        recoveryAfterInFlight[record.key, default: []].insert(trigger)
                    }
                    continue
                }
                if record.freshnessRequestOrder == nil {
                    record.freshnessRequestOrder = freshnessRequestOrder
                }
                if record.consecutiveFailures > 1,
                   let lastFailureEnd = record.lastFailureEnd,
                   !record.expeditedBy.contains(trigger) {
                    let retry = max(now, lastFailureEnd.addingTimeInterval(LaneSchedule.firstRetryDelay))
                    if retry < LaneSchedule.nextDue(for: record, chosen: chosen, effective: effective) {
                        record.expeditedDue = retry
                        record.expeditedBy.insert(trigger)
                        deadlineMoved = true
                    }
                }
                records[record.key] = record
            }
        }
        return deadlineMoved
    }

    /// KTD11: a surface went off. Queued user requests for its accounts can no longer be
    /// served, so their waiters are released instead of pinning `isRefreshing` and a full
    /// refresh open; an in-flight probe still finishes on its own.
    func withdraw(_ keys: [AccountKey]) {
        for key in keys {
            if let lane = laneOf[key] { lanes[lane]?.priority.removeAll { $0 == key } }
            records[key]?.freshnessRequestOrder = nil
            records[key]?.expeditedDue = nil
            recoveryAfterInFlight.removeValue(forKey: key)
            priorityLocatorGeneration.removeValue(forKey: key)
            finishPostActionWait(key, completed: false)
            if !isInFlight(key) { finish(key, outcome: .dropped) }
        }
    }

    /// Timer tick, popover open, or a surface change: start every idle lane that has due
    /// work the gate allows. Draining lanes serve their own queue and are left alone.
    func dispatchDue() {
        guard host != nil else { return }
        for lane in lanes.keys {
            switch lane {
            case .serial:
                startSerialPassIfNeeded(lane)
            case .concurrent:
                dispatchConcurrent(lane)
            }
        }
    }

    func dispatchDue(for providerID: ProviderID) {
        guard host != nil else { return }
        let involved = Set(laneOf.filter { $0.key.providerID == providerID }.values)
        for lane in involved {
            switch lane {
            case .serial:
                startSerialPassIfNeeded(lane)
            case .concurrent:
                dispatchConcurrent(lane, providerID: providerID)
            }
        }
    }

    /// KTD7: start the request's own lane for user work only. A lane already draining
    /// serves the request next from its loop.
    private func dispatchUserWork(in lane: ProviderPollingLane) {
        switch lane {
        case .serial:
            startSerialPassIfNeeded(lane, userOnly: true)
        case .concurrent:
            dispatchConcurrent(lane, userOnly: true)
        }
    }

    func waitUntilUserWorkDrains() async {
        guard !userPending.isEmpty else { return }
        await withCheckedContinuation { continuation in
            userWaiters.append(continuation)
        }
    }

    func waitForCompletion(of key: AccountKey) async {
        guard userPending.contains(key) else { return }
        await withCheckedContinuation { continuation in
            completionWaiters[key, default: []].append(continuation)
        }
    }

    var allLanesIdle: Bool {
        lanes.values.allSatisfy { !$0.draining && $0.inFlight.isEmpty }
    }

    /// A full refresh returns only once every lane pass it started has ended, so pass-end
    /// capability verdicts and exports have landed (the contract the store tests rely on).
    func waitUntilLanesIdle() async {
        guard !allLanesIdle else { return }
        await withCheckedContinuation { continuation in
            idleWaiters.append(continuation)
        }
    }

    // MARK: Cadence readouts (KTD4, KTD12)

    func lastAttemptAt(for key: AccountKey) -> Date? { probeStarts[key] }
    func lastProbeCapability(for key: AccountKey) -> ProviderCapabilityState? { probeCapabilities[key] }

    private func effectiveInterval(
        in lane: ProviderPollingLane, records: [LaneSchedule.AccountRecord], chosen: TimeInterval
    ) -> TimeInterval {
        guard case .serial = lane else { return chosen }
        let gaps = records.filter(\.isOnCadence).compactMap(\.attemptGap)
        return LaneSchedule.effectiveInterval(chosen: chosen, attemptGaps: gaps)
    }

    func effectiveInterval(forProvider providerID: ProviderID, chosen: TimeInterval) -> TimeInterval {
        guard let lane = laneOf.first(where: { $0.key.providerID == providerID })?.value else { return chosen }
        return effectiveInterval(in: lane, records: liveRecords(in: lane), chosen: chosen)
    }

    func accountCount(for providerID: ProviderID) -> Int {
        guard let host else { return 0 }
        return records.keys.filter { $0.providerID == providerID && host.schedulerIsEligible($0) }.count
    }

    /// KTD6: seconds until the earliest due account that can start, clamped by
    /// `LaneSchedule.wakeDelay`. In a concurrent lane each account is independent.
    func wakeDelay() -> TimeInterval {
        guard let host else { return LaneSchedule.chosenInterval(minutes: Preferences.defaultIntervalMinutes) }
        let now = host.schedulerNow
        let budgetNow = host.schedulerBudgetNow
        let chosen = host.schedulerChosenInterval
        var candidates: [Date] = []
        for (lane, state) in lanes where !state.draining {
            let records = liveRecords(in: lane).filter { !state.inFlight.contains($0.key) }
            let effective = effectiveInterval(in: lane, records: records, chosen: chosen)
            let dueDates = records.map { LaneSchedule.nextDue(for: $0, chosen: chosen, effective: effective) }
            guard var earliest = dueDates.min() else { continue }
            if case .serial = lane,
               let reopens = LaneSchedule.budgetReopens(log: state.log, now: budgetNow, chosen: chosen) {
                earliest = max(earliest, now.addingTimeInterval(reopens.timeIntervalSince(budgetNow)))
            }
            candidates.append(earliest)
        }
        return LaneSchedule.wakeDelay(candidates: candidates, now: now, chosen: chosen)
    }

    // MARK: Lane passes

    private func startSerialPassIfNeeded(_ lane: ProviderPollingLane, userOnly: Bool = false) {
        guard let state = lanes[lane], !state.draining else { return }
        lanes[lane]?.userOnly = userOnly
        guard nextSerialKey(in: lane) != nil else { lanes[lane]?.userOnly = false; return }
        lanes[lane]?.draining = true
        Task { @MainActor [weak self] in
            await self?.runSerialPass(lane)
        }
    }

    private func runSerialPass(_ lane: ProviderPollingLane) async {
        guard let host else { return }
        // KTD8: one locator generation and one capability generation per pass.
        let passGeneration = UUID()
        let providers = laneOf.filter { $0.value == lane }.keys.compactMap { host.schedulerProvider(for: $0) }
        lanes[lane]?.passCapability = host.schedulerBeginCapabilityRefresh(for: providers)
        lanes[lane]?.newestCapability = [:]

        while let key = nextSerialKey(in: lane) {
            let isPriority = lanes[lane]?.priority.contains(key) == true
            if !isPriority, !userPending.contains(key), let state = lanes[lane] {
                lanes[lane]?.consecutiveFreshnessTurns = records[key]?.freshnessRequestOrder == nil
                    ? 0 : min(state.consecutiveFreshnessTurns + 1, Self.freshnessBurstLimit)
            }
            lanes[lane]?.priority.removeAll { $0 == key }
            let requestedLocatorGeneration = priorityLocatorGeneration.removeValue(forKey: key)
            await probe(
                key,
                lane: lane,
                // KTD8: a user action's epoch advance must still force a fresh search.
                locatorGeneration: isPriority ? (requestedLocatorGeneration ?? UUID()) : passGeneration,
                capabilityGeneration: lanes[lane]?.passCapability[key.providerID],
                appliesCapabilityImmediately: isPriority
            )
        }

        if let state = lanes[lane] {
            for (providerID, capability) in state.newestCapability {
                host.schedulerApplyCapability(capability, for: providerID, generation: state.passCapability[providerID])
            }
        }
        lanes[lane]?.newestCapability = [:]
        lanes[lane]?.passCapability = [:]
        lanes[lane]?.userOnly = false
        lanes[lane]?.draining = false
        host.schedulerScheduleDidChange()
        notifyIdleWaitersIfNeeded()
        // Work may have become due while the pass ran (a priority request arriving as the
        // loop exited, or the gate reopening); let the next wake or request restart it.
    }

    private func dispatchConcurrent(_ lane: ProviderPollingLane, providerID: ProviderID? = nil, userOnly: Bool = false) {
        guard let host, let state = lanes[lane] else { return }
        let now = host.schedulerNow
        let chosen = host.schedulerChosenInterval
        var records = liveRecords(in: lane)
        if let providerID { records = records.filter { $0.key.providerID == providerID } }
        if userOnly { records = records.filter { userPending.contains($0.key) || state.priority.contains($0.key) } }
        let due = LaneSchedule.dueAccounts(
            records: records, priority: state.priority, now: now, chosen: chosen, effective: chosen
        ).filter { !state.inFlight.contains($0) }
        guard !due.isEmpty else { return }
        // One capability generation per batch, as the serial pass does: a per-account cycle
        // would leave only the last-dispatched probe's verdict matching its generation.
        let cycle = host.schedulerBeginCapabilityRefresh(for: due.compactMap { host.schedulerProvider(for: $0) })
        for key in due {
            lanes[lane]?.priority.removeAll { $0 == key }
            let requestedLocatorGeneration = priorityLocatorGeneration.removeValue(forKey: key)
            // A record without a provider would stay due forever; drop it rather than wake
            // every second for it.
            guard host.schedulerProvider(for: key) != nil else { unregister(key); continue }
            let attachment = host.schedulerAttachmentGeneration(for: key)
            lanes[lane]?.inFlight.insert(key)
            inFlightAttachment[key] = attachment
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.probe(
                    key,
                    lane: lane,
                    locatorGeneration: requestedLocatorGeneration ?? UUID(),
                    capabilityGeneration: cycle[key.providerID],
                    appliesCapabilityImmediately: true,
                    preReservedAttachmentGeneration: attachment
                )
                self.host?.schedulerScheduleDidChange()
                self.notifyIdleWaitersIfNeeded()
            }
        }
    }

    private func probe(
        _ key: AccountKey,
        lane: ProviderPollingLane,
        locatorGeneration: UUID,
        capabilityGeneration: UInt64?,
        appliesCapabilityImmediately: Bool,
        preReservedAttachmentGeneration: UInt64? = nil
    ) async {
        let provider: any UsageProvider
        let start: Date
        let budgetStart: Date
        let startAwake: TimeInterval?
        let attachment: UInt64
        let antigravitySelection: AntigravityProbeSelection
        // Hold the weak host during setup only. A suspended provider must not keep the store alive.
        do {
            guard let host, let source = host.schedulerProvider(for: key), host.schedulerIsEligible(key) else {
                if preReservedAttachmentGeneration != nil {
                    lanes[lane]?.inFlight.remove(key)
                    inFlightAttachment.removeValue(forKey: key)
                }
                recoveryAfterInFlight.removeValue(forKey: key)
                // A record without a provider would be selected again at once (serial lane) or
                // keep the wake at one second (concurrent lane).
                if host?.schedulerProvider(for: key) == nil { unregister(key) } else { finish(key, outcome: .dropped) }
                return
            }
            provider = source
            start = host.schedulerNow
            probeStarts[key] = start
            budgetStart = host.schedulerBudgetNow
            startAwake = host.schedulerAwakeTime
            if let stored = records[key] {
                var record = LaneSchedule.clampingFutureAttempts(stored, now: start)
                record.isPrimary = host.schedulerIsPrimary(key)
                record.isNeverSignedIn = LaneSchedule.isNeverSignedIn(host.schedulerFreshness(for: key))
                record.lastGapOnCadence = record.scheduledOnCadence
                if let last = record.lastAttempt, let lastAwake = record.lastAttemptAwake, let startAwake {
                    record.lastGapSuspended = LaneSchedule.suspendedTime(
                        wallElapsed: start.timeIntervalSince(last), awakeElapsed: max(0, startAwake - lastAwake)
                    )
                } else {
                    record.lastGapSuspended = 0
                }
                record.previousAttempt = record.lastAttempt
                record.lastAttempt = start
                record.lastAttemptAwake = startAwake
                record.forcedDue = false
                record.freshnessRequestOrder = nil
                record.expeditedDue = nil
                records[key] = record
            }
            if preReservedAttachmentGeneration == nil { lanes[lane]?.inFlight.insert(key) }
            attachment = preReservedAttachmentGeneration ?? host.schedulerAttachmentGeneration(for: key)
            inFlightAttachment[key] = attachment
            host.schedulerProbeDidStart(key)
            antigravitySelection = host.schedulerAntigravitySelection(for: key)
        }

        // User-pending, not `isPriority`: a full refresh marks accounts due without queueing
        // them, while a timer pass or popover open reaching a user-pending key still serves it.
        let isUserRequested = userPending.contains(key)
        if isUserRequested { inFlightUserRequested.insert(key) }
        let origins = isUserRequested ? (pendingOrigins.removeValue(forKey: key) ?? []) : []
        let fetched = await CLIExecutableRefreshContext.$generation.withValue(locatorGeneration) {
            await UserRequestedProbeContext.$isUserRequested.withValue(isUserRequested) {
                await UserRequestedProbeContext.$origins.withValue(origins) {
                    await UserRequestedProbeContext.$antigravitySelection.withValue(antigravitySelection) {
                        await provider.fetchResult()
                    }
                }
            }
        }

        inFlightAttachment.removeValue(forKey: key)
        inFlightUserRequested.remove(key)
        let recoveryTriggers = recoveryAfterInFlight.removeValue(forKey: key) ?? []
        // The store may have gone away while the probe ran; nothing left to merge into.
        lanes[lane]?.inFlight.remove(key)
        guard let liveHost = self.host else {
            hostDidDeallocate()
            finish(key, outcome: .dropped)
            return
        }
        let end = liveHost.schedulerNow
        let budgetEnd = liveHost.schedulerBudgetNow
        let awakeElapsed = startAwake.flatMap { start in liveHost.schedulerAwakeTime.map { $0 - start } }
        appendToLog(
            LaneSchedule.probeSpan(start: budgetStart, end: budgetEnd, awakeElapsed: awakeElapsed),
            lane: lane, now: budgetEnd, chosen: liveHost.schedulerChosenInterval
        )
        let sameAttachment = liveHost.schedulerAttachmentGeneration(for: key) == attachment
        let result = sameAttachment ? boundingIdentityRefusal(fetched, for: key) : fetched
        if sameAttachment, result.discard != nil {
            // The store refuses it, so `accepted` is false below: no backoff, no dimmed
            // row. The account is due again at the lane's next turn (R3).
            requeueAfterIdentityRefusal(key)
        }
        let accepted = liveHost.schedulerMerge(key: key, result: result, attachmentGeneration: attachment)
        if accepted { probeCapabilities[key] = result.capability }
        // After the merge, so a pill calms on the number it just fetched.
        liveHost.schedulerProbeDidEnd(key)
        // A result the store refused (reset, handoff boundary, detached row) says nothing
        // about the row that now holds this key, so it must not move its backoff either.
        if accepted, var record = records[key] {
            let outcome = LaneSchedule.outcome(of: result)
            // Identity refusals already retried at the lane's next turn. If the bound
            // converted one into an accepted failure, enter backoff without another quick try.
            let previousFailures = fetched.discard == .identityUnreadable
                ? max(1, record.consecutiveFailures) : record.consecutiveFailures
            record.consecutiveFailures = LaneSchedule.consecutiveFailures(after: outcome, previous: previousFailures)
            record.lastFailureEnd = outcome == .transientFailure ? end : nil
            if outcome != .transientFailure { record.expeditedBy.removeAll() }
            records[key] = record
            if outcome == .transientFailure {
                for trigger in recoveryTriggers { _ = prioritizeFreshness([key], trigger: trigger) }
            }
        }
        if accepted, let capability = result.capability {
            if appliesCapabilityImmediately {
                liveHost.schedulerApplyCapability(capability, for: key.providerID, generation: capabilityGeneration)
            }
            // Serial lanes keep the newest verdict for pass end so a recovered later account
            // clears an earlier path miss from the same pass.
            lanes[lane]?.newestCapability[key.providerID] = capability
        }
        finish(key, outcome: accepted ? (result.snapshot.freshness == .live ? .live : .stale) : .dropped)
        // A follow-up queued behind this probe: the serial loop picks it up itself, but a
        // concurrent lane has no loop, so its batch is started here.
        if case .concurrent = lane, lanes[lane]?.priority.contains(key) == true { dispatchUserWork(in: lane) }
    }

    // MARK: Identity refusals (KTD2)

    private func boundingIdentityRefusal(_ result: UsageProviderFetchResult, for key: AccountKey) -> UsageProviderFetchResult {
        guard result.discard == .identityUnreadable else {
            identityRefusals.removeValue(forKey: key)
            return result
        }
        identityRefusalTotals[key, default: 0] += 1
        let refusals = identityRefusals[key, default: 0]
        guard refusals < Self.identityRefusalBound else { return result.withoutDiscard }
        identityRefusals[key] = refusals + 1
        return result
    }

    private func requeueAfterIdentityRefusal(_ key: AccountKey) {
        records[key]?.forcedDue = true
        // A user who asked for this account gets one more read inside the same refresh;
        // `finish` leaves the request open while the follow-up is queued.
        guard userPending.contains(key), identityRequeued.insert(key).inserted else { return }
        enqueuePriority(key)
    }

    // MARK: Helpers

    /// Records the host can currently schedule, with the fields that live on the store
    /// (primary selection, never-signed-in state, reset deadline) filled in at read time.
    private func liveRecords(in lane: ProviderPollingLane) -> [LaneSchedule.AccountRecord] {
        guard let host else { return [] }
        let now = host.schedulerNow
        return order.compactMap { key -> LaneSchedule.AccountRecord? in
            guard laneOf[key] == lane, let stored = records[key], host.schedulerIsEligible(key) else { return nil }
            var record = LaneSchedule.clampingFutureAttempts(stored, now: now)
            if record != stored { records[key] = record }
            record.isPrimary = host.schedulerIsPrimary(key)
            record.isNeverSignedIn = LaneSchedule.isNeverSignedIn(host.schedulerFreshness(for: key))
            // R2M3: a deadline is phased relative to the attempt it must post-date, not to
            // now — by the time the engine wakes at deadline + grace, the deadline has passed.
            record.resetDeadline = host.schedulerResetDeadline(for: key, after: record.lastAttempt ?? now)
            return record
        }
    }

    private func isInFlight(_ key: AccountKey) -> Bool {
        guard let lane = laneOf[key] else { return false }
        return lanes[lane]?.inFlight.contains(key) == true
    }

    /// Whether the probe running for `key` started under the store's current attachment
    /// generation, so its result will be accepted and can answer a user request. A timer
    /// probe for a provider that serves cached status to timer probes cannot: the user asked
    /// for a fresh read, which only a probe started as user-requested makes.
    private func inFlightAnswers(_ key: AccountKey) -> Bool {
        guard let host, let started = inFlightAttachment[key],
              started == host.schedulerAttachmentGeneration(for: key)
        else { return false }
        if inFlightUserRequested.contains(key) { return true }
        return host.schedulerProvider(for: key)?.reusesCachedStatusOnTimerProbes != true
    }

    private func enqueuePriority(_ key: AccountKey, locatorGeneration: UUID? = nil) {
        guard let lane = laneOf[key] else { return }
        if let locatorGeneration {
            priorityLocatorGeneration[key] = locatorGeneration
        }
        guard lanes[lane]?.priority.contains(key) == false else { return }
        lanes[lane]?.priority.append(key)
    }

    /// The account a serial lane probes next, or nil when nothing may start. One live read
    /// of the lane feeds both the effective-interval readout and the gated candidates.
    /// R8: timer work waits for the budget; user work never does, so a closed gate narrows
    /// the candidates to user requests instead of ending the pass. A user-started pass
    /// (KTD7) is narrowed the same way whatever the gate says.
    private func nextSerialKey(in lane: ProviderPollingLane) -> AccountKey? {
        guard let host, let state = lanes[lane] else { return nil }
        let now = host.schedulerNow
        let chosen = host.schedulerChosenInterval
        let records = liveRecords(in: lane)
        let timerMayStart = !state.userOnly
            && LaneSchedule.mayStartTimerProbe(log: state.log, now: host.schedulerBudgetNow, chosen: chosen)
        let candidates = timerMayStart ? records : records.filter {
            userPending.contains($0.key) || state.priority.contains($0.key)
        }
        return LaneSchedule.nextAccount(
            records: candidates,
            priority: state.priority,
            now: now,
            chosen: chosen,
            effective: effectiveInterval(in: lane, records: records, chosen: chosen),
            reserveTimerTurn: state.consecutiveFreshnessTurns >= Self.freshnessBurstLimit
        )
    }

    private func notifyIdleWaitersIfNeeded() {
        guard allLanesIdle, !idleWaiters.isEmpty else { return }
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func appendToLog(_ span: LaneSchedule.ProbeSpan, lane: ProviderPollingLane, now: Date, chosen: TimeInterval) {
        guard case .serial = lane else { return }
        var log = lanes[lane]?.log ?? []
        log.append(span)
        let horizon = now.addingTimeInterval(-2 * LaneSchedule.window(chosen: chosen))
        log.removeAll { $0.end < horizon }
        lanes[lane]?.log = log
    }

    private func insertUserPending(_ key: AccountKey, origin: UserRefreshOrigin) {
        let wasEmpty = userPending.isEmpty
        pendingOrigins[key, default: []].insert(origin)
        // R5: setup verification must not replace a user's retained landing during its end hold.
        if userRun == nil || (wasEmpty && host?.schedulerStartsNewUserRun(origin: origin) == true) {
            userRun = UserRefreshRun(startedAt: host?.schedulerNow ?? Date())
        }
        if origin == .setupCheck,
           let entry = userRun?.entries[key], entry.origin != .setupCheck, entry.outcome != nil {
            setupPendingPreservingLanding.insert(key)
        } else {
            // An explicit user request can upgrade the setup-only probe already in flight
            // and reopen the historical entry; ordinary pending precedence stays unchanged.
            setupPendingPreservingLanding.remove(key)
            if var entry = userRun?.entries[key] {
                let becomesUserRequest = entry.origin == .setupCheck && origin != .setupCheck
                if origin != .setupCheck || entry.origin == .setupCheck { entry.origin = origin }
                // Coalesced user requests keep their first wipe time. Upgrading a setup check
                // starts its first wipe now; re-reading a landed key starts a new one (KTD2).
                if entry.outcome != nil || becomesUserRequest {
                    entry.requestedAt = host?.schedulerNow ?? Date()
                    entry.outcome = nil
                    entry.landedAt = nil
                }
                userRun?.entries[key] = entry
            } else {
                userRun?.entries[key] = UserRefreshEntry(origin: origin, requestedAt: host?.schedulerNow ?? Date())
            }
            if let userRun { host?.schedulerUserRunDidChange(userRun) }
        }
        guard userPending.insert(key).inserted else { return }
        if wasEmpty { userTotal = 0; userCompleted = 0 }
        userTotal += 1
        if wasEmpty { host?.schedulerUserWorkDidChange(hasPending: true) }
        host?.schedulerUserProgressDidChange(total: userTotal, completed: userCompleted, landed: nil)
    }

    private func finish(_ key: AccountKey, outcome: UserRefreshOutcome) {
        let eligible = host?.schedulerIsEligible(key) == true
        // A follow-up probe is still queued for this key; it answers the waiters instead.
        if let lane = laneOf[key], lanes[lane]?.priority.contains(key) == true {
            if eligible { return }
            lanes[lane]?.priority.removeAll { $0 == key }
            priorityLocatorGeneration.removeValue(forKey: key)
        }
        finishPostActionWait(key, completed: eligible && records[key] != nil)
        if let waiters = completionWaiters.removeValue(forKey: key) {
            for waiter in waiters { waiter.resume() }
        }
        identityRequeued.remove(key)
        guard userPending.remove(key) != nil else { return }
        pendingOrigins.removeValue(forKey: key)
        if setupPendingPreservingLanding.remove(key) == nil {
            userRun?.entries[key]?.outcome = outcome
            userRun?.entries[key]?.landedAt = host?.schedulerNow
            if let userRun { host?.schedulerUserRunDidChange(userRun) }
        }
        userCompleted += 1
        host?.schedulerUserProgressDidChange(total: userTotal, completed: userCompleted, landed: key)
        guard userPending.isEmpty else { return }
        host?.schedulerUserWorkDidChange(hasPending: false)
        let waiters = userWaiters
        userWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}
