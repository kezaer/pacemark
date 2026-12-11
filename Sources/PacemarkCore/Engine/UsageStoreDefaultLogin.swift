import Foundation

/// Default-login plan U3 and U13: the store side of `DefaultLoginTransition`. One record
/// commit per change, then the mirrors (registry label, the slot's reminder entries, the
/// continuity record), then a second commit that marks the mirrors written.
@MainActor
extension UsageStore {
    /// Loads the records and runs the idempotent launch repair, before the first merge
    /// (KTD4, KTD6). `cached` is the raw continuity load, expired windows included.
    func prepareDefaultLogin(cached: [AccountKey: UsageSnapshot]) {
        guard let defaultLoginRecordStore else { return }
        guard let data = defaultLoginRecordStore.read() else {
            defaultLoginState = DefaultLoginRecordsState()
            launchContinuity = cached
            return
        }
        // An envelope this build cannot read is left alone, and the feature stays off for
        // the session rather than writing mirrors without their records.
        guard var state = DefaultLoginRecordsCodec.decode(data) else { return }
        let loaded = state

        for index in state.remembered.indices {
            state.remembered[index].migrateAssignedLabel()
        }

        for index in state.slots.indices {
            let key = state.slots[index].key
            // An extra's name belongs to its source, so it never travels with a login.
            if key.accountID != .primary {
                state.slots[index].mirroredLabel = nil
                state.slots[index].parked?.label = nil
            } else if state.needsNameMigration {
                let fallback = ProviderAccount.builtInDefaultLabel
                if state.slots[index].mirroredLabel == fallback { state.slots[index].mirroredLabel = "" }
                if state.slots[index].parked?.label == fallback { state.slots[index].parked?.label = "" }
                if state.slots[index].pendingMirror?.label == fallback { state.slots[index].pendingMirror?.label = "" }
            }
            guard providers.contains(where: { $0.accountKey == key }) else { continue }
            if let pending = state.slots[index].pendingMirror {
                // A crash between the commit and its mirrors: finish the change.
                writeMirror(pending, for: key)
                if pending.removesContinuity {
                    snapshots[key] = .pending(for: key.providerID)
                    state.slots[index].continuityRemoved = true
                }
                state.slots[index].pendingMirror = nil
            } else if state.slots[index].binding != nil,
                      !Self.continuityIsAttributed(cached[key], to: state.slots[index]) {
                // KTD6: another build rewrote this row's saved reading, so nothing kept
                // under the row is known to be the bound account's. Purged, never parked.
                purgeReminders(for: key)
                // R1: the history recorded under the row goes the same way; the next reading
                // mints a new owner. `reconcileHistoryOwners` drops the series after launch.
                state.slots[index].historyOwner = nil
                snapshots[key] = .pending(for: key.providerID)
                lastUsageObservations[key] = nil
                continuityCache?.remove(for: key)
                state.slots[index].continuityRemoved = true
            }
        }
        state.needsNameMigration = false
        DefaultLoginTransition.retireDuplicates(in: &state)

        defaultLoginState = state
        // KTD7: only a slot nothing was ever bound to consults the saved reading's email.
        launchContinuity = cached.filter { key, _ in
            guard let slot = state.slot(for: key) else { return true }
            return slot.binding == nil && slot.phase != .cleared
        }
        // `defaultLoginState` already holds the repaired state, so the commit sees no
        // change to publish; the rows are published here either way (a no-op if unchanged).
        if state != loaded { commitDefaultLogin(state) }
        publishRememberedRows()
    }

    /// A saved reading is the bound account's when it carries that account's digest, or
    /// carries none and is the very reading this slot last accepted. A missing record is
    /// expected only when this build removed it (KTD6).
    private static func continuityIsAttributed(_ record: UsageSnapshot?, to slot: SlotRecord) -> Bool {
        guard let record else { return slot.continuityRemoved }
        if let digest = record.identity?.identity?.digest {
            return digest == slot.binding?.digest
        }
        return record.capturedAt != nil && record.capturedAt == slot.lastAcceptedCapturedAt
    }

