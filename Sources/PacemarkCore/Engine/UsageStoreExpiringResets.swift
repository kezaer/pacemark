import Foundation

extension UsageStore {
    public func systemClockDidChange() { expiringResets.reconcile(self) }

    public func setExpiringResetsEnabled(_ enabled: Bool) {
        expiringResets.setEnabled(enabled, store: self)
    }

    public func setExpiringResetLeadTime(_ lead: ExpiringResetLeadTime) {
        expiringResets.setLeadTime(lead, store: self)
    }

    public struct ExpiringResetRow: Identifiable, Equatable, Sendable {
        public let id: AccountKey
        public let label: String
        public let pauseReason: String?
        public let inventory: ExpiringResetPresentation
    }

    public var expiringResetRows: [ExpiringResetRow] {
        displayAccounts(for: .codex).compactMap(expiringResetRow)
    }

    func expiringResetRow(for row: DisplayAccount) -> ExpiringResetRow? {
        guard row.account.providerID == .codex, !row.isRemembered else { return nil }
        let name = desktopAccountName(for: row.account)
        let title = row.account.borrowedHome?.source.accountNameIncludingSource(name) ?? name
        let group = expiringResetRefreshKeys(for: row.key)
        let owner = group.lazy.compactMap { self.strongAccountIdentity(for: $0) }.first
        let paused = !providerOrder.contains(.codex)
        let availableHomes = group.filter(schedulerIsEligible)
        let supported = availableHomes.contains { codexSupportsTimedReset($0) != false }
        let pauseReason: String? = if paused { SettingsCopy.turnedOffInAccounts }
            else if !availableHomes.isEmpty && !supported { ExpiringResetStop.updateCodex.message }
            else { nil }
        let eligible = expiringResetTargets().contains { $0.owner == owner }
        let inventory = expiringResets.presentation(
            owner: owner, readings: group.map(snapshot(for:)), now: now(),
            eligible: !paused && supported && eligible,
            previewEligible: !paused && supported
        )
        return .init(id: row.key, label: title, pauseReason: pauseReason, inventory: inventory)
    }

