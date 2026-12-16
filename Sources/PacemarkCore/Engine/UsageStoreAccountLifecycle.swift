import Foundation

@MainActor
extension UsageStore {
    /// Preset failure for a just-added account so its row appears instantly instead of
    /// waiting out a full (possibly 20–30s) probe of an account that isn't signed in yet.
    public nonisolated static let finishSignInMessage = "Finish sign-in to add this account"

    /// The engine list (default-login plan KTD8): the registry accounts with a provider
    /// instance, selected primary first. Merge acceptance, scheduling, setup and the
    /// promote write read membership from it. What a surface lists is `displayAccounts(for:)`.
    public func accounts(for providerID: ProviderID) -> [ProviderAccount] {
        accountsByProvider[providerID] ?? []
    }

    /// The engine list's main account. Surfaces that show "the main account" read
    /// `displayPrimaryKey(for:)`; the two agree until the one-row merge (U10).
    public func primaryAccount(for providerID: ProviderID) -> ProviderAccount? {
        accounts(for: providerID).first
    }

    // MARK: Display projection (default-login plan U7, KTD8)

    /// What every user-visible surface lists for a provider: the engine rows, then the
    /// visible remembered rows in stored order, minus any merged row. Equal to the engine
    /// list for a setup whose default login never changes (R15).
    public func displayProjection(for providerID: ProviderID) -> DisplayAccountsProjection {
        let card = providerID.subscriptionCardID
        let projection = card == .grok ? grokBuildProjection(engine: grokBuildDisplayAccounts())
            : sourceDisplayProjection(for: card)
        return inSharedAccountOrder(projection)
    }

    public func accountSettingsRows(for providerID: ProviderID) -> [DisplayAccount] {
        guard providerID.subscriptionCardID == .grok else { return displayAccounts(for: providerID) }
        return inSharedAccountOrder(grokBuildProjection(engine: grokBuildDisplayAccounts(keepingSignedOutSources: true))).rows
    }

    private func inSharedAccountOrder(_ projection: DisplayAccountsProjection) -> DisplayAccountsProjection {
        guard let saved = savedAccountOrder[projection.providerID.raw] else { return projection }
        let rows = Dictionary(uniqueKeysWithValues: projection.rows.map { ($0.key, $0) })
        let keys = (saved.map { projection.mergeMap[$0] ?? $0 } + projection.rows.map(\.key)).uniqued()
        return DisplayAccountsProjection(providerID: projection.providerID, rows: keys.compactMap { rows[$0] },
                                         primaryKey: projection.primaryKey, mergeMap: projection.mergeMap)
    }

    public func moveDisplayedAccount(_ key: AccountKey, past target: AccountKey) {
        let provider = key.providerID.subscriptionCardID
        guard target.providerID.subscriptionCardID == provider, target != key else { return }
        var order = displayAccounts(for: provider).map(\.key)
        guard let from = order.firstIndex(of: key), let to = order.firstIndex(of: target) else { return }
        order.remove(at: from)
        order.insert(key, at: to)
        saveDisplayedAccountOrder(order, provider: provider)
    }

    private func saveDisplayedAccountOrder(_ order: [AccountKey], provider: ProviderID) {
        let projection = displayProjection(for: provider)
        let orderedRows = order.map { projection.mergeMap[$0] ?? $0 }.uniqued()
        let visible = Set(orderedRows)
        // Retain underlying source and absent slots so a later split or sign-in restores them.
        let sourceKeys = (savedAccountOrder[provider.raw, default: []] + projection.rows.map(\.key)
                          + projection.mergeMap.keys.sorted { $0.description < $1.description }).uniqued()
        let groups = Dictionary(grouping: sourceKeys) { projection.mergeMap[$0] ?? $0 }
        var replacements = orderedRows.makeIterator()
        let groupOrder = sourceKeys.map { projection.mergeMap[$0] ?? $0 }.uniqued()
        let updated = groupOrder.flatMap { key in groups[visible.contains(key) ? replacements.next() ?? key : key] ?? [] }
        guard updated != savedAccountOrder[provider.raw] else { return }
        savedAccountOrder[provider.raw] = updated
        preferences.subscriptionAccountOrder = savedAccountOrder
    }

    private func grokBuildProjection(engine: [ProviderAccount]) -> DisplayAccountsProjection {
        let projection = DisplayAccountsResolver.resolve(
            providerID: .grok,
            engine: engine,
            remembered: (rememberedAccountRows[.grok] ?? []) + (rememberedAccountRows[.cursor] ?? []),
            mergeMap: displayMergeMaps[.grok] ?? [:]
        )
        guard projection.rows.filter({ $0.account.isBuiltIn }).count > 1 else { return projection }
        let rows = projection.rows.map { row in
            guard row.account.isBuiltIn, row.label == ProviderAccount.builtInDefaultLabel,
                  accountNameForEditing(row.account).isEmpty,
                  let label = row.key.providerID.grokBuildSourceName else { return row }
            let source = row.key.providerID
            let displayed = ProviderAccount(id: row.key.accountID, providerID: source,
                                            label: label, isBuiltIn: true)
            return DisplayAccount(account: displayed, kind: row.kind, lastReadAt: row.lastReadAt)
        }
        return DisplayAccountsProjection(providerID: .grok, rows: rows, primaryKey: projection.primaryKey,
                                         mergeMap: projection.mergeMap)
    }

