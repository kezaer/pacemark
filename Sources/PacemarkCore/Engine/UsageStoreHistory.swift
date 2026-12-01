import Foundation

/// P3/P4 package 1: the store side of the shared usage history. Recording happens only in
/// `merge` for an accepted fresh live snapshot (never launch restore, a failed poll, a
/// capability failure or a remembered row), and only for windows whose own freshness is live.
/// Ownership follows the default-login records (R1).
///
/// Fix round 7 (dev-lead decision): every engine row records its own series, a built-in the
/// KTD11 one-row merge hides included (both homes keep being read). History never moves
/// between rows; a consumer reads the series of the row the display shows, and when a merge
/// ends each row continues with its own. Notifications still skip a merged-away row.
///
/// Recorded windows (M7): every live window with a known length, before any display filter
/// (Antigravity's other-model toggle, Codex's Spark counters). Visibility applies when the
/// history is presented or evaluated, never to what is kept. Windows without a known length
/// are not recorded: pace and retention both need it.
/// What one merge recorded: the writer authority and each kept observation with its outcome.
struct RecordedHistory {
    let ref: HistorySeriesRef
    let entries: [(HistoryObservation, HistoryRecordOutcome)]
}

@MainActor
extension UsageStore {
    /// R1 and A4: the writer authority for `key`'s reading, or nil when it must not be
    /// recorded. A provider that reports identity records only a reading that names the login
    /// its slot is bound to (not `.absent`, `.unreadable` or a missing outcome), under that
    /// slot's owner. Minting an owner for a bound slot an older build wrote is a record
    /// commit, hence the name. A provider that cannot report identity records under its key.
    func historyRefMintingOwnerIfNeeded(for key: AccountKey, identity: AccountIdentityOutcome?) -> HistorySeriesRef? {
        guard usageHistory != nil, let provider = providers.first(where: { $0.accountKey == key }) else { return nil }
        guard provider.reportsAccountIdentity else { return HistorySeriesRef(slot: key, owner: .accountKey(key)) }
        guard case .known(let reported) = identity, var state = defaultLoginState, var slot = state.slot(for: key),
              slot.phase == .attached, slot.binding == reported
        else { return nil }
        if let owner = slot.historyOwner { return HistorySeriesRef(slot: key, owner: owner) }
        let owner = HistoryOwner.mint()
        slot.historyOwner = owner
        state.upsert(slot)
        commitDefaultLogin(state)
        return HistorySeriesRef(slot: key, owner: owner)
    }

    /// The owner a row's history lives under right now, for purge and tests.
    func historyOwner(for key: AccountKey) -> HistoryOwner? {
        if providers.first(where: { $0.accountKey == key })?.reportsAccountIdentity == false {
            return .accountKey(key)
        }
        return defaultLoginState?.slot(for: key)?.historyOwner
    }

    /// Called from `merge` after the default-login transition, so the owner is the login the
    /// reading belongs to. Returns what was recorded, for the pace coach (S3): only the
    /// observations the recorder actually kept.
    @discardableResult
    func recordHistory(_ snapshot: UsageSnapshot, for key: AccountKey) -> RecordedHistory? {
        guard let usageHistory, usageHistory.acceptsRecordings, snapshot.freshness == .live,
              let ref = historyRefMintingOwnerIfNeeded(for: key, identity: snapshot.identity)
        else { return nil }
        let interval = pollCadences[key.providerID]?.effectiveInterval ?? schedulerChosenInterval
        let date = now()
        let observations = snapshot.windows.compactMap {
            HistoryObservation(window: $0, capturedAt: snapshot.capturedAt, fallback: date, effectiveInterval: interval)
        }
        guard !observations.isEmpty else { return nil }
        let outcomes = usageHistory.record(observations, for: ref)
        if outcomes.contains(where: \.recorded), !hasUsageHistorySinceForget { hasUsageHistorySinceForget = true }
        return RecordedHistory(ref: ref, entries: zip(observations, outcomes).filter { $0.1.recorded })
    }

    /// Every owner something still references: each slot's owner, each parked or remembered
    /// login's owner, and the key owner of every engine row whose provider cannot report
    /// identity.
    func referencedHistoryOwners() -> Set<HistoryOwner>? {
        if defaultLoginRecordStore != nil, defaultLoginState == nil { return nil }
        var owners: Set<HistoryOwner> = []
        let state = defaultLoginState
        for slot in state?.slots ?? [] {
            if let owner = slot.historyOwner { owners.insert(owner) }
            if let owner = slot.parked?.reminders.historyOwner { owners.insert(owner) }
            if let owner = slot.pendingMirror?.reminders?.historyOwner { owners.insert(owner) }
        }
        for entry in state?.remembered ?? [] {
            if let owner = entry.reminders.historyOwner { owners.insert(owner) }
        }
        for provider in providers where !provider.reportsAccountIdentity {
            owners.insert(.accountKey(provider.accountKey))
        }
        return owners
    }

    /// R1: drops the series of logins nothing references any more (an extra that changed
    /// login, an evicted or removed remembered login, a slot purged by the launch repair).
    /// Runs at launch and after every record commit that changes an owner.
    func reconcileHistoryOwners() {
        guard let usageHistory, let owners = referencedHistoryOwners() else { return }
        usageHistory.retain(owners: owners)
        // P3/P4 package 2: the coach's decision state goes with its owner's history.
        notificationCoordinator?.paceCoach.retain(owners: owners)
    }

    /// Account removal, stop-tracking and the reset boundary: the row's history goes with it.
    func purgeHistory(for key: AccountKey) {
        guard let usageHistory, let owner = historyOwner(for: key) else { return }
        usageHistory.purge(owner: owner)
        notificationCoordinator?.paceCoach.purge(owner: owner)
        recentRateHints[key] = nil
    }

    // MARK: Public surface

    /// The history behind Settings' Forget History row; nil when the launch keeps none
    /// (demos, harnesses, tests).
    public var keepsUsageHistory: Bool { usageHistory != nil }

    /// Settings › General: "Usage history is kept on this Mac for two cycles. [Forget history]".
    /// A1: true only once the erase is durable; false keeps it pending and retried. A launch
    /// that keeps no history has nothing to erase.
    public func forgetUsageHistory() async -> Bool {
        notificationCoordinator?.clearCommunicationDonations()
        hasUsageHistorySinceForget = false
        if !recentRateHints.isEmpty { recentRateHints = [:] }
        guard let usageHistory else { return true }
        return await usageHistory.forgetAll()
    }

    /// SystemWake seam (app target): flush before the Mac sleeps.
    public func systemWillSleep() {
        usageHistory?.noteSystemWillSleep()
    }

    /// Break history continuity before dispatching anything that can land after wake.
    public func systemDidWake() {
        usageHistory?.noteSystemDidWake()
        engineDidWake()
        requestFreshness(.systemWake)
    }

    /// Quit: write any unsaved history (and a pending erase) before the process exits.
    public func flushUsageHistory() async {
        await usageHistory?.flushAndWait()
    }
}
