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

    public struct ExpiringResetRow: Equatable, Sendable {
        public enum Status: Equatable, Sendable {
            case supported(ExpiringResetActivity)
            case paused(String)
            case unsupported(String)
        }

        public let label: String
        public let status: Status
    }

    public func expiringResetRow(for row: DisplayAccount) -> ExpiringResetRow {
        let account = row.account
        let title = desktopAccountName(for: account)
        let reason: String?
        let source = expiringResetAccount(for: row)
        switch account.providerID {
        case .codex:
            if row.isRemembered { reason = "This account is no longer connected." }
            else { reason = source == nil ? "Attached Codex homes are read-only." : nil }
        case .claude: reason = "Claude Code’s usage report doesn’t show when banked resets expire."
        default: reason = "Pacemark has no official way to use a banked reset here."
        }
        if let reason { return .init(label: title, status: .unsupported(reason)) }
        guard providerOrder.contains(account.providerID) else {
            return .init(label: title, status: .paused("Turned off in Accounts"))
        }
        let key = source?.key ?? account.key
        let date = now()
        return .init(label: title, status: .supported(expiringResets.activity(
            owner: warmUpAccountIdentity(for: key),
            fallbackDates: expiringResetDates(for: key, after: date), now: date
        )))
    }

    private func expiringResetAccount(for row: DisplayAccount) -> ProviderAccount? {
        guard row.account.providerID == .codex, !row.isRemembered else { return nil }
        if row.account.borrowedHome == nil { return row.account }
        let map = displayMergeMaps[.codex] ?? [:]
        return accounts(for: .codex).first { $0.borrowedHome == nil && map[$0.key] == row.key }
    }

    func expiringResetTargets() -> [ExpiringResetAutomation.Target] {
        accounts(for: .codex).compactMap { account in
            let key = account.key
            guard account.borrowedHome == nil, schedulerIsEligible(key),
                  setupCoordinator?.state(for: key).holdsDisplayMerge != true,
                  let owner = warmUpAccountIdentity(for: key)
            else { return nil }
            return .init(account: account, owner: owner, generation: schedulerAttachmentGeneration(for: key))
        }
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
        let visible = displayMergeMaps[key.providerID]?[key] ?? key
        await (schedulerProvider(for: key) as? any CodexResetDetailsRefreshing)?.invalidateResetCreditDetails()
        if visible != key {
            await (schedulerProvider(for: visible) as? any CodexResetDetailsRefreshing)?.invalidateResetCreditDetails()
        }
        guard isCurrentExpiringResetTarget(target) else { return }
        let currentVisible = displayMergeMaps[key.providerID]?[key] ?? key
        if currentVisible != visible, currentVisible != key {
            await (schedulerProvider(for: currentVisible) as? any CodexResetDetailsRefreshing)?.invalidateResetCreditDetails()
        }
        guard isCurrentExpiringResetTarget(target) else { return }
        scheduler.requestPostAccountAction(displayMergeMaps[key.providerID]?[key] ?? key)
        notifyExpiringReset(target: target, eventID: eventID, used: true)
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
        let title = used ? "Used a reset before it expired" : "Couldn’t use an expiring reset"
        let label = rows.count > 1 ? rows.first(where: { $0.key == display })?.label : nil
        let account = label.map { "Codex (\($0))" } ?? "Codex"
        let body = used ? "Pacemark used one banked reset for \(account)." : failure.map { "\(account). \($0)." }
            ?? "Pacemark couldn’t use the banked reset for \(account) before its deadline."
        let content = NotificationContent(
            identifier: "expiring-reset.\(eventID.uuidString)", threadIdentifier: NotificationContent.threadIdentifier(for: display),
            title: title, body: body, target: .init(account: display)
        )
        notificationCoordinator?.postExpiringReset(content) { [weak self] in
            guard let self else { return false }
            return self.notificationsEnabled && self.isCurrentExpiringResetTarget(target)
        }
    }
}