    // The menu bar's one-time legacy conversion uses the original source groups.
    func sourceDisplayProjection(for source: ProviderID) -> DisplayAccountsProjection {
        DisplayAccountsResolver.resolve(
            providerID: source,
            engine: accounts(for: source),
            remembered: rememberedAccountRows[source] ?? [],
            mergeMap: (displayMergeMaps[source] ?? [:]).filter { $0.key.providerID == $0.value.providerID }
        )
    }

    private func grokBuildDisplayAccounts(keepingSignedOutSources: Bool = false) -> [ProviderAccount] {
        let all = accounts(for: .grok) + accounts(for: .cursor)
        var ordered = all
        if let main = all.firstIndex(where: { $0.key == grokBuildPrimaryAccount }) {
            let account = ordered.remove(at: main)
            ordered.insert(account, at: 0)
        }
        let defaults = ordered.filter(\.isBuiltIn)
        guard defaults.count > 1 else { return ordered }
        let readable = defaults.filter { !(snapshots[$0.key]?.windows.isEmpty ?? true) }
        let signedOut = keepingSignedOutSources ? defaults.filter {
            snapshots[$0.key]?.accountHealth.confirmsSignOut == true
        } : []
        if !readable.isEmpty || !signedOut.isEmpty {
            return ordered.filter { account in
                !account.isBuiltIn || readable.contains(account) || signedOut.contains(account)
                    || isInSetupForDisplayMerge(account.key)
            }
        }
        // Until a report can establish a second account, keep one default recovery row.
        let recovery = defaults.first { isInSetupForDisplayMerge($0.key) }
            ?? defaults.first { account in
                guard case .stale(.providerSetup(let outcome)) = snapshots[account.key]?.freshness else { return false }
                return outcome != .grokCLIMissing && outcome != .cursorCLIMissing
            }
            ?? defaults.first
        return ordered.filter { !$0.isBuiltIn || $0.key == recovery?.key }
    }

    // MARK: One account, one row (default-login plan U10, KTD11)

    /// True for an engine row the one-row merge hides: a built-in whose account an extra
    /// row reads. It is still probed; it never reminds and never shows (KTD11).
    public func isMergedAway(_ key: AccountKey) -> Bool {
        displayKey(for: key) != key
    }

    func displayKey(for key: AccountKey) -> AccountKey {
        displayMergeMaps[key.providerID.subscriptionCardID]?[key] ?? key
    }

    /// Both engine slots of a merged display row, or the single unmerged key.
    public func displayGroupKeys(for key: AccountKey) -> Set<AccountKey> {
        let shown = displayKey(for: key)
        let hidden = displayMergeMaps[key.providerID.subscriptionCardID]?.keys.filter { displayKey(for: $0) == shown } ?? []
        return Set(hidden).union([shown])
    }

    public func grokBuildDefaultSources(for row: DisplayAccount) -> [ProviderAccount] {
        guard row.account.isBuiltIn, row.key.providerID.subscriptionCardID == .grok else { return [] }
        let group = displayGroupKeys(for: row.key)
        return (accounts(for: .grok) + accounts(for: .cursor)).filter { group.contains($0.key) }
    }

    /// Evidence from this engine slot's snapshot, without substituting another merged slot.
    public func strongAccountIdentity(for key: AccountKey) -> AccountIdentity? {
        guard let identity = snapshots[key]?.identity?.identity,
              identity.strength == .strong, identity.providerID == key.providerID
        else { return nil }
        return identity
    }

    func refreshDisplayMerge(for source: ProviderID) {
        let providerID = source.subscriptionCardID
        let map = computeDisplayMerge(for: providerID)
        let previous = displayMergeMaps[providerID] ?? [:]
        guard map != previous else { return }
        for (hidden, shown) in previous where map[hidden] != shown {
            handOverMergedReminders(hidden: hidden, shown: shown, entering: false)
            rebaselinePaceCoach(for: hidden)
        }
        // Before `merge` evaluates the shown row in this turn (KTD11).
        for (hidden, shown) in map where previous[hidden] != shown {
            notificationCoordinator?.restoreSignOutState(nil, for: hidden)
            handOverMergedReminders(hidden: hidden, shown: shown, entering: true)
        }
        if map.isEmpty {
            displayMergeMaps.removeValue(forKey: providerID)
        } else {
            displayMergeMaps[providerID] = map
        }
    }

    /// KTD11: while merged only the shown row reminds and acknowledges banked resets, so a
    /// hidden built-in that comes back still bound to the same account takes the shown
    /// row's state first; its next live reading then posts nothing already posted. Runs
    /// before any purge of the shown row (a removal settles the merge before it purges).
    /// A built-in that left the engine list, was reset, or now reads another account
    /// takes nothing: the state belongs to the shown row's account, not to the row.
    ///
    /// `entering` is the other direction: the built-in reminded while the rows were
    /// separate, so the shown row takes the built-in's state as the merge begins. Neither
    /// row's banked counts are then known to be the newer, so the shown row's counts only
    /// rise (a higher one of its own is what it last announced); a real drop is lowered by
    /// its next live reading, as `lower` and the baseline's silent drop record already do.
    private func handOverMergedReminders(hidden: AccountKey, shown: AccountKey, entering: Bool) {
        guard accounts(for: hidden.providerID).contains(where: { $0.key == hidden }),
              let state = defaultLoginState,
              let hiddenIdentity = knownIdentity(state.slot(for: hidden)),
              let shownIdentity = state.slot(for: shown)?.binding,
              identitiesMatch(hiddenIdentity, shownIdentity)
        else { return }
        let (source, target) = entering ? (hidden, shown) : (shown, hidden)
        transferMergedState(from: source, to: target, entering: entering)
    }