    private func codexSupportsTimedReset(_ key: AccountKey) -> Bool? {
        observedCLIVersions[key].flatMap(CodexAppServerVersion.init(observedLabel:))?.supportsTargetedReset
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
        let supportsReset = codexSupportsTimedReset(key)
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

/// Read-only Settings projection of the latest credit inventory and the existing journal.
public struct ExpiringResetPresentation: Equatable, Sendable {
    public struct Label: Equatable, Sendable {
        public let text: String
        public let spoken: String
        public let help: String

        init(_ text: String, spoken: String? = nil, help: String? = nil) {
            self.text = text
            self.spoken = spoken ?? text
            self.help = help ?? text
        }
    }

    public enum State: Equatable, Sendable {
        case scheduled, inProgress, used, failed, retrying, waitingForLimit, expired, unavailable

        var title: String {
            switch self {
            case .scheduled: "Scheduled"
            case .inProgress: "In progress"
            case .used: "Used"
            case .failed: "Failed"
            case .retrying: "Failed, retrying"
            case .waitingForLimit: "Retrying when a limit can be reset"
            case .expired: "Expired"
            case .unavailable: "No longer available"
            }
        }
    }

    public struct Entry: Equatable, Sendable {
        public let expiry: Date
        public let state: State?
        public let isNext: Bool
        public let when: Label
        public let status: String?
    }

    public struct NextAttempt: Equatable, Sendable {
        public let expiry: Date
        public let date: Date
        public let label: Label
    }

    public let summary: Label
    public let freshness: Label?
    public let entries: [Entry]
    public let unknownExpiries: Int
    public let next: NextAttempt?
    public let recent: [Entry]

    public var unknownExpiryLabel: String? {
        guard unknownExpiries > 0, !entries.isEmpty else { return nil }
        return unknownExpiries == 1 ? "1 reset with no reported expiry." : "\(unknownExpiries) resets with no reported expiry."
    }

    struct Inventory {
        let count: Int?
        let expiries: [Date]
        let lastRead: Date?
        let isStale: Bool

        init(readings: [UsageSnapshot], now: Date) {
            // Merged homes report the same inventory. Use one count and one compatible
            // detail read, so shared credits are never added together.
            let counted = readings.filter { $0.bankedResets != nil }
            let live = counted.filter { $0.freshness == .live }
            let latest = (live.isEmpty ? counted : live).max {
                ($0.capturedAt ?? .distantPast) < ($1.capturedAt ?? .distantPast)
            }
            count = latest?.bankedResets
            let matching = counted.filter { $0.bankedResets == latest?.bankedResets && $0.bankedCreditDetails != nil }
            let detailed = matching.max {
                ($0.bankedCreditDetails?.observedAt ?? .distantPast) < ($1.bankedCreditDetails?.observedAt ?? .distantPast)
            }
            let details = detailed?.bankedCreditDetails
            expiries = Array((details?.credits.compactMap(\.expiresAt) ?? [])
                .filter { $0.timeIntervalSinceReferenceDate.isFinite }.sorted().prefix(max(0, count ?? 0)))
            lastRead = details?.observedAt ?? latest?.capturedAt
            let source = detailed ?? latest
            isStale = (source != nil && source?.freshness != .live) || details?.isRecent(at: now) == false
        }
    }

    init(
        inventory: Inventory, records: [ExpiringResetRecord], active: ExpiringResetEvent?,
        next nextRecord: ExpiringResetRecord?, lead: ExpiringResetLeadTime, canSchedule: Bool, now: Date
    ) {
        let expiryLabel = { (expiry: Date) -> Label in
            let time = ResetPresentation.eventTime(expiry, now: now)
            let verb = now < expiry ? "Expires" : "Expired"
            return Label("\(verb) \(time.relative)", spoken: "\(verb) \(time.spoken), \(time.exact)",
                         help: "\(verb) \(time.exact)")
        }
        unknownExpiries = max(0, (inventory.count ?? 0) - inventory.expiries.count)
        let count = switch inventory.count {
        case 0?: "No banked resets"
        case 1?: "1 banked reset"
        case let count?: "\(count) banked resets"
        case nil: "Reset inventory unavailable"
        }
        if let nearest = inventory.expiries.first(where: { now < $0 }) {
            let expiry = expiryLabel(nearest)
            summary = Label("\(count) · \(expiry.text)", spoken: "\(count). \(expiry.spoken)", help: expiry.help)
        } else if unknownExpiries > 0 {
            summary = Label("\(count) · Expiry not available yet")
        } else {
            summary = Label(count)
        }
        if inventory.isStale {
            let age = Countdown.lastReadLabel(capturedAt: inventory.lastRead, now: now)
            let read = inventory.lastRead.map { ResetPresentation.eventTime($0, now: now).exact }
            freshness = Label(age.map { "Stale reading · \($0)" } ?? "Stale reading",
                              spoken: age.map { "Stale reading. \(Countdown.spokenAge($0))" },
                              help: read.map { "Stale reading. Last read \($0)" })
        } else {
            freshness = nil
        }

        next = nextRecord.map { record in
            let date = record.nextWake(lead: lead)
            let time = ResetPresentation.eventTime(date, now: now)
            let expiry = expiryLabel(record.event.expiry)
            let title = now < date ? "Next attempt \(time.relative)" : "Next attempt due now"
            let spoken = now < date ? "Next attempt \(time.spoken)" : title
            let leadLabel = Countdown.spokenDuration("\(lead.rawValue)m")
            let scheduled = date == record.event.expiry.addingTimeInterval(-lead.interval)
            let timing = scheduled ? " · \(leadLabel) before expiry" : ""
            let inInventory = inventory.expiries.contains { ExpiringResetEvent.expiryKey($0) == record.event.expiry }
            return NextAttempt(expiry: record.event.expiry, date: date,
                               label: Label(title + timing + (inInventory ? "" : " · \(expiry.text)"),
                                            spoken: "\(spoken)\(timing). \(expiry.spoken)",
                                            help: "Next attempt \(time.exact). \(expiry.help)"))
        }

        // The journal schedules one event per expiry. Several credits can share it.
        let byExpiry = Dictionary(records.map { ($0.event.expiry, $0) }, uniquingKeysWith: { first, _ in first })
        var annotated = Set<Date>()
        var entries = inventory.expiries.map { expiry in
            let eventDate = ExpiringResetEvent.expiryKey(expiry)
            let record = annotated.insert(eventDate).inserted ? byExpiry[eventDate] : nil
            let isNext = record != nil && record?.event == nextRecord?.event
            let state: State? = if let active, record?.event == active { .inProgress }
                else if !(now < expiry) { State.expired }
                else if record?.outcome == .stopped { State.failed }
                else if let record, record.isPending, canSchedule { Self.state(of: record) }
                else { nil }
            let status = [isNext ? "Next" : nil, state == .expired ? nil : state?.title, record?.stop?.message]
                .compactMap { $0 }
            let expiryTime = expiryLabel(expiry)
            let label = Label(expiryTime.text, spoken: ([expiryTime.spoken] + status).joined(separator: ". "),
                              help: expiryTime.help)
            return Entry(expiry: expiry, state: state, isNext: isNext, when: label,
                         status: status.isEmpty ? nil : status.joined(separator: " · "))
        }
        if let active, !entries.contains(where: { $0.state == .inProgress }) {
            let expiry = expiryLabel(active.expiry)
            let label = Label(expiry.text, spoken: "\(expiry.spoken). \(State.inProgress.title)", help: expiry.help)
            entries.append(Entry(expiry: active.expiry, state: .inProgress, isNext: false,
                                 when: label, status: State.inProgress.title))
            entries.sort { $0.expiry < $1.expiry }
        }
        self.entries = entries
        let cutoff = now.addingTimeInterval(-ExpiringResetLedger.State.retention)
        recent = records.compactMap { record -> (Date, Entry)? in
            guard let date = record.completedAt, !(date < cutoff) else { return nil }
            let state = Self.state(of: record)
            let time = ResetPresentation.eventTime(date, now: now)
            let original = ResetPresentation.eventTime(record.event.expiry, now: now)
            let sameExpiry = state == .expired && record.event.expiry == date
            let detail = record.stop?.message ?? (sameExpiry ? nil : "Original expiry \(original.relative)")
            let expiry = sameExpiry ? "" : ". Original expiry \(original.exact)"
            let cause = record.stop.map { ". \($0.message)" } ?? ""
            let label = Label("\(state.title) \(time.relative)",
                              spoken: "\(state.title) \(time.spoken), \(time.exact)\(cause)\(expiry)",
                              help: "\(state.title) \(time.exact)\(cause)\(expiry)")
            return (date, Entry(expiry: record.event.expiry, state: state, isNext: false, when: label, status: detail))
        }.sorted { $0.0 == $1.0 ? $0.1.expiry < $1.1.expiry : $1.0 < $0.0 }.map(\.1)
    }

    private static func state(of record: ExpiringResetRecord) -> State {
        switch record.outcome {
        case .scheduled, .retrying:
            if record.eligibilityRetryAt != nil { return .waitingForLimit }
            return record.outcome == .retrying || record.preflightRetryAt != nil ? .retrying : .scheduled
        case .used: return .used
        case .expired: return .expired
        case .gone: return .unavailable
        case .stopped: return .failed
        }
    }
}
