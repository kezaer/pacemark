import Foundation

extension UsageStore {
    public func systemClockDidChange() {
        reschedulePolling()
        expiringResets.reconcile(self)
    }

    public func setExpiringResetsEnabled(_ enabled: Bool) {
        expiringResets.setEnabled(enabled, store: self)
    }

    public func setExpiringResetLeadTime(_ lead: ExpiringResetLeadTime) {
        expiringResets.setLeadTime(lead, store: self)
    }

    public struct ExpiringResetRow: Identifiable, Equatable, Sendable {
        public let id: AccountKey
        public let label: String
        public let inventory: ExpiringResetPresentation
    }

    public var expiringResetRows: [ExpiringResetRow] {
        displayAccounts(for: .codex).compactMap(expiringResetRow).sorted { left, right in
            guard let first = left.inventory.firstExpiry else { return false }
            guard let second = right.inventory.firstExpiry else { return true }
            return first < second
        }
    }

    func expiringResetRow(for row: DisplayAccount) -> ExpiringResetRow? {
        guard row.account.providerID == .codex, !row.isRemembered else { return nil }
        let name = desktopAccountName(for: row.account)
        let title = row.account.borrowedHome?.source.accountNameIncludingSource(name) ?? name
        let group = expiringResetRefreshKeys(for: row.key)
        return .init(id: row.key, label: title, inventory: .init(readings: group.map(snapshot(for:)), now: now()))
    }

    func expiringResetTargets() -> [ExpiringResetAutomation.Target] {
        accounts(for: .codex).compactMap { account -> ExpiringResetAutomation.Target? in
            let key = account.key
            guard schedulerIsEligible(key),
                  setupCoordinator?.state(for: key).holdsDisplayMerge != true,
                  let owner = strongAccountIdentity(for: key)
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
        let shown = displayKey(for: key)
        return [shown] + displayGroupKeys(for: key).filter { $0 != shown }
    }

    func updateExpiringResetCacheLead(_ lead: ExpiringResetLeadTime?) async {
        for account in accounts(for: .codex) {
            await (schedulerProvider(for: account.key) as? any CodexResetDetailsRefreshing)?.setResetCreditLead(lead)
        }
    }

    func notifyExpiringReset(target: ExpiringResetAutomation.Target, eventID: UUID, used: Bool, failure: String? = nil) {
        let key = target.account.key
        let display = displayKey(for: key)
        let rows = displayAccounts(for: key.providerID)
        let outcome: NotificationContent.ResetOutcome = used ? .expiringUsed : .expiringFailed
        let label = rows.count > 1 ? rows.first(where: { $0.key == display })?.label : nil
        let name = ProviderID.codex.displayName
        let account = label.map { "\(name) (\($0))" } ?? name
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

/// Banked expiry rows from the latest reading of one display account.
public struct ExpiringResetPresentation: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public let text: String
        public let absolute: String?
        public let lastRead: String?
        public let spoken: String
        public let help: String

        public var spokenLastRead: String? { lastRead.map(Countdown.spokenAge) }
    }

    public let lines: [Line]
    let firstExpiry: Date?

    init(readings: [UsageSnapshot], now: Date,
         timeZone: TimeZone = .current, locale: Locale = .current) {
        // Merged homes report the same inventory. Never add their credits together.
        let counted = readings.filter { $0.bankedResets != nil }
        let live = counted.filter { $0.freshness == .live }
        let latest = (live.isEmpty ? counted : live).max {
            ($0.capturedAt ?? .distantPast) < ($1.capturedAt ?? .distantPast)
        }
        let count = latest?.bankedResets
        let detailed = counted.filter { $0.bankedResets == count && $0.bankedCreditDetails != nil }.max {
            ($0.bankedCreditDetails?.observedAt ?? .distantPast) < ($1.bankedCreditDetails?.observedAt ?? .distantPast)
        }
        let details = detailed?.bankedCreditDetails
        let dates = (details?.credits.compactMap(\.expiresAt) ?? [])
            .filter { $0.timeIntervalSinceReferenceDate.isFinite && now < $0 }
            .sorted().prefix(max(0, count ?? 0))
        firstExpiry = dates.first
        let source = detailed ?? latest
        let isStale = source.map { $0.freshness != .live } == true || details?.isRecent(at: now) == false
        let lastRead = details?.observedAt ?? latest?.capturedAt
        let age = isStale ? Countdown.updatedLabel(capturedAt: lastRead, now: now).map { "Last read \($0)" } : nil

        if dates.isEmpty {
            let text = count == 0 ? "None" : "Unknown"
            let help = count == 0 ? "No banked resets" : "Reset expiry dates are unavailable"
            lines = [Line(text: text, absolute: nil, lastRead: age, spoken: help, help: help)]
        } else {
            lines = dates.enumerated().map { index, date in
                let time = ResetPresentation.expiryTime(date, now: now, timeZone: timeZone, locale: locale)
                return Line(
                    text: time.countdown,
                    absolute: time.absolute,
                    lastRead: index == 0 ? age : nil,
                    spoken: "Expires in \(time.spokenDuration)",
                    help: "Expires \(time.exact)"
                )
            }
        }
    }
}