    /// The KTD11 handover itself: reminders and acknowledgements move from `source` to
    /// `target`. Callers have checked that both rows read the same login. Usage history never
    /// moves (fix round 7): each row records its own.
    func transferMergedState(from source: AccountKey, to target: AccountKey, entering: Bool) {
        // Resolve the pair's hidden-window choices before either slot changes identity.
        if entering, source.providerID == target.providerID {
            let hidden = (popoverHiddenWindows[source] ?? []) + (popoverHiddenWindows[target] ?? [])
            writePopoverWindowIDs(hidden, for: [source, target])
        }
        notificationCoordinator?.handOver(from: source, to: target, now: now(), raisesBankedBaselineOnly: entering)
        guard let acknowledgements = bankedResetAcknowledgements,
              let acknowledged = acknowledgements.acknowledgedCount(for: source)
        else { return }
        if entering, let stored = acknowledgements.acknowledgedCount(for: target), !(acknowledged > stored) { return }
        acknowledgements.restore(count: acknowledged, for: target)
    }

    /// A2: the hidden built-in a shown row stands for, while the merge still holds.
    func mergedBuiltIn(shownBy key: AccountKey) -> AccountKey? {
        guard !isMergedAway(key) else { return nil }
        return displayGroupKeys(for: key).first { $0 != key && $0.accountID == .primary }
    }

    /// Borrowed Claude homes can match an extra even when the default login is absent.
    private func computeDisplayMerge(for providerID: ProviderID) -> [AccountKey: AccountKey] {
        if providerID == .grok { return grokBuildAliasMerge() }
        guard let state = defaultLoginState else { return [:] }
        let engine = accounts(for: providerID)
        let borrowed = Set(engine.filter { $0.providerID == .claude && $0.borrowedHome != nil }.map(\.key))
        if borrowed.isEmpty {
            guard let builtIn = engine.first(where: \.isBuiltIn),
                  knownIdentity(state.slot(for: builtIn.key))?.strength == .strong else { return [:] }
        }
        return DisplayMergePlanner.mergeMap(engine.map { account in
            DisplayMergeInput(
                key: account.key,
                isBuiltIn: account.isBuiltIn,
                identity: knownIdentity(state.slot(for: account.key)),
                freshness: snapshots[account.key]?.freshness,
                isInSetup: isInSetupForDisplayMerge(account.key)
            )
        }, borrowedClaude: borrowed)
    }

    private func grokBuildAliasMerge() -> [AccountKey: AccountKey] {
        let defaults = grokBuildDisplayAccounts().filter(\.isBuiltIn)
        guard defaults.count == 2, let preferred = defaults.first, let alternate = defaults.last,
              preferred.providerID != alternate.providerID,
              !isInSetupForDisplayMerge(preferred.key), !isInSetupForDisplayMerge(alternate.key),
              let lhs = snapshots[preferred.key], let rhs = snapshots[alternate.key],
              Self.grokBuildMatchEvidenceAvailable(lhs), Self.grokBuildMatchEvidenceAvailable(rhs),
              lhs.freshness == .live || rhs.freshness == .live,
              let left = lhs.identity?.identity, let right = rhs.identity?.identity,
              identitiesMatch(left, right), Self.sameGrokBuildAllowance(lhs, rhs)
        else { return [:] }
        // A failed alias does not dim a matching live report. Keep a saved
        // account name visible when neither alias has been selected as Main.
        if rhs.freshness == .live,
           lhs.freshness != .live || (grokBuildPrimaryAccount == nil
               && accountNameForEditing(preferred).isEmpty && !accountNameForEditing(alternate).isEmpty) {
            return [preferred.key: alternate.key]
        }
        return [alternate.key: preferred.key]
    }

    private static func grokBuildMatchEvidenceAvailable(_ snapshot: UsageSnapshot) -> Bool {
        switch snapshot.freshness {
        case .stale(.providerSetup(.grokCLIMissing)), .stale(.providerSetup(.cursorCLIMissing)):
            // The retained identity and allowance can still match the other alias
            // after an uninstall. A signed-out status can never establish a match.
            return true
        default:
            return DisplayMergePlanner.isReadable(snapshot.freshness)
        }
    }

    private func identitiesMatch(_ lhs: AccountIdentity, _ rhs: AccountIdentity) -> Bool {
        guard lhs.strength == .strong, rhs.strength == .strong else { return false }
        return lhs.displayMatchKey == rhs.displayMatchKey
    }

    private static func sameGrokBuildAllowance(_ lhs: UsageSnapshot, _ rhs: UsageSnapshot) -> Bool {
        guard let plan = lhs.planLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !plan.isEmpty,
              rhs.planLabel?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(plan) == .orderedSame,
              !lhs.windows.isEmpty, lhs.windows.count == rhs.windows.count
        else { return false }
        // Plan, pool, cadence, and reset identify the allowance. Percent consumed
        // may change between the two serial reads.
        let windows = Dictionary(grouping: rhs.windows, by: \.kind.persistentID)
        return lhs.windows.allSatisfy { left in
            guard let matches = windows[left.kind.persistentID], matches.count == 1,
                  let right = matches.first,
                  left.kind == right.kind, left.declaredDuration == right.declaredDuration,
                  left.resetPrecision == right.resetPrecision,
                  case .scheduled = left.resetSchedule
            else { return false }
            return left.resetSchedule == right.resetSchedule
        }
    }

