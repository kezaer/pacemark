import Foundation

extension UsageStore {
    public var expiringResetsDisplayDate: Date { now() }

    public func systemClockDidChange() { expiringResets.reconcile(self) }

    public func setExpiringResetsEnabled(_ enabled: Bool) {
        expiringResets.setEnabled(enabled, store: self)
    }

    public func setExpiringResetLeadTime(_ lead: ExpiringResetLeadTime) {
        expiringResets.setLeadTime(lead, store: self)
    }

    public struct ExpiringResetRow: Identifiable, Equatable, Sendable {
        public enum Status: Equatable, Sendable {
            case supported(ExpiringResetActivity)
            case paused(String)
        }

        public let id: AccountKey
        public let label: String
        public let status: Status
    }

    public var expiringResetRows: [ExpiringResetRow] {
        displayAccounts(for: .codex).compactMap(expiringResetRow)
    }

    func expiringResetRow(for row: DisplayAccount) -> ExpiringResetRow? {
        guard row.account.providerID == .codex, !row.isRemembered else { return nil }
        let name = desktopAccountName(for: row.account)
        let title = row.account.borrowedHome?.source.accountNameIncludingSource(name) ?? name
        guard providerOrder.contains(.codex) else {
            return .init(id: row.key, label: title, status: .paused(SettingsCopy.turnedOffInAccounts))
        }
        let key = row.key
        let date = now()
        let merged = mergedBuiltIn(shownBy: key)
        let dates = expiringResetDates(for: key, after: date) + (merged.map { expiringResetDates(for: $0, after: date) } ?? [])
        return .init(id: row.key, label: title, status: .supported(expiringResets.activity(
            owner: warmUpAccountIdentity(for: key) ?? merged.flatMap { warmUpAccountIdentity(for: $0) },
            fallbackDates: dates.sorted(), now: date
        )))
    }

    func expiringResetTargets() -> [ExpiringResetAutomation.Target] {
        accounts(for: .codex).compactMap { account -> ExpiringResetAutomation.Target? in
            let key = account.key
            guard schedulerIsEligible(key),
                  setupCoordinator?.state(for: key).holdsDisplayMerge != true,
                  let owner = warmUpAccountIdentity(for: key)
            else { return nil }
            return .init(account: account, owner: owner, generation: schedulerAttachmentGeneration(for: key))
        }
    }

    func expiringResetTargetPriority(_ target: ExpiringResetAutomation.Target) -> (Int, Int, Int) {
        let key = target.account.key
        // Attached usage reports the app-server version. HTTP usage may leave the CLI unknown.
        let supportsReset = observedCLIVersions[key].flatMap(CodexAppServerVersion.init(observedLabel:))?.supportsTargetedReset
        let executable = switch supportsReset {
        case true?: 0
        case nil: 1
        case false?: 2
        }
        return (snapshot(for: key).freshness == .live ? 0 : 1, executable, isMergedAway(key) ? 1 : 0)
    }

    func expiringResetDates(for key: AccountKey, after date: Date) -> [Date] {
        let reading = snapshot(for: key)
        guard reading.freshness == .live, let count = reading.bankedResets, count > 0,
              let details = reading.bankedCreditDetails else { return [] }
        return Array(details.credits.compactMap(\.expiresAt).filter { date < $0 }.sorted().prefix(count))
    }

    func isCurrentExpiringResetTarget(_ target: ExpiringResetAutomation.Target) -> Bool {
        expiringResetTargets().contains {
            $0.account.key == target.account.key && $0.owner == target.owner && $0.generation == target.generation
        }
    }

    func confirmExpiringReset(target: ExpiringResetAutomation.Target, eventID: UUID) async {
        let key = target.account.key
        guard isCurrentExpiringResetTarget(target) else { return }
        let initialKeys = expiringResetRefreshKeys(for: key)
        for account in initialKeys {
            await (schedulerProvider(for: account) as? any CodexResetDetailsRefreshing)?.invalidateResetCreditDetails()
        }
        guard isCurrentExpiringResetTarget(target) else { return }
        let currentKeys = expiringResetRefreshKeys(for: key)
        for account in currentKeys where !initialKeys.contains(account) {
            await (schedulerProvider(for: account) as? any CodexResetDetailsRefreshing)?.invalidateResetCreditDetails()
        }
        guard isCurrentExpiringResetTarget(target) else { return }
        let refreshKeys = expiringResetRefreshKeys(for: key).filter { initialKeys.contains($0) || currentKeys.contains($0) }
        let log = CodexResetLog.automatic
        let started = log.refreshStarted()
        scheduler.requestPostAccountAction(refreshKeys.first ?? key) { _ in
            log.refreshEnded(since: started)
        }
        for account in refreshKeys.dropFirst() { scheduler.requestPostAccountAction(account) }
        notifyExpiringReset(target: target, eventID: eventID, used: true)
    }

    private func expiringResetRefreshKeys(for key: AccountKey) -> [AccountKey] {
        if let shown = displayMergeMaps[key.providerID]?[key] { return [shown, key] }
        if let hidden = mergedBuiltIn(shownBy: key) { return [key, hidden] }
        return [key]
    }

    func updateExpiringResetCacheLead(_ lead: ExpiringResetLeadTime?) async {
        for account in accounts(for: .codex) {
            await (schedulerProvider(for: account.key) as? any CodexResetDetailsRefreshing)?.setResetCreditLead(lead)
        }
    }

    func notifyExpiringReset(target: ExpiringResetAutomation.Target, eventID: UUID, used: Bool, failure: String? = nil) {
        let key = target.account.key
        let display = displayMergeMaps[key.providerID]?[key] ?? key
        let rows = displayAccounts(for: key.providerID)
        let outcome: NotificationContent.ResetOutcome = used ? .expiringUsed : .expiringFailed
        let label = rows.count > 1 ? rows.first(where: { $0.key == display })?.label : nil
        let account = label.map { "Codex (\($0))" } ?? "Codex"
        let body = used ? "Pacemark used one banked reset for \(account)." : failure.map { "\(account). \($0)." }
            ?? "Pacemark couldn’t use the banked reset for \(account) before its deadline."
        let content = NotificationContent(
            identifier: "expiring-reset.\(eventID.uuidString)", threadIdentifier: NotificationContent.threadIdentifier(for: display),
            title: outcome.text, body: body, target: .init(account: display)
        )
        notificationCoordinator?.postExpiringReset(content) { [weak self] in
            guard let self else { return false }
            return self.notificationsEnabled && self.isCurrentExpiringResetTarget(target)
        }
    }
}
