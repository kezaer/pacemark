import Foundation

/// P3/P4 package 2: the store side of the pace coach. Evaluation happens only in `merge`, for
/// an accepted fresh live snapshot, after display reconciliation, for a row that is not merged
/// away, and only from what the history recorder kept (R2, fix round 7). Windows hidden from
/// the display (Antigravity's other models, Codex's Spark counters) are recorded but not
/// evaluated (M7).
@MainActor
extension UsageStore {
    // MARK: Evaluation

    func evaluatePaceCoach(
        _ snapshot: UsageSnapshot, for key: AccountKey, recorded: RecordedHistory, accountLabel: String?,
        coach: PaceCoachCoordinator
    ) {
        let visible = visibleAntigravitySnapshot(snapshot).windows.filter { window in
            !(snapshot.providerID == .codex && window.kind.isCodexSparkCounter)
        }
        let kinds = Dictionary(visible.map { ($0.kind.persistentID, $0.kind) }, uniquingKeysWith: { first, _ in first })
        let inputs = recorded.entries.compactMap { observation, outcome -> PaceCoachCoordinator.Input? in
            guard let kind = kinds[observation.windowID] else { return nil }
            return PaceCoachCoordinator.Input(ref: recorded.ref, observation: observation, outcome: outcome, kind: kind)
        }
        guard !inputs.isEmpty else { return }
        let context = PaceCoachCoordinator.AccountContext(
            providerName: key.providerID.displayName,
            accountLabel: accountLabel,
            trackedAccounts: providers.count,
            settings: paceCoachSettings
        )
        coach.receive(account: key, inputs: inputs, context: context, now: now())
    }

    var paceCoachSettings: PaceCoachSettings {
        PaceCoachSettings(
            warningsEnabled: paceWarningsEnabled, praiseEnabled: pacePraiseEnabled, scope: reminderScope,
            excludedAccounts: paceExcludedAccounts, tolerance: paceTolerance, revision: pacePreferenceRevision
        )
    }

    /// R2's flush recheck and R8's click revalidation read this: every engine row the coach may
    /// evaluate right now, with the owner its readings are recorded under.
    func paceCoachLiveState() -> PaceCoachCoordinator.LiveState {
        var owners: [AccountKey: HistoryOwner] = [:]
        for provider in providers {
            let key = provider.accountKey
            guard accounts(for: key.providerID).contains(where: { $0.key == key }), !removingAccounts.contains(key),
                  !isMergedAway(key), let owner = evaluableHistoryOwner(for: key)
            else { continue }
            owners[key] = owner
        }
        return PaceCoachCoordinator.LiveState(settings: paceCoachSettings, owners: owners)
    }

    /// The owner a fresh reading of `key` would be recorded under, without minting one: the key
    /// owner for providers that cannot report identity, else an attached slot's owner.
    func evaluableHistoryOwner(for key: AccountKey) -> HistoryOwner? {
        guard let provider = providers.first(where: { $0.accountKey == key }) else { return nil }
        guard provider.reportsAccountIdentity else { return .accountKey(key) }
        guard let slot = defaultLoginState?.slot(for: key), slot.phase == .attached else { return nil }
        return slot.historyOwner
    }

    /// KTD11 / fix round 7: a built-in that was merged away was never evaluated, so when the
    /// merge ends its coach state is stale. It starts again from a silent baseline instead of
    /// announcing what the shown row may already have announced.
    func rebaselinePaceCoach(for key: AccountKey) {
        guard let coach = notificationCoordinator?.paceCoach, let owner = historyOwner(for: key) else { return }
        for record in coach.ledger.records.values where record.key.owner == owner {
            coach.ledger.modify(record.key) { record in
                record.tier = nil
                record.owed = []
            }
        }
    }

    // MARK: Settings (§3.7)

    public func setPaceWarningsEnabled(_ enabled: Bool) {
        guard paceWarningsEnabled != enabled else { return }
        preferences.paceWarningsEnabled = enabled
        paceWarningsEnabled = enabled
        pacePreferenceRevision &+= 1
    }

    public func setPacePraiseEnabled(_ enabled: Bool) {
        guard pacePraiseEnabled != enabled else { return }
        preferences.pacePraiseEnabled = enabled
        pacePraiseEnabled = enabled
        pacePreferenceRevision &+= 1
    }

    /// Settings › Notifications › Accounts. Applies to every moment in the Pace section,
    /// the reminders included.
    public func setPaceAccount(_ key: AccountKey, included: Bool) {
        var next = paceExcludedAccounts
        if included { next.remove(key) } else { next.insert(key) }
        setPaceExcludedAccounts(next)
    }