    /// A slot's identity is Known while readings name its bound account (phase attached).
    private func knownIdentity(_ slot: SlotRecord?) -> AccountIdentity? {
        guard let slot, slot.phase == .attached else { return nil }
        return slot.binding
    }

    private func isInSetupForDisplayMerge(_ key: AccountKey) -> Bool {
        removingAccounts.contains(key) || setupCoordinator?.state(for: key).holdsDisplayMerge == true
    }

    /// KTD11: a setup state began or ended on some row; the merge follows in the same turn.
    func setupStatesDidChange(_ providerIDs: Set<ProviderID>) {
        for id in Set(providerIDs.map(\.subscriptionCardID)) where registeredProviderOrder.contains(id) {
            refreshDisplayMerge(for: id)
        }
        if providerIDs.contains(.codex) { expiringResets.reconcile(self) }
    }

    public func displayAccounts(for providerID: ProviderID) -> [DisplayAccount] {
        displayProjection(for: providerID).rows
    }

    public func displayPrimaryKey(for providerID: ProviderID) -> AccountKey? {
        displayProjection(for: providerID).primaryKey
    }

    public func attachSetupCoordinator(_ coordinator: SetupSessionCoordinator?) {
        if setupCoordinator !== coordinator { setupCoordinator?.onStatesChange = nil }
        setupCoordinator = coordinator
        // U10: setup states are a merge gate (KTD11), so the store hears every change.
        coordinator?.onStatesChange = { [weak self] providerIDs in
            self?.setupStatesDidChange(providerIDs)
        }
        setupStatesDidChange(Set(registeredProviderOrder))
    }

    /// An isolated demo/capture owner releases its sources before awaiting scheduler teardown.
    public func waitForAccountProbesToFinish() async {
        await scheduler.waitUntilLanesIdle()
    }

    /// Reject any capture started before this reset boundary and drop retained usage
    /// so the next accepted result cannot merge windows from the previous login.
    public func invalidateUsageForAccountReset(_ key: AccountKey) {
        defer { if key.providerID == .codex { expiringResets.reconcile(self) } }
        attachmentGenerations[key, default: 0] &+= 1
        scheduler.resetAccount(key)
        warmUp.turnOff(for: key)
        // KTD8 (OpenCode plan): the next read after the reset must not join one in flight.
        providers.first { $0.accountKey == key }?.invalidateInFlightUsage()
        // KTD14 (2026-09-19 sign-in plan): a deliberate sign-out is not an observed
        // change. Clearing the flag at the reset boundary — rather than reading the
        // coordinator's session purpose, which Stop Waiting and a settled failure both
        // erase — makes the exclusion hold however that session ends.
        signOutRecord?.clearLastKnownSignedIn(for: key)
        sessionReliabilityRecord?.endObservation(for: key)
        // H4 (fix round 2): resetting the shown row of a one-row merge first hands its
        // reminders back to the hidden built-in while the match still exists; only then is the
        // reset row's state purged. The built-in's history is its own and is untouched.
        if let hidden = mergedBuiltIn(shownBy: key) {
            transferMergedState(from: key, to: hidden, entering: false)
        }
        bankedResetAcknowledgements?.purge(for: key)
        notificationCoordinator?.purge(for: key)
        purgeHistory(for: key)
        snapshots[key] = .pending(for: key.providerID)
        continuityCache?.remove(for: key)
        defaultLoginDidClear(key)
        // U10: the reset clears the row's binding, so a merged built-in shows again here.
        refreshDisplayMerge(for: key.providerID)
    }

    /// KTD9 (2026-09-19 sign-in plan): the boundary an external handoff's Terminal exit
    /// draws. It rejects only captures launched before the exit — unlike the reset
    /// boundary it keeps the row's retained usage, because nothing here says the account
    /// changed login.
    public func invalidateUsageForHandoffBoundary(_ key: AccountKey) {
        attachmentGenerations[key, default: 0] &+= 1
        // KTD8 (OpenCode plan): the check after the exit must start a fresh read, not join
        // one that began before it and whose result the generation bump already rejects.
        providers.first { $0.accountKey == key }?.invalidateInFlightUsage()
        if accountRemovalStates[key] == .setupActive {
            accountRemovalStates.removeValue(forKey: key)
        }
        if key.providerID == .codex { expiringResets.reconcile(self) }
    }

    public func canAddAccount(for providerID: ProviderID) -> Bool {
        guard let accountRegistry, providerFactory != nil,
              accounts(for: providerID).count < accountCapacity(for: providerID)
        else { return false }
        return accountRegistry.canAddAccount(for: providerID, capacity: accountCapacity(for: providerID))
    }

    public func accountCapacity(for providerID: ProviderID) -> Int {
        providers.first(where: { $0.id == providerID })?.accountCapacity ?? composedAccountCapacities[providerID] ?? 1
    }

    @discardableResult
    public func addAccount(for providerID: ProviderID, label: String? = nil) -> ProviderAccount? {
        guard canAddAccount(for: providerID),
              let accountRegistry, let providerFactory,
              let account = accountRegistry.addAccount(
                  for: providerID, capacity: accountCapacity(for: providerID),
                  label: label, unnamedOrdinal: unnamedOrdinalForNewAccount(for: providerID)
              )
        else { return nil }
        guard let home = PacemarkOwnedHome(account),
              case .success = accountStorage.ensureDirectories(for: home) else {
            accountRegistry.removeAccount(account.key)
            return nil
        }
        let provider = providerFactory(account)
        providers.append(provider)
        scheduler.register(provider)
        accountsByProvider[providerID] = accountRegistry.accounts(for: providerID, capacity: accountCapacity(for: providerID))
        snapshots[account.key] = .stale(
            for: providerID,
            reason: .notLoggedIn(Self.finishSignInMessage)
        )
        return account
    }