    /// Classifies an accepted reading, applies any change of account as one committed
    /// step, and returns the reading to merge it against. Runs right after the
    /// `acceptsResult` guard, before the reliability note and the sign-out edge.
    func defaultLoginPrior(for key: AccountKey, fresh: UsageSnapshot) -> UsageSnapshot? {
        let current = snapshots[key]
        guard var state = defaultLoginState,
              let account = accounts(for: key.providerID).first(where: { $0.key == key })
        else { return current }
        guard let reading = DefaultLoginReading(fresh) else {
            // A live reading with no identity evidence (a Cursor status read that missed)
            // changes nothing about the row, but it is the reading the row now holds. The
            // slot must vouch for it, or the next launch reads its digest-less saved copy
            // as another build's and drops it (KTD6).
            if fresh.freshness == .live, var slot = state.slot(for: key), slot.binding != nil,
               slot.lastAcceptedCapturedAt != fresh.capturedAt {
                slot.lastAcceptedCapturedAt = fresh.capturedAt
                state.upsert(slot)
                commitDefaultLogin(state)
            }
            return current
        }

        let slot = state.slot(for: key)
        // The steady state, the same account again, parks nothing; skip the store reads.
        let isSteady = slot?.phase == .attached && slot?.binding != nil && reading.kind == slot?.binding.map { .known($0) }
        let context = DefaultLoginSlotContext(
            isBuiltIn: account.isBuiltIn,
            label: account.isBuiltIn ? accountNameForEditing(account) : "",
            snapshot: current.flatMap { $0.windows.isEmpty || $0.freshness == .pending ? nil : $0 },
            reminders: isSteady ? .none : parkedReminders(for: key),
            launchSnapshot: launchContinuity[key],
            // A row whose account lapsed or whose identity is unreadable for now is still
            // that account's row, so it counts in every phase that keeps a binding.
            otherReaders: Set(state.slots.compactMap { other in
                other.key != key && other.key.providerID == key.providerID ? other.binding?.digest : nil
            }),
            registryLabels: accounts(for: key.providerID).map(\.label)
        )
        let before = state
        let effects = DefaultLoginTransition.apply(reading, for: key, context: context, to: &state)
        if reading.kind != .lapsed { launchContinuity.removeValue(forKey: key) }

        // A2 (KTD11): a shown row whose login changes ends its merge. While the match still
        // holds, the hidden built-in takes the shown row's reminders. Its history is its own.
        if effects.accountChanged, let hidden = mergedBuiltIn(shownBy: key) {
            transferMergedState(from: key, to: hidden, entering: false)
        }

        if effects.accountChanged {
            // A post still in flight for the previous account must write nothing here.
            attachmentGenerations[key, default: 0] &+= 1
            sessionReliabilityRecord?.endObservation(for: key)
            signOutRecord?.clearLastKnownSignedIn(for: key)
        }
        if let previous = slot?.binding, let updated = state.slot(for: key)?.binding,
           previous.strength == .weak, updated.strength == .strong, !effects.removesContinuity {
            migrateGrokBuildPaceExclusion(from: previous, to: updated)
        }
        if state != before { commitDefaultLogin(state) }
        if effects.needsMirror { finishDefaultLoginMirror(for: key) }
        if effects.accountChanged { lastUsageObservations[key] = nil }

        switch effects.prior {
        case .current: return current
        case .none: return nil
        case .snapshot(let parked): return parked
        }
    }

    /// The reset boundary and stop-tracking (KTD7); removing an extra drops its record.
    func defaultLoginDidClear(_ key: AccountKey, removed: Bool = false) {
        guard var state = defaultLoginState else { return }
        launchContinuity.removeValue(forKey: key)
        let before = state
        if removed {
            state.removeSlot(for: key)
        } else {
            let label = key.accountID == .primary
                ? accountNameForEditing(accounts(for: key.providerID).first { $0.key == key } ?? .builtIn(for: key.providerID))
                : nil
            let outgoing = state.slot(for: key)
            DefaultLoginTransition.clear(key, label: label, in: &state)
            if var cleared = state.slot(for: key) {
                let wasParked = outgoing?.phase == .detached || outgoing?.phase == .cleared
                let hidden = wasParked
                    ? outgoing?.parked?.reminders.hiddenPopoverWindows : popoverHiddenWindows[key]
                cleared.parked?.reminders.hiddenPopoverWindows = hidden
                if !wasParked, popoverHiddenWindows[key] != nil {
                    cleared.pendingMirror = PendingMirror(reminders: ParkedReminders.none)
                }
                state.upsert(cleared)
            }
        }
        if state != before { commitDefaultLogin(state) }
        finishDefaultLoginMirror(for: key)
    }

