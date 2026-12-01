import Foundation

extension UsageStore {
    public struct ManualResetOffer: Equatable, Sendable {
        public let count: Int
        let displayKey: AccountKey
        let target: ExpiringResetAutomation.Target
        let expiry: Date?
        let accountLabel: String?

        public var confirmationText: String {
            let refill = accountLabel.map { "Refills eligible limits for \($0)." } ?? "Refills eligible limits."
            return refill + (count == 1 ? " This is your last reset." : " \(count - 1) of \(count) resets left after this.")
        }
    }

    public enum ManualResetStatus: Equatable, Sendable {
        case available(ManualResetOffer)
        case unavailable(String)
        case readOnly
        case using

        public var offer: ManualResetOffer? {
            guard case .available(let offer) = self else { return nil }
            return offer
        }
    }

    public enum ManualResetFeedback: Equatable, Sendable {
        case noEligibleLimit
        case failure(FailureReason)

        public var message: String {
            switch self {
            case .noEligibleLimit: "No limit to refill right now"
            case .failure(let reason): reason.message
            }
        }
    }

    public func bankedResetSnapshot(for key: AccountKey) -> UsageSnapshot? {
        guard let account = expiringResetAccount(for: key) else { return nil }
        return snapshot(for: account.key)
    }

    public func refreshDisplayedAccountNow(_ key: AccountKey) {
        refreshAccountNow(key)
        if let owner = expiringResetAccount(for: key), owner.key != key { refreshAccountNow(owner.key) }
    }

    public func manualResetStatus(for key: AccountKey) -> ManualResetStatus? {
        guard key.providerID == .codex, expiringResets.canRedeem,
              let row = displayAccounts(for: .codex).first(where: { $0.key == key }), !row.isRemembered
        else { return nil }
        guard let account = expiringResetAccount(for: row) else { return .readOnly }
        guard let target = expiringResetTargets().first(where: { $0.account.key == account.key }) else {
            return .unavailable("Refresh this account before using a reset.")
        }
        if expiringResets.isUsing(owner: target.owner) { return .using }
        let reading = snapshot(for: account.key)
        guard reading.freshness == .live, let count = reading.bankedResets, count > 0 else {
            return .unavailable("Refresh usage to check for resets.")
        }
        guard let observedAt = resetInventoryObservation(reading) else {
            return .unavailable("Refresh usage to check for resets.")
        }
        guard !expiringResets.awaitsInventory(owner: target.owner, observedAt: observedAt) else {
            return .unavailable("Waiting for updated usage.")
        }
        return .available(.init(count: count, displayKey: key, target: target,
                                expiry: expiringResetDates(for: account.key, after: now()).first,
                                accountLabel: resetAccountLabel(for: key)))
    }

    private func resetInventoryObservation(_ reading: UsageSnapshot) -> Date? {
        reading.bankedCreditDetails?.observedAt ?? reading.capturedAt
    }

    public func manualResetFeedback(for key: AccountKey) -> ManualResetFeedback? {
        guard let (offer, feedback) = manualResetFeedbackEntry, offer.displayKey == key,
              isCurrentExpiringResetTarget(offer.target),
              let snapshot = bankedResetSnapshot(for: key), snapshot.freshness == .live,
              snapshot.bankedResets == offer.count else { return nil }
        return feedback
    }

    public func clearManualResetFeedback(for key: AccountKey? = nil) {
        if let key {
            guard key.providerID == .codex else { return }
            manualResetFeedbackGenerations[key, default: 0] += 1
        } else {
            manualResetFeedbackGeneration += 1
            manualResetFeedbackGenerations.removeAll()
        }
        guard let (offer, _) = manualResetFeedbackEntry,
              key == nil || key == offer.displayKey || key == offer.target.account.key else { return }
        manualResetFeedbackEntry = nil
    }