    public func renameAccount(_ key: AccountKey, to label: String) {
        guard let accountRegistry, let name = AccountRegistry.normalizedLabel(label) else { return }
        accountRegistry.renameAccount(key, to: name)
        accountsByProvider[key.providerID] = accountRegistry.accounts(
            for: key.providerID, capacity: accountCapacity(for: key.providerID)
        )
        if accounts(for: key.providerID).contains(where: { $0.key == key }) {
            defaultLoginDidRename(key, to: name)
        }
    }

    public func accountNameForEditing(_ account: ProviderAccount) -> String {
        if let remembered = defaultLoginState?.remembered.first(where: { $0.key == account.key }) {
            return remembered.userLabel ?? ""
        }
        if let saved = accountRegistry?.accountNameForEditing(account.key) { return saved }
        return ProviderAccount.isDefaultLabel(account.label) ? "" : account.label
    }

    // MARK: Remembered accounts (default-login plan U5)

    /// Accounts the default login left, with their last reading (R6), in stored order.
    /// Not engine rows: they are never probed, never the main account and never fire a
    /// reminder (R12), and they do not count toward add-account capacity (KTD4). A row
    /// yields while another row reads its account (KTD12). Removed rows are left out
    /// unless `includingHidden`.
    public func rememberedAccounts(for providerID: ProviderID, includingHidden: Bool = false) -> [RememberedAccountSummary] {
        let rows = rememberedAccountRows[providerID] ?? []
        return includingHidden ? rows : rows.filter { !$0.isHidden }
    }

    @discardableResult
    public func renameRememberedAccount(_ key: AccountKey, to label: String) -> Bool {
        defaultLoginRenameRemembered(key, to: label)
    }

    /// R11: hides the row until its account is the default login again. Its label, last
    /// reading and reminder state are kept for that return. One record commit.
    @discardableResult
    public func removeRememberedAccount(_ key: AccountKey) -> Bool {
        guard defaultLoginHideRemembered(key) else { return false }
        removeDisplayPreferences(for: key)
        return true
    }

    /// The "already main" guard reads the display primary; the promote write needs an
    /// engine row, so a remembered row is never offered Make Main (KTD12).
    public func canPromoteAccount(_ key: AccountKey) -> Bool {
        guard providerFactory != nil,
              accountRegistry != nil,
              displayPrimaryKey(for: key.providerID) != key || displayAccounts(for: key.providerID).first?.key != key
        else { return false }
        return accounts(for: key.providerID).contains(where: { $0.key == key })
    }

    /// Make this row the provider's primary consumer immediately. The targeted
    /// refresh updates its usage without fanning out into the full account fleet;
    /// current snapshots are exported first so compact surfaces flip synchronously.
    @discardableResult
    public func promoteAccount(_ key: AccountKey) -> Bool {
        guard canPromoteAccount(key), let accountRegistry else { return false }
        let provider = key.providerID.subscriptionCardID
        let order = [key] + displayAccounts(for: provider).map(\.key).filter { $0 != key }
        if displayPrimaryKey(for: provider) == key {
            saveDisplayedAccountOrder(order, provider: provider)
            return true
        }
        guard accountRegistry.promote(key) else { return false }
        accountsByProvider[key.providerID] = accountRegistry.accounts(
            for: key.providerID, capacity: accountCapacity(for: key.providerID)
        )
        if key.providerID.subscriptionCardID == .grok {
            grokBuildPrimaryAccount = key
            preferences.grokBuildPrimaryAccount = key
            refreshDisplayMerge(for: .grok)
        }
        saveDisplayedAccountOrder(order, provider: provider)
        refreshAccountNow(key)
        return true
    }

    @discardableResult
    public func removeAccount(_ key: AccountKey, keepingCLISourceStopped: Bool = false) async -> AccountRemovalResult {
        guard !removingAccounts.contains(key), let accountRegistry,
              let account = accounts(for: key.providerID).first(where: { $0.key == key }),
              !account.isBuiltIn
        else { return .notAllowed }
        if let blocked = await setupHandoffBlock(for: account) { return blocked }
        guard !removingAccounts.contains(key), accounts(for: key.providerID).contains(where: { $0.key == key })
        else { return .notAllowed }
        if account.borrowedHome != nil {
            // A2 (KTD11): as on the owned path, a row being removed holds no merge, so a
            // built-in merged into it takes its state before the row's history is purged.
            removingAccounts.insert(key)
            refreshDisplayMerge(for: key.providerID)
            accountRegistry.removeAccount(key, keepingCLISourceStopped: keepingCLISourceStopped)
            signOutRecord?.purgeEvents(for: key)
            detachAccount(key)
            return .removed
        }
        guard let home = PacemarkOwnedHome(account) else { return .notAllowed }
        removingAccounts.insert(key)
        scheduler.withdraw([key])
        clearManualResetFeedback(for: key)
        accountRemovalStates[key] = .removing
        // U10 (KTD11): a row being removed holds no merge, so a built-in merged into it
        // shows, with its own reading, before the row goes; no frame shows neither.
        refreshDisplayMerge(for: key.providerID)
        setupCoordinator?.markRemoving(key)
        await setupCoordinator?.waitForAbandonedPreparations(for: key)
        let removal = await accountStorage.removeDirectories(for: home)
        guard case .success = removal else {
            removingAccounts.remove(key)
            refreshDisplayMerge(for: key.providerID)
            if case .failure(.setupActive) = removal {
                accountRemovalStates[key] = .setupActive
                setupCoordinator?.markRemovalFailed(key)
                return .setupActive
            }
            accountRemovalStates[key] = .failed
            setupCoordinator?.markRemovalFailed(key)
            return .failed
        }
        accountRegistry.removeAccount(key)
        // KTD14: the account's history goes with its config home.
        signOutRecord?.purgeEvents(for: key)
        detachAccount(key)
        return .removed
    }