    private func finishDefaultLoginMirror(for key: AccountKey) {
        guard var state = defaultLoginState, var slot = state.slot(for: key), let pending = slot.pendingMirror else { return }
        writeMirror(pending, for: key)
        slot.pendingMirror = nil
        // A launch between this write and the next reading sees that continuity was deliberately removed.
        if pending.removesContinuity { slot.continuityRemoved = true }
        state.upsert(slot)
        commitDefaultLogin(state)
    }

    func defaultLoginDidRename(_ key: AccountKey, to label: String) {
        guard key.accountID == .primary, var state = defaultLoginState else { return }
        let before = state
        DefaultLoginTransition.rename(key, to: label, in: &state)
        if state != before { commitDefaultLogin(state) }
    }

    /// KTD6: notes whether this build left the slot without a continuity record.
    func defaultLoginDidUpdateContinuity(for key: AccountKey, removed: Bool) {
        guard var state = defaultLoginState, var slot = state.slot(for: key),
              slot.continuityRemoved != removed
        else { return }
        slot.continuityRemoved = removed
        state.upsert(slot)
        commitDefaultLogin(state)
    }

    /// Reserve a display number beyond both tracked and remembered accounts.
    func unnamedOrdinalForNewAccount(for providerID: ProviderID) -> Int? {
        guard let state = defaultLoginState,
              state.remembered.contains(where: { $0.providerID == providerID })
        else { return nil }
        return DefaultLoginTransition.nextUnnamedOrdinal(
            for: providerID,
            registryLabels: accounts(for: providerID).map(\.label),
            remembered: state.remembered
        )
    }

    /// R11: one record commit; the registry and the reminder stores are not touched.
    func defaultLoginRenameRemembered(_ key: AccountKey, to label: String) -> Bool {
        guard var state = defaultLoginState else { return false }
        let before = state
        guard DefaultLoginTransition.renameRemembered(key, to: label, in: &state) else { return false }
        if state != before { commitDefaultLogin(state) }
        return true
    }

    /// R11: one record commit, none when the row is already hidden.
    func defaultLoginHideRemembered(_ key: AccountKey) -> Bool {
        guard var state = defaultLoginState else { return false }
        let before = state
        guard DefaultLoginTransition.hideRemembered(key, in: &state) else { return false }
        if state != before { commitDefaultLogin(state) }
        return true
    }

    func commitDefaultLogin(_ state: DefaultLoginRecordsState) {
        let previous = defaultLoginState
        defaultLoginState = state
        // R1: an owner the commit stopped referencing (an extra's previous account, an
        // evicted remembered account) loses its series. A crash before this runs is finished
        // by the same reconciliation at launch.
        if previous?.slots.map(\.historyOwner) != state.slots.map(\.historyOwner)
            || previous?.remembered.map(\.reminders.historyOwner) != state.remembered.map(\.reminders.historyOwner) {
            reconcileHistoryOwners()
        }
        // The rows depend only on the remembered list and the slots' bindings; the steady
        // per-reading commit changes neither, so it skips the rebuild.
        if previous?.remembered != state.remembered
            || previous?.slots.map(\.binding) != state.slots.map(\.binding) {
            publishRememberedRows()
        }
        guard let data = DefaultLoginRecordsCodec.encode(state) else { return }
        defaultLoginRecordStore?.write(data)
    }

    private func publishRememberedRows() {
        let rows = defaultLoginState.map(DefaultLoginTransition.rememberedRows(in:)) ?? [:]
        guard rows != rememberedAccountRows else { return }
        rememberedAccountRows = rows
        ageRememberedSnapshots()
    }


    /// KTD10: the engine's wake is one of the three moments remembered rows age.
    func engineDidWake() {
        ageRememberedSnapshots()
    }