    @discardableResult
    public func useBankedReset(_ offer: ManualResetOffer) async -> FailureReason? {
        let current = manualResetStatus(for: offer.displayKey)
        // A second press must leave the running attempt and its feedback alone.
        guard current != .using else { return nil }
        guard isCurrentExpiringResetTarget(offer.target) else { return nil }
        guard current?.offer == offer,
              let observedAt = resetInventoryObservation(snapshot(for: offer.target.account.key)) else {
            let failure = FailureReason.transient("Your available resets changed. Refresh usage and try again.")
            manualResetFeedbackEntry = (offer, .failure(failure))
            return failure
        }
        clearManualResetFeedback(for: offer.displayKey)
        let feedback = manualResetFeedbackGeneration
        let displayFeedback = manualResetFeedbackGenerations[offer.displayKey]
        let ownerFeedback = manualResetFeedbackGenerations[offer.target.account.key]
        let result = await expiringResets.useReset(offer, observedAt: observedAt, store: self)
        guard isCurrentExpiringResetTarget(offer.target) else { return nil }
        let notice: ManualResetFeedback
        switch result {
        case .used: return nil
        case .gone, .declined, .expired:
            notice = .failure(.transient("Your available resets changed. Refresh usage and try again."))
        case .waitingForEligibleLimit, .stopped(.noEligibleLimit):
            notice = .noEligibleLimit
        case .retry(let reason), .unconfirmed(let reason): notice = .failure(reason)
        case .stopped(let stop): notice = .failure(stop.manualReason)
        }
        if feedback == manualResetFeedbackGeneration,
           displayFeedback == manualResetFeedbackGenerations[offer.displayKey],
           ownerFeedback == manualResetFeedbackGenerations[offer.target.account.key],
           bankedResetSnapshot(for: offer.displayKey)?.bankedResets == offer.count {
            manualResetFeedbackEntry = (offer, notice)
        }
        if case .failure(let reason) = notice { return reason }
        return nil
    }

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
        guard let source = expiringResetAccount(for: row) else { return nil }
        let title = desktopAccountName(for: row.account)
        guard providerOrder.contains(.codex) else {
            return .init(id: row.key, label: title, status: .paused("Turned off in Accounts"))
        }
        let key = source.key
        let date = now()
        return .init(id: row.key, label: title, status: .supported(expiringResets.activity(
            owner: warmUpAccountIdentity(for: key),
            fallbackDates: expiringResetDates(for: key, after: date), now: date
        )))
    }

    private func expiringResetAccount(for row: DisplayAccount) -> ProviderAccount? {
        guard row.account.providerID == .codex, !row.isRemembered else { return nil }
        let map = displayMergeMaps[.codex] ?? [:]
        if let builtIn = accounts(for: .codex).first(where: {
            $0.isBuiltIn && $0.borrowedHome == nil && map[$0.key] == row.key
        }) { return builtIn }
        return row.account.borrowedHome == nil ? row.account : nil
    }

    private func expiringResetAccount(for key: AccountKey) -> ProviderAccount? {
        guard key.providerID == .codex,
              let row = displayAccounts(for: .codex).first(where: { $0.key == key }) else { return nil }
        return expiringResetAccount(for: row)
    }

    private func resetAccountLabel(for display: AccountKey) -> String? {
        let rows = displayAccounts(for: .codex)
        guard rows.count > 1, let row = rows.first(where: { $0.key == display }) else { return nil }
        return desktopAccountName(for: row.account)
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

    func confirmExpiringReset(target: ExpiringResetAutomation.Target, eventID: UUID, manual: Bool, notify: Bool = true) async {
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
        let display = displayMergeMaps[key.providerID]?[key] ?? key
        scheduler.requestPostAccountAction(key)
        if display != key { scheduler.requestPostAccountAction(display) }
        if manualResetFeedbackEntry?.0.target == target { manualResetFeedbackEntry = nil }
        guard notify else { return }
        if manual {
            let label = resetAccountLabel(for: display)
            let title = label.map { "Used a reset for \($0)" } ?? "Used a reset"
            let content = NotificationContent(
                identifier: "used-reset.\(eventID.uuidString)", threadIdentifier: NotificationContent.threadIdentifier(for: display),
                title: title, body: "One Codex reset was used.",
                level: .passive, target: .init(account: display)
            )
            notificationCoordinator?.postExpiringReset(content) { [weak self] in
                guard let self else { return false }
                return self.notificationsEnabled && self.isCurrentExpiringResetTarget(target)
            }
        } else {
            notifyExpiringReset(target: target, eventID: eventID, used: true)
        }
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