    public func setPaceExcludedAccounts(_ excluded: Set<AccountKey>) {
        guard paceExcludedAccounts != excluded else { return }
        preferences.paceExcludedAccounts = excluded
        paceExcludedAccounts = excluded
        pacePreferenceRevision &+= 1
    }

    // MARK: Permission (R9)

    /// The pace switches the popover's one-time permission row and Settings act on.
    public var paceNotificationsWanted: Bool { paceWarningsEnabled || pacePraiseEnabled }

    public var pacePermissionRowHandled: Bool { preferences.pacePermissionRowHandled }

    public func markPacePermissionRowHandled() {
        preferences.pacePermissionRowHandled = true
    }

    /// R9: a denial turns the pace switches off and remembers which were on.
    public func suspendPaceSwitchesForDenial() {
        var suspended = preferences.paceSwitchesSuspendedByDenial
        if paceWarningsEnabled { suspended.insert("warnings") }
        if pacePraiseEnabled { suspended.insert("praise") }
        preferences.paceSwitchesSuspendedByDenial = suspended
        setPaceWarningsEnabled(false)
        setPacePraiseEnabled(false)
    }

    /// R9: a re-grant restores the pace switches a denial turned off. True if any came back.
    @discardableResult
    public func restorePaceSwitchesAfterGrant() -> Bool {
        let suspended = preferences.paceSwitchesSuspendedByDenial
        guard !suspended.isEmpty else { return false }
        preferences.paceSwitchesSuspendedByDenial = []
        if suspended.contains("warnings") { setPaceWarningsEnabled(true) }
        if suspended.contains("praise") { setPacePraiseEnabled(true) }
        return true
    }

    // MARK: Banner actions (§3.9, R8)

    /// One limit a banner covers, as the grouped banner's chooser names it.
    public struct PaceMuteChoice: Sendable, Equatable, Identifiable {
        public let limit: PaceBannerPayload.Limit
        public let title: String
        public var id: String { "\(limit.owner).\(limit.windowID)" }
    }

    /// The payload's limits that can still be muted (owner evaluable, same cycle, not muted),
    /// named from the current display.
    public func paceMuteChoices(for payload: PaceBannerPayload) -> [PaceMuteChoice] {
        guard let coach = notificationCoordinator?.paceCoach else { return [] }
        let live = paceCoachLiveState()
        let slots = Dictionary(live.owners.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        return coach.actionableLimits(payload.limits).compactMap { limit in
            guard let slot = slots[HistoryOwner(raw: limit.owner)] else { return nil }
            return PaceMuteChoice(limit: limit, title: paceLimitTitle(slot: slot, windowID: limit.windowID))
        }
    }

    /// Mute until reset, revalidated against the current owner and cycle. Returns how many
    /// limits were muted.
    @discardableResult
    public func mutePaceLimits(_ limits: [PaceBannerPayload.Limit]) -> Int {
        notificationCoordinator?.paceCoach.mute(limits, now: now()).count ?? 0
    }

    func paceLimitTitle(slot: AccountKey, windowID: String) -> String {
        let kind = snapshot(for: slot).windows.first { $0.kind.persistentID == windowID }?.kind
        let providerName = slot.providerID.displayName
        let name = kind.map { UseItUpEvaluator.limitName(for: $0, providerName: providerName) } ?? providerName
        let visible = displayAccounts(for: slot.providerID).map(\.account)
        guard visible.count > 1, let label = visible.first(where: { $0.key == slot })?.label else { return name }
        return "\(name) (\(label))"
    }

    // MARK: Recent-rate hint (R6)

    func updateRecentRateHints(for key: AccountKey, recorded: RecordedHistory?) {
        guard let usageHistory, let recorded else { return }
        let date = now()
        var hints: [String: String] = [:]
        for (observation, _) in recorded.entries {
            guard let series = usageHistory.series(owner: recorded.ref.owner, windowID: observation.windowID),
                  let hint = PaceRecentRate.hint(for: series, now: date)
            else { continue }
            hints[observation.windowID] = hint.text
        }
        let current = recentRateHints[key] ?? [:]
        guard current != hints else { return }
        recentRateHints[key] = hints.isEmpty ? nil : hints
    }

    /// The hint for a displayed window, or nil (rolling, too little evidence, no history).
    public func recentRateHint(for key: AccountKey, window: UsageWindow) -> String? {
        guard window.behavior == .scheduled, window.freshness.isLive else { return nil }
        return recentRateHints[key]?[window.kind.persistentID]
    }
}