    /// Ages every visible remembered row's last reading as of now (U6 mode). Assigned only
    /// when the result changed, so an unchanged age invalidates no view.
    func ageRememberedSnapshots() {
        let date = now()
        var aged: [AccountKey: UsageSnapshot] = [:]
        for rows in rememberedAccountRows.values {
            for row in rows where !row.isHidden {
                guard let stored = row.snapshot else { continue }
                aged[row.key] = UsageContinuityPolicy.rememberedSnapshot(stored, at: date)
            }
        }
        if aged != rememberedDisplaySnapshots { rememberedDisplaySnapshots = aged }
    }

    private func writeMirror(_ mirror: PendingMirror, for key: AccountKey) {
        if let label = mirror.label { writeLabel(label, for: key) }
        if let reminders = mirror.reminders {
            notificationCoordinator?.restoreSignOutState(reminders.signOutNotification, for: key)
            notificationCoordinator?.restore(
                useItUp: reminders.useItUp,
                bankedBaseline: reminders.bankedBaseline,
                for: key,
                now: now()
            )
            bankedResetAcknowledgements?.restore(count: reminders.bankedAcknowledged, for: key)
            writePopoverWindowIDs(reminders.hiddenPopoverWindows ?? [], for: [key])
        }
        if mirror.removesContinuity {
            lastUsageObservations[key] = nil
            continuityCache?.remove(for: key)
        }
    }

    /// Refreshes the account index too, so a reminder evaluated in the same merge names
    /// the row by its new label.
    private func writeLabel(_ label: String, for key: AccountKey) {
        if let accountRegistry {
            accountRegistry.writeAccountName(label, for: key)
            accountsByProvider[key.providerID] = accountRegistry.accounts(
                for: key.providerID, capacity: accountCapacity(for: key.providerID)
            )
        } else if let index = accountsByProvider[key.providerID]?.firstIndex(where: { $0.key == key }) {
            accountsByProvider[key.providerID]?[index].label = label.isEmpty ? ProviderAccount.builtInDefaultLabel : label
        }
    }

    private func parkedReminders(for key: AccountKey) -> ParkedReminders {
        let parked = notificationCoordinator?.parkedState(for: key)
        return ParkedReminders(
            useItUp: parked?.useItUp ?? [],
            bankedBaseline: parked?.bankedBaseline,
            bankedAcknowledged: bankedResetAcknowledgements?.acknowledgedCount(for: key),
            signOutNotification: notificationCoordinator?.signOutState(for: key),
            hiddenPopoverWindows: popoverHiddenWindows[key]
        )
    }

    private func purgeReminders(for key: AccountKey) {
        bankedResetAcknowledgements?.purge(for: key)
        notificationCoordinator?.purge(for: key)
    }
}

@MainActor
extension UsageStore {
    /// Absence from the known roster does not retire a choice. Reconciliation only
    /// bounds each list, including the copies parked by the default-login transaction.
    func boundStoredPopoverWindowPreferences() {
        popoverHiddenWindows = popoverHiddenWindows.mapValues(PopoverWindowVisibility.bounded)
        guard var state = defaultLoginState else { return }
        for index in state.slots.indices {
            state.slots[index].parked?.reminders.boundPopoverWindowChoices()
            state.slots[index].pendingMirror?.reminders?.boundPopoverWindowChoices()
        }
        for index in state.remembered.indices {
            state.remembered[index].reminders.boundPopoverWindowChoices()
        }
        if state != defaultLoginState { commitDefaultLogin(state) }
    }

    public func hiddenPopoverWindowIDs(for key: AccountKey) -> Set<String> {
        Set(hiddenPopoverWindowOrder(for: key))
    }

    private func hiddenPopoverWindowOrder(for key: AccountKey) -> [String] {
        if let remembered = rememberedAccountRows[key.providerID]?.first(where: { $0.key == key }) {
            return remembered.hiddenPopoverWindows
        }
        let remembered = rememberedPreferenceRecord(for: key)?.reminders.hiddenPopoverWindows ?? []
        // Stored choices for the displayed slot come last when combining a merged pair.
        let others = displayGroupKeys(for: key).subtracting([key]).sorted { $0.description < $1.description }
        let combined = remembered + (others + [key]).flatMap { popoverHiddenWindows[$0] ?? [] }
        return PopoverWindowVisibility.bounded(combined)
    }