    public func isBuiltInTrackingStopped(for providerID: ProviderID) -> Bool {
        accountRegistry?.isBuiltInHidden(for: providerID) ?? false
    }

    public func canStopTrackingBuiltInAccount(for providerID: ProviderID) -> Bool {
        guard providerFactory != nil else { return false }
        return accountRegistry?.canStopTrackingBuiltIn(for: providerID) ?? false
    }

    public func canResetBuiltInAccount(for providerID: ProviderID) -> Bool {
        SetupSessionCoordinator.supportsReset(for: providerID)
            && providerFactory != nil && accounts(for: providerID).contains(where: { $0.isBuiltIn })
    }

    @discardableResult
    public func stopTrackingBuiltInAccount(
        for providerID: ProviderID, allowingEmpty: Bool = false
    ) async -> AccountRemovalResult {
        let key = AccountKey(providerID: providerID, accountID: .primary)
        guard providerFactory != nil, allowingEmpty || canStopTrackingBuiltInAccount(for: providerID),
              let accountRegistry,
              let account = accounts(for: providerID).first(where: { $0.key == key && $0.isBuiltIn })
        else { return .notAllowed }
        if let blocked = await setupHandoffBlock(for: account) { return blocked }
        let stopped = allowingEmpty
            ? accountRegistry.stopTrackingCLISource(for: providerID)
            : accountRegistry.stopTrackingBuiltIn(for: providerID)
        guard stopped else { return .notAllowed }
        detachAccount(key)
        return .removed
    }

    @discardableResult
    public func resumeTrackingBuiltInAccount(for providerID: ProviderID) -> ProviderAccount? {
        guard let accountRegistry, providerFactory != nil, accountSettingsProviderIDs.contains(providerID.subscriptionCardID),
              accountRegistry.resumeTrackingBuiltIn(for: providerID),
              let account = accountRegistry.accounts(for: providerID).first(where: { $0.isBuiltIn })
        else { return nil }
        if providerID == .codex {
            reconcileAccounts(for: providerID)
            return account
        }
        attachBuiltInProvider(account)
        accountsByProvider[providerID] = accountRegistry.accounts(for: providerID, capacity: accountCapacity(for: providerID))
        refreshDisplayMerge(for: providerID)
        return account
    }

    private func setupHandoffBlock(for account: ProviderAccount) async -> AccountRemovalResult? {
        let key = account.key
        if setupCoordinator?.refuseRemovalWhileHandoffOpen(key) == true {
            accountRemovalStates[key] = .setupActive
            return .setupActive
        }
        guard let capable = SetupCapableAccount(account) else { return nil }
        let storedHandoffIsActive = await accountStorage.setupHandoffIsActive(for: capable)
        let coordinatorHandoffIsActive = setupCoordinator?.refuseRemovalWhileHandoffOpen(key) == true
        guard storedHandoffIsActive || coordinatorHandoffIsActive else { return nil }
        accountRemovalStates[key] = .setupActive
        return .setupActive
    }

    func detachAccount(_ key: AccountKey) {
        defer { if key.providerID == .codex { expiringResets.reconcile(self) } }
        // H2 (fix round 2): a key-owned row's owner is resolved through its provider, so it
        // is captured before the provider is unregistered below.
        let historyOwnerToPurge = historyOwner(for: key)
        warmUp.turnOff(for: key)
        removeProvider(for: key)
        // KTD14: deliberate detaches clear sign-in observations and retained usage.
        signOutRecord?.clearLastKnownSignedIn(for: key)
        sessionReliabilityRecord?.endObservation(for: key)
        bankedResetAcknowledgements?.purge(for: key)
        notificationCoordinator?.purge(for: key)
        if let historyOwnerToPurge {
            usageHistory?.purge(owner: historyOwnerToPurge)
            // A5: the coach's records go with the captured owner, the hints with the row.
            notificationCoordinator?.paceCoach.purge(owner: historyOwnerToPurge)
        }
        recentRateHints[key] = nil
        continuityCache?.remove(for: key)
        let account = accounts(for: key.providerID).first { $0.key == key }
        let isT3 = account?.borrowedHome?.source.isT3 == true
        if let account, !account.isBuiltIn, !isT3 {
            if account.borrowedHome == nil { setMenuBarBadge(nil, for: key) }
            removeDisplayPreferences(for: key)
        }
        menuBarBadgeOverrides.removeValue(forKey: key)
        // Hiding a discovered T3 home is reversible. Keep the bound login's prior
        // window choices in its cleared slot while the rest of the detach resets state.
        let hasParkedVisibility = defaultLoginState?.slot(for: key)?.parked?.reminders.hiddenPopoverWindows != nil
        let keepsVisibility = isT3 && (popoverHiddenWindows[key] != nil || hasParkedVisibility)
        defaultLoginDidClear(key, removed: key.accountID != .primary && !keepsVisibility)
        removingAccounts.remove(key)
        accountRemovalStates.removeValue(forKey: key)
        setupCoordinator?.markRemoved(key)
        if key.providerID == .codex, reconcileAccounts(for: .codex) { return }
        accountsByProvider[key.providerID] = accountRegistry?.accounts(
            for: key.providerID, capacity: accountCapacity(for: key.providerID)
        ) ?? []
        reinstateBuiltInIfResurfaced(for: key.providerID)
        refreshDisplayMerge(for: key.providerID)
    }

