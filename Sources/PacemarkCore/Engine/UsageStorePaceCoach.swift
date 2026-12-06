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
        let kinds = Dictionary(paceVisibleWindows(snapshot).map { ($0.kind.persistentID, $0.kind) },
                               uniquingKeysWith: { first, _ in first })
        let inputs = recorded.entries.compactMap { observation, outcome -> PaceCoachCoordinator.Input? in
            guard let kind = kinds[observation.windowID] else { return nil }
            let series = usageHistory?.series(owner: recorded.ref.owner, windowID: observation.windowID)
            return PaceCoachCoordinator.Input(ref: recorded.ref, observation: observation, outcome: outcome, kind: kind,
                                              historyCycle: series?.cycle, previousCycle: series?.previous)
        }
        guard !inputs.isEmpty else { return }
        let context = PaceCoachCoordinator.AccountContext(
            providerName: subscriptionName(for: key.providerID),
            accountLabel: accountLabel,
            trackedAccounts: providers.count,
            settings: paceCoachSettings
        )
        coach.receive(account: key, inputs: inputs, context: context, now: now())
    }

    func observeHiddenPaceCoach(_ snapshot: UsageSnapshot, for key: AccountKey, recorded: RecordedHistory) {
        guard let coach = notificationCoordinator?.paceCoach else { return }
        let kinds = Dictionary(paceVisibleWindows(snapshot).map { ($0.kind.persistentID, $0.kind) },
                               uniquingKeysWith: { first, _ in first })
        coach.observeHidden(recorded.entries.compactMap { observation, outcome in
            kinds[observation.windowID].map {
                PaceCoachCoordinator.Input(ref: recorded.ref, observation: observation, outcome: outcome, kind: $0)
            }
        })
    }

    /// The windows the display shows for a snapshot, the ones the coach evaluates.
    func paceVisibleWindows(_ snapshot: UsageSnapshot) -> [UsageWindow] {
        visibleAntigravitySnapshot(snapshot).windows.filter { window in
            !(snapshot.providerID == .codex && window.kind.isCodexSparkCounter)
        }
    }

    var paceCoachSettings: PaceCoachSettings {
        PaceCoachSettings(
            warningsEnabled: notificationsEnabled && paceWarningsEnabled,
            underPaceEnabled: notificationsEnabled && paceUnderPaceEnabled,
            praiseEnabled: notificationsEnabled && pacePraiseEnabled, scope: reminderScope,
            excludedAccounts: Set(providers.map(\.accountKey).filter { !isPaceAccountIncluded($0) }),
            tolerance: paceTolerance, revision: pacePreferenceRevision
        )
    }

    /// R2's flush recheck and R8's click revalidation read this (A3): every engine row the
    /// display shows (not merged away, not remembered, not being removed) whose surface is
    /// enabled and whose login is attached, with its current label and live windows.
    func paceCoachLiveState() -> PaceCoachCoordinator.LiveState {
        var rows: [AccountKey: PaceCoachCoordinator.LiveRow] = [:]
        let date = now()
        for providerID in registeredProviderOrder {
            if let surface = UsageSurface.subscription(for: providerID), !enabledSurfaces.contains(surface) { continue }
            let displayed = displayAccounts(for: providerID)
            for row in displayed where !row.isRemembered {
                let key = row.key
                guard providers.contains(where: { $0.accountKey == key }), !removingAccounts.contains(key),
                      !isMergedAway(key), let owner = evaluableHistoryOwner(for: key)
                else { continue }
                let snapshot = snapshot(for: key)
                let windows = Dictionary(paceVisibleWindows(snapshot).map { window in
                    // H1: the current reading as the meter shows it, for the flush's recheck.
                    let current = HistoryObservation(window: window, capturedAt: snapshot.capturedAt, fallback: date,
                                                     effectiveInterval: 0)
                        .map { PaceCoachReading(observation: $0, outcome: .ignored) }
                    return (window.kind.persistentID, PaceCoachCoordinator.LiveWindow(
                        deadline: PaceEligibility.effectiveDeadline(for: window, now: date),
                        isLive: snapshot.freshness == .live && window.freshness.isLive,
                        precision: window.resetPrecision,
                        current: current
                    ))
                }, uniquingKeysWith: { first, _ in first })
                rows[key] = PaceCoachCoordinator.LiveRow(
                    owner: owner, accountLabel: displayed.count > 1 ? row.label : nil, windows: windows,
                    providerName: subscriptionName(for: providerID)
                )
            }
        }
        return PaceCoachCoordinator.LiveState(settings: paceCoachSettings, rows: rows)
    }

    /// The owner a fresh reading of `key` would be recorded under, without minting one: the key
    /// owner for providers that cannot report identity, else an attached slot's owner.
    func evaluableHistoryOwner(for key: AccountKey) -> HistoryOwner? {
        guard let provider = providers.first(where: { $0.accountKey == key }) else { return nil }
        guard provider.reportsAccountIdentity else { return .accountKey(key) }
        guard let slot = defaultLoginState?.slot(for: key), slot.phase == .attached else { return nil }
        return slot.historyOwner
    }

    /// KTD11 / fix round 7 / A4: a built-in that was merged away was never evaluated, so when
    /// the merge ends its coach state is reconciled with its own history: a cycle recorded while
    /// it was hidden is applied once (a refill lifts its mute and re-arms W3; same-cycle
    /// deliveries and mutes stay), and its tier state starts again from a silent baseline, so it
    /// never announces what the shown row may already have announced.
    func rebaselinePaceCoach(for key: AccountKey) {
        guard let coach = notificationCoordinator?.paceCoach, let owner = historyOwner(for: key) else { return }
        let cycles = Dictionary(
            (usageHistory?.series(owner: owner) ?? []).map { ($0.windowID, $0.cycle) },
            uniquingKeysWith: { first, _ in first }
        )
        coach.reconcile(owner: owner, cycles: cycles)
    }

    // MARK: Settings (§3.7)

    public func setPaceWarningsEnabled(_ enabled: Bool) {
        guard paceWarningsEnabled != enabled else { return }
        preferences.paceWarningsEnabled = enabled
        paceWarningsEnabled = enabled
        pacePreferenceRevision &+= 1
    }

    public func setPaceUnderPaceEnabled(_ enabled: Bool) {
        guard paceUnderPaceEnabled != enabled else { return }
        preferences.paceUnderPaceEnabled = enabled
        paceUnderPaceEnabled = enabled
        pacePreferenceRevision &+= 1
    }

    public func setPacePraiseEnabled(_ enabled: Bool) {
        guard pacePraiseEnabled != enabled else { return }
        preferences.pacePraiseEnabled = enabled
        pacePraiseEnabled = enabled
        pacePreferenceRevision &+= 1
    }

    /// N4: the tokens an exclusion of `key` may be stored under: the bound login's identity
    /// (so it follows the account across default-login changes and covers a merged pair),
    /// then the row's key (providers without identity, a row not bound yet).
    ///
    /// Fix round 2: a row bound to a login uses only the login's token, so an exclusion made
    /// while a row was unbound never reaches a later login through the row's key (M4); a
    /// detached slot's binding is not its login any more (P3).
    func paceAccountTokens(for key: AccountKey) -> [String] {
        if let identity = boundIdentityForAccountPreferences(for: key) {
            return ["id:\(identity.providerID.raw):\(identity.digest)"]
        }
        return ["key:\(key.description)"]
    }

    /// M4 (fix round 3): runs once, when no current-format exclusions exist yet. Only the first
    /// package build's key data is converted (a bound row's key moves to its login); tokens a
    /// later build wrote, a deliberate unbound-row `key:` exclusion included, are kept as they are.
    func migratePaceExclusions() {
        guard !preferences.hasPaceExclusionsV2, let legacy = preferences.legacyPaceExclusions else { return }
        var next = legacy.tokens
        if legacy.needsLoginMigration {
            for provider in providers {
                let keyToken = "key:\(provider.accountKey.description)"
                guard next.contains(keyToken), let token = paceAccountTokens(for: provider.accountKey).first,
                      token != keyToken else { continue }
                next.remove(keyToken)
                next.insert(token)
            }
        }
        preferences.paceExcludedAccounts = next
        preferences.clearLegacyPaceExclusions()
        paceExcludedAccounts = next
    }

    func migrateGrokBuildPaceExclusion(from previous: AccountIdentity, to updated: AccountIdentity) {
        guard previous.providerID.subscriptionCardID == .grok,
              paceExcludedAccounts.contains("id:\(previous.providerID.raw):\(previous.digest)")
        else { return }
        // Keep the old token until every installed version has moved on from it.
        setPaceExcludedAccounts(paceExcludedAccounts.union(["id:\(updated.providerID.raw):\(updated.digest)"]))
    }

    public func isPaceAccountIncluded(_ key: AccountKey) -> Bool {
        let keys = key.providerID.subscriptionCardID == .grok ? displayGroupKeys(for: key) : [key]
        return keys.allSatisfy { paceAccountTokens(for: $0).allSatisfy { !paceExcludedAccounts.contains($0) } }
    }

    /// Settings › Notifications › Accounts. Applies to every moment in the Pace section,
    /// the reminders included.
    public func setPaceAccount(_ key: AccountKey, included: Bool) {
        setPaceAccountSelection(included ? [key] : [], among: [key])
    }

    /// Updates the displayed choices in one write, keeping exclusions for accounts outside the list.
    public func setPaceAccountSelection(_ included: Set<AccountKey>, among keys: [AccountKey]) {
        // Visible rows can share a login token. Skip unchanged rows so they cannot undo an edit.
        let current = Set(keys.filter(isPaceAccountIncluded))
        var next = paceExcludedAccounts
        for key in keys where included.contains(key) != current.contains(key) {
            let group = key.providerID.subscriptionCardID == .grok ? displayGroupKeys(for: key) : [key]
            let tokens = group.flatMap { paceAccountTokens(for: $0) }
            if included.contains(key) { next.subtract(tokens) }
            else { next.formUnion(tokens) }
        }
        setPaceExcludedAccounts(next)
    }

    public func setPaceExcludedAccounts(_ excluded: Set<String>) {
        guard paceExcludedAccounts != excluded || !preferences.hasPaceExclusionsV2 else { return }
        preferences.paceExcludedAccounts = excluded
        paceExcludedAccounts = excluded
        pacePreferenceRevision &+= 1
    }

    /// N4: the accounts the Settings picker lists: the display list, without remembered rows
    /// (a merged-away row is not in the display list).
    public var paceSelectableAccounts: [DisplayAccount] {
        providerOrder.flatMap { displayAccounts(for: $0).filter { !$0.isRemembered } }
    }

    public enum NotificationPreference: CaseIterable, Sendable {
        case paceWarnings
        case paceUnderPace
        case pacePraise
        case signOut
        case useItUp
        case bankedResets
    }

    public func setNotificationEnabled(_ preference: NotificationPreference, _ enabled: Bool) {
        switch preference {
        case .paceWarnings: setPaceWarningsEnabled(enabled)
        case .paceUnderPace: setPaceUnderPaceEnabled(enabled)
        case .pacePraise: setPacePraiseEnabled(enabled)
        case .signOut: setSignOutNotificationsEnabled(enabled)
        case .useItUp: setUseItUpRemindersEnabled(enabled)
        case .bankedResets: setBankedResetNotificationsEnabled(enabled)
        }
    }

    /// Withdraws pace callouts that no longer apply.
    public func reconcilePaceCallouts() {
        notificationCoordinator?.paceCoach.reconcileQueuedPaceCallouts()
    }

    /// Mute until reset, revalidated against the current owner, record and cycle. Returns how
    /// many limits were muted.
    @discardableResult
    public func mutePaceLimits(_ limits: [PaceBannerPayload.Limit]) -> Int {
        notificationCoordinator?.paceCoach.mute(limits, now: now()).count ?? 0
    }

    // MARK: Recent-rate hint (R6)

    /// M4: a reading the history could not attribute to this row's login clears its hints, so
    /// a hint is never shown from another owner's evidence.
    func updateRecentRateHints(for key: AccountKey, recorded: RecordedHistory?) {
        guard let usageHistory else { return }
        guard let recorded else {
            if recentRateHints[key] != nil { recentRateHints[key] = nil }
            return
        }
        let date = now()
        var hints: [String: String] = [:]
        for (observation, _) in recorded.entries {
            guard let series = usageHistory.series(owner: recorded.ref.owner, windowID: observation.windowID),
                  let hint = PaceRecentRate.hint(for: series, now: date)
            else { continue }
            hints[observation.windowID] = hint.text
        }
        recentRateHintOwners[key] = recorded.ref.owner
        let current = recentRateHints[key] ?? [:]
        guard current != hints else { return }
        recentRateHints[key] = hints.isEmpty ? nil : hints
    }

    func invalidateRecentRateHintsIfOwnerChanged(for key: AccountKey) {
        guard recentRateHints[key] != nil, recentRateHintOwners[key] != historyOwner(for: key) else { return }
        recentRateHints[key] = nil
        recentRateHintOwners[key] = nil
    }

    /// H4: the hints the display may show: only rows whose current owner is the one the hints
    /// were computed for.
    public var validRecentRateHints: [AccountKey: [String: String]] {
        recentRateHints.filter { key, _ in
            recentRateHintOwners[key].map { $0 == historyOwner(for: key) } ?? false
        }
    }

    /// The hint for a displayed window, or nil (rolling, too little evidence, no history, or a
    /// hint computed for another owner).
    public func recentRateHint(for key: AccountKey, window: UsageWindow) -> String? {
        guard window.behavior == .scheduled, window.freshness.isLive,
              let owner = recentRateHintOwners[key], owner == historyOwner(for: key)
        else { return nil }
        return recentRateHints[key]?[window.kind.persistentID]
    }
}
