import Foundation

/// P3/P4 package 1: the store side of the shared usage history. Recording happens only in
/// `merge` for an accepted fresh live snapshot (never launch restore, a failed poll, a
/// capability failure, a remembered row or a merged-away row), and only for windows whose own
/// freshness is live. Ownership follows the default-login records (R1).
@MainActor
extension UsageStore {
    /// R1: the writer authority for `key`'s readings, or nil when nothing may be recorded.
    /// A row with a slot record writes under the slot's owner (minting one for a bound slot
    /// an older build wrote); a row without one, a provider with no observable identity,
    /// writes under its own key. With a record store whose envelope this build cannot read,
    /// account changes are not tracked, so nothing is recorded.
    func historyRef(for key: AccountKey) -> HistorySeriesRef? {
        guard usageHistory != nil else { return nil }
        if defaultLoginRecordStore != nil, defaultLoginState == nil { return nil }
        guard var state = defaultLoginState, var slot = state.slot(for: key) else {
            return HistorySeriesRef(slot: key, owner: .accountKey(key))
        }
        switch slot.phase {
        case .lapsed, .cleared:
            return nil
        case .attached, .detached:
            if let owner = slot.historyOwner { return HistorySeriesRef(slot: key, owner: owner) }
            guard slot.binding != nil else { return HistorySeriesRef(slot: key, owner: .accountKey(key)) }
            let owner = HistoryOwner.mint()
            slot.historyOwner = owner
            state.upsert(slot)
            commitDefaultLogin(state)
            return HistorySeriesRef(slot: key, owner: owner)
        }
    }

    /// The owner a row's history lives under right now, for purge and handover.
    func historyOwner(for key: AccountKey) -> HistoryOwner? {
        if let slot = defaultLoginState?.slot(for: key) { return slot.historyOwner }
        return .accountKey(key)
    }

    /// Called from `merge` after the default-login transition, so the owner is the account
    /// the reading belongs to.
    func recordHistory(_ snapshot: UsageSnapshot, for key: AccountKey) {
        guard let usageHistory, snapshot.freshness == .live, !isMergedAway(key),
              let ref = historyRef(for: key)
        else { return }
        let interval = pollCadences[key.providerID]?.effectiveInterval ?? schedulerChosenInterval
        let date = now()
        let observations = visibleAntigravitySnapshot(snapshot).windows
            .filter { !$0.kind.isCodexSparkCounter }
            .compactMap { HistoryObservation(window: $0, capturedAt: snapshot.capturedAt, fallback: date,
                                             effectiveInterval: interval) }
        guard !observations.isEmpty else { return }
        usageHistory.record(observations, for: ref)
    }

    /// Every owner something still references: each slot's owner, each parked or remembered
    /// account's owner, and the key owner of every engine row without a slot record.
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
        for key in accountsByProvider.values.joined().map(\.key) where state?.slot(for: key) == nil {
            owners.insert(.accountKey(key))
        }
        return owners
    }

    /// R1: drops the series of accounts nothing references any more (an extra that changed
    /// account, an evicted remembered account, a slot purged by the launch repair). Runs at
    /// launch and after every record commit; a no-op when nothing is orphaned.
    func reconcileHistoryOwners() {
        guard let usageHistory, let owners = referencedHistoryOwners() else { return }
        usageHistory.retain(owners: owners)
    }

    /// Account removal, stop-tracking and the reset boundary: the row's history goes with it.
    func purgeHistory(for key: AccountKey) {
        guard let usageHistory, let owner = historyOwner(for: key) else { return }
        usageHistory.purge(owner: owner)
    }

    /// KTD11 (R1): the series follow the reminders across the one-row merge, both ways.
    func handOverHistory(from source: AccountKey, to target: AccountKey) {
        guard let usageHistory,
              let from = defaultLoginState?.slot(for: source)?.historyOwner,
              let to = defaultLoginState?.slot(for: target)?.historyOwner
        else { return }
        usageHistory.handOver(from: from, to: to)
    }

    // MARK: Public surface

    /// The history behind Settings' Forget History row; nil when the launch keeps none
    /// (demos, harnesses, tests).
    public var keepsUsageHistory: Bool { usageHistory != nil }

    /// Settings › General: "Usage history is kept on this Mac for two cycles. [Forget History]".
    public func forgetUsageHistory() {
        usageHistory?.forgetAll()
    }

    /// SystemWake seam (app target): flush before the Mac sleeps.
    public func systemWillSleep() {
        usageHistory?.noteSystemWillSleep()
    }

    /// SystemWake seam: every series' next reading is after a gap.
    public func systemDidWake() {
        usageHistory?.noteSystemDidWake()
    }

    /// Quit: write any unsaved history before the process exits.
    public func flushUsageHistory() async {
        await usageHistory?.flushAndWait()
    }
}