    private func removeProvider(for key: AccountKey) {
        attachmentGenerations[key, default: 0] &+= 1
        providers.first { $0.accountKey == key }?.invalidateInFlightUsage()
        providers.removeAll { $0.accountKey == key }
        scheduler.unregister(key)
        snapshots.removeValue(forKey: key)
        observedCLIVersions.removeValue(forKey: key)
    }

    private func attachBuiltInProvider(_ account: ProviderAccount) {
        guard let providerFactory else { return }
        let provider = providerFactory(account)
        providers.append(provider)
        scheduler.register(provider)
        snapshots[account.key] = .pending(for: account.providerID)
        setupCoordinator?.markReinstated(account.key)
    }

    private func reinstateBuiltInIfResurfaced(for providerID: ProviderID) {
        guard let builtIn = accounts(for: providerID).first(where: { $0.isBuiltIn }),
              !providers.contains(where: { $0.accountKey == builtIn.key })
        else { return }
        attachBuiltInProvider(builtIn)
    }

    public func cancelAccountRemoval(_ key: AccountKey) {
        guard accountRemovalStates[key] == .failed || accountRemovalStates[key] == .setupActive else { return }
        accountRemovalStates.removeValue(forKey: key)
        setupCoordinator?.cancelRemoval(key)
    }
}

public struct BorrowedHomeScanSummary: Sendable, Equatable {
    public let t3Installed: Bool
    public let visibleT3Homes: Int
    public let hiddenT3Homes: Int
    public let read: Bool
}

@MainActor
extension UsageStore {
    @discardableResult
    public func rescanBorrowedHomes() -> BorrowedHomeScanSummary {
        let scan = borrowedHomes?.scanT3() ?? .unreadable
        if let accountRegistry {
            if accountRegistry.recordT3CodexScan(scan) {
                t3CodexHomes = accountRegistry.t3DiscoveryCache.load()
            }
            reconcileAccounts(for: .codex)
            if let borrowedHomes {
                accountRegistry.recordT3ClaudeScan(borrowedHomes.scanClaude())
                reconcileAccounts(for: .claude)
            }
        }
        let visible = accounts(for: .codex).filter { $0.borrowedHome?.source.isT3 == true }.count
        let hidden = hiddenBorrowedAccounts(for: .codex).filter { $0.borrowedHome?.source.isT3 == true }.count
        let installed = scan != .notInstalled && (scan != .unreadable || !t3CodexHomes.isEmpty)
        let summary = BorrowedHomeScanSummary(
            t3Installed: installed, visibleT3Homes: visible, hiddenT3Homes: hidden, read: scan != .unreadable
        )
        if borrowedHomeScanSummary != summary { borrowedHomeScanSummary = summary }
        return summary
    }

    public func addExternalCodexHome(at url: URL, label: String?, allowSignedOut: Bool = true) -> Result<ProviderAccount, BorrowedHomeRejection> {
        guard let borrowedHomes, let accountRegistry, providerFactory != nil,
              accountSettingsProviderIDs.contains(.codex) else { return .failure(.unsupportedProvider) }
        return borrowedHomes.canonicalize(url).flatMap { path in
            let result = accountRegistry.addBorrowedHome(
                path, label: label, for: .codex, capacity: accountCapacity(for: .codex),
                awaitsSignIn: !allowSignedOut && CodexCLI.codexSignInFileStatus(in: path.url) == false
            )
            if case .success(let account) = result {
                reconcileAccounts(for: .codex)
                refreshAccountNow(account.key)
            }
            return result
        }
    }

    public func discoveredT3CodexAccounts() -> [ProviderAccount] {
        _ = accounts(for: .codex)
        _ = t3CodexHomes
        return accountRegistry?.discoveredT3CodexAccounts() ?? []
    }

    public func hiddenBorrowedAccounts(for providerID: ProviderID) -> [ProviderAccount] {
        // Read the observed roster before looking up the persisted hidden decisions.
        _ = accountsByProvider[providerID]
        return accountRegistry?.hiddenBorrowedAccounts(for: providerID) ?? []
    }

    @discardableResult
    public func restoreBorrowedAccount(_ key: AccountKey) -> Bool {
        guard accountRegistry?.restoreBorrowedAccount(key, capacity: accountCapacity(for: key.providerID)) == true
        else { return false }
        reconcileAccounts(for: key.providerID)
        refreshAccountNow(key)
        return true
    }