    public func setPopoverWindowShown(_ shown: Bool, for key: AccountKey, windowID: String) {
        let previous = hiddenPopoverWindowOrder(for: key)
        let wasShown = !previous.contains(windowID)
        guard shown != wasShown else { return }
        let hidden = shown ? previous.filter { $0 != windowID } : PopoverWindowVisibility.bounded(previous + [windowID])
        if let remembered = rememberedPreferenceRecord(for: key), var state = defaultLoginState,
           let index = state.remembered.firstIndex(where: { $0.key == remembered.key }) {
            state.remembered[index].reminders.hiddenPopoverWindows = hidden.isEmpty ? nil : hidden
            commitDefaultLogin(state)
            if remembered.key == key { return }
        }
        writePopoverWindowIDs(hidden, for: displayGroupKeys(for: key))
    }

    func writePopoverWindowIDs(_ windows: [String], for keys: Set<AccountKey>) {
        let hidden = PopoverWindowVisibility.bounded(windows)
        var updated = popoverHiddenWindows
        for key in keys { updated[key] = hidden.isEmpty ? nil : hidden }
        if updated != popoverHiddenWindows { popoverHiddenWindows = updated }
    }

    private func rememberedPreferenceRecord(for key: AccountKey) -> RememberedAccount? {
        let identity = boundIdentityForAccountPreferences(for: key)
        return defaultLoginState?.remembered.first { row in
            !row.isHidden && (row.key == key || (identity?.strength == .strong && row.identity == identity))
        }
    }

    /// The configured catalog includes stopped providers and suppressed built-ins.
    /// Persisted keys outside it may still be rediscovered and are retained as well.
    private var displayPreferenceAccountKeys: Set<AccountKey> {
        let primaries = accountSettingsProviderOrder.map { AccountKey(providerID: $0, accountID: .primary) }
        return Set(primaries).union(menuBarTrackedAccounts).union(accountRegistry?.configuredAccountKeys ?? [])
    }

    /// Migrate the draft's string tokens. Resolved logins continue through the existing
    /// default-login records; unknown digest tokens have no catalog entry to adopt them.
    func migratePopoverWindowPreferences() {
        guard let legacy = preferences.legacyPopoverHiddenWindows else { return }
        func ids(_ token: String) -> [String] { legacy[token] ?? [] }
        func boundIDs(for key: AccountKey, identity: AccountIdentity) -> [String] {
            let prefix = identity.strength == .strong ? "id:\(key.providerID.raw)" : "slot:\(key.description)"
            return ids("\(prefix):\(identity.digestVersion):\(identity.digest)")
        }
        var active: [AccountKey: [String]] = [:]
        let known = Dictionary(displayPreferenceAccountKeys.map { ($0.description, $0) },
                               uniquingKeysWith: { first, _ in first })
        for token in legacy.keys where token.hasPrefix("key:") {
            let description = token.dropFirst(4)
            if let key = known[String(description)] {
                active[key] = ids(token)
                continue
            }
            let parts = description.split(separator: "/", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = AccountKey(providerID: ProviderID(String(parts[0])), accountID: AccountID(String(parts[1])))
            active[key] = ids(token)
        }
        if var state = defaultLoginState {
            for index in state.slots.indices {
                let slot = state.slots[index]
                if let parked = slot.parked?.identity, slot.phase == .detached || slot.phase == .cleared {
                    let parkedIDs = boundIDs(for: slot.key, identity: parked)
                    if !parkedIDs.isEmpty { state.slots[index].parked?.reminders.hiddenPopoverWindows = parkedIDs }
                } else if let binding = slot.binding {
                    active[slot.key, default: []] += boundIDs(for: slot.key, identity: binding)
                }
            }
            for index in state.remembered.indices where !state.remembered[index].isHidden {
                let row = state.remembered[index]
                var hidden = active.removeValue(forKey: row.key) ?? []
                if let identity = row.identity { hidden += boundIDs(for: row.key, identity: identity) }
                if !hidden.isEmpty { state.remembered[index].reminders.hiddenPopoverWindows = hidden }
            }
            if state != defaultLoginState { commitDefaultLogin(state) }
        }
        popoverHiddenWindows = active.filter { !$0.value.isEmpty }
        // Replace the legacy payload even if no usable choices were found.
        preferences.popoverHiddenWindows = popoverHiddenWindows
    }
}