    public func codexFolderPath(for account: ProviderAccount) -> String? {
        guard let codexHome = codexHome(for: account) else { return nil }
        let home = borrowedHomes?.userHome?.path ?? NSHomeDirectory()
        let path = codexHome.borrowedHome?.path.rawPath ?? BorrowedHomePaths.referencePath(codexHome.directory)
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    public func codexHasSignIn(for account: ProviderAccount) -> Bool? {
        guard let home = codexHome(for: account) else { return nil }
        if home.borrowedHome?.source.isT3 == true {
            return t3CodexHomes.first { AccountID.borrowedHome($0.path) == account.id }?.hasSignInFile
        }
        return home.signInFileStatus
    }

    private func codexHome(for account: ProviderAccount) -> CodexHome? {
        CodexHome.resolve(for: account, defaultHome: accountRegistry?.codexDefaultHome, ownedHome: {
            accountStorage.codexHome(for: $0)
        })
    }

    public enum CodexSignInVerification: Equatable {
        case readUsage, signedInWithoutUsageRead, undetermined, missing
    }

    /// Rescan after Terminal exits. Setup for a stopped source or a disabled surface
    /// can complete without reviving it or reading its usage.
    public func rescanAfterCodexSignIn(
        _ key: AccountKey, completion: SetupHandoffCompletion
    ) -> CodexSignInVerification {
        guard key.providerID == .codex else { return .undetermined }
        rescanBorrowedHomes()
        let tracked = accounts(for: .codex).first { $0.key == key }
        let available = tracked ?? availableCodexLogins().first { $0.key == key }
        guard let available else { return .missing }
        let canReadUsage = tracked != nil && schedulerIsEligible(key)
        guard let home = codexHome(for: available) else { return canReadUsage ? .readUsage : .undetermined }
        if canReadUsage { return .readUsage }

        // Catalog-only sources use file presence as a hint. The official client can
        // use any supported store, so an absent file does not confirm sign-out.
        let signedIn = home.signInFileStatus
        if signedIn == true || completion == .succeeded { return .signedInWithoutUsageRead }
        return .undetermined
    }

    public func availableCodexLogins() -> [ProviderAccount] {
        let tracked = Set(accounts(for: .codex).map(\.key))
        guard let accountRegistry, borrowedHomes != nil else { return [] }
        let defaultLogin = [accountRegistry.availableCodexDefault()].compactMap { $0 }
        let borrowed = accountRegistry.discoveredT3CodexAccounts() + accountRegistry.hiddenBorrowedAccounts(for: .codex)
        var seen = tracked
        return (defaultLogin + borrowed).filter { seen.insert($0.key).inserted }
    }

    public func addAvailableCodexLogin(_ account: ProviderAccount) -> Bool {
        guard availableCodexLogins().contains(where: { $0.key == account.key }),
              let accountRegistry else { return false }
        if account.isBuiltIn {
            accountRegistry.addCodexDefault()
            guard reconcileAccounts(for: .codex) else { return false }
            refreshAccountNow(account.key)
            return true
        }
        return restoreBorrowedAccount(account.key)
    }

    public func menuBarBadge(for key: AccountKey) -> String? {
        guard accounts(for: key.providerID).contains(where: { $0.key == key }) else { return nil }
        if let value = menuBarBadgeOverrides[key] { return value.isEmpty ? nil : value }
        return automaticMenuBarBadge(for: key)
    }

    public func automaticMenuBarBadge(for key: AccountKey) -> String? {
        let order = accountRegistry?.storedOrderAccounts(for: key.providerID) ?? accounts(for: key.providerID)
        guard let index = order.firstIndex(where: { $0.key == key }) else { return nil }
        return MenuBarAccountBadge.defaultBadge(for: order[index].label, index: index)
    }

    public func setMenuBarBadge(_ badge: String?, for key: AccountKey) {
        guard let row = accounts(for: key.providerID).first(where: { $0.key == key }) else { return }
        let badge = MenuBarAccountBadge.sanitize(badge)
        if row.borrowedHome != nil {
            accountRegistry?.setBorrowedMenuBarBadge(badge, for: key.accountID, provider: key.providerID)
        } else {
            var badges = preferences.menuBarAccountBadges
            badges[key] = badge
            preferences.menuBarAccountBadges = badges
        }
        menuBarBadgeOverrides[key] = badge
    }

    @discardableResult
    func reconcileAccounts(for providerID: ProviderID) -> Bool {
        guard let accountRegistry, let providerFactory, accountSettingsProviderIDs.contains(providerID.subscriptionCardID) else { return false }
        let current = accounts(for: providerID)
        let desired = accountRegistry.accounts(for: providerID, capacity: accountCapacity(for: providerID))
        guard current != desired else { return false }
        let desiredKeys = Set(desired.map(\.key))
        let previous = Dictionary(uniqueKeysWithValues: current.map { ($0.key, $0) })
        for account in current where !desiredKeys.contains(account.key) {
            // Discovery/suppression has no authority to purge persisted account state.
            removeProvider(for: account.key)
        }
        let cached = continuityCache?.load() ?? [:]
        for account in desired {
            if let existing = previous[account.key] {
                if existing.origin != account.origin { swapProvider(account, using: providerFactory) }
            } else {
                let provider = providerFactory(account)
                providers.append(provider)
                scheduler.register(provider)
                snapshots[account.key] = Self.restoredSnapshot(
                    cached[account.key], for: providerID, after: now()
                )
                setupCoordinator?.markReinstated(account.key)
            }
            if account.borrowedHome != nil {
                menuBarBadgeOverrides[account.key] = accountRegistry.borrowedMenuBarBadge(for: account.id, provider: account.providerID)
            }
        }
        accountsByProvider[providerID] = desired
        refreshDisplayMerge(for: providerID)
        return true
    }

    private func swapProvider(
        _ account: ProviderAccount, using factory: @MainActor (ProviderAccount) -> any UsageProvider
    ) {
        guard let index = providers.firstIndex(where: { $0.accountKey == account.key }) else { return }
        invalidateUsageForHandoffBoundary(account.key)
        scheduler.unregister(account.key)
        observedCLIVersions[account.key] = nil
        let replacement = factory(account)
        providers[index] = replacement
        scheduler.register(replacement)
    }
}
