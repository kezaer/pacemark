import Foundation
import Observation
import OSLog

enum ExpiringResetResult: Sendable, Equatable {
    case used
    case failed(FailureReason)
}

@MainActor
@Observable public final class ExpiringResetAutomation {
    typealias Attempt = @MainActor (CodexResetOperation, ProviderAccount) async -> ExpiringResetResult

    public private(set) var settings = ExpiringResetSettings()
    public private(set) var journalUnavailable = false
    private var records: [ExpiringResetRecord] = []
    private var activeEvent: ExpiringResetEvent?

    @ObservationIgnored private let ledger: ExpiringResetLedger?
    @ObservationIgnored private let attempt: Attempt?
    @ObservationIgnored private let automatic: Bool
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var consentRevision = 0
    @ObservationIgnored private var requestedEnabled: Bool?
    @ObservationIgnored private var requestedLead: ExpiringResetLeadTime?
    private static let logger = Logger(subsystem: "com.kezaer.pacemark", category: "ExpiringResets")

    public init() {
        ledger = nil
        attempt = nil
        automatic = false
    }

    public convenience init(transport: CodexExpiringResetTransport) {
        self.init(journal: AccountStorage.baseDirectoryURL.deletingLastPathComponent()
            .appendingPathComponent("expiring-resets.v1.json"), attempt: transport.attempt)
    }

    init(journal: URL, automatic: Bool = true, attempt: @escaping Attempt) {
        self.ledger = ExpiringResetLedger(file: journal)
        self.attempt = attempt
        self.automatic = automatic
        transact { _ in }
    }

    deinit { timer?.cancel() }

    func setEnabled(_ enabled: Bool, store: UsageStore) {
        consentRevision += 1
        if ledger == nil { settings.isEnabled = enabled }
        else { requestedEnabled = enabled }
        reconcile(store)
    }

    func setLeadTime(_ lead: ExpiringResetLeadTime, store: UsageStore) {
        if ledger == nil { settings.leadTime = lead }
        else { requestedLead = lead }
        reconcile(store)
    }

    func reconcile(_ store: UsageStore) {
        guard ledger != nil else { return }
        let targets = store.expiringResetTargets()
        let date = store.now()
        let observations = targets.flatMap { target in
            store.expiringResetDates(for: target.account.key, after: date).map {
                ExpiringResetEvent(owner: target.owner, expiry: $0)
            }
        }
        let saved: Void? = transact { state in
            if let requestedEnabled { state.settings.isEnabled = requestedEnabled }
            if let requestedLead { state.settings.leadTime = requestedLead }
            if state.settings.isEnabled { state.observe(observations) }
        }
        if saved != nil {
            requestedEnabled = nil
            requestedLead = nil
        } else if requestedEnabled == false {
            settings.isEnabled = false
        }
        schedule(store, targets: targets, now: date)
    }

    private func schedule(_ store: UsageStore, targets: [Target], now: Date) {
        timer?.cancel()
        timer = nil
        guard automatic, !running else { return }
        let deadline: Date
        if journalUnavailable {
            deadline = now.addingTimeInterval(5)
        } else {
            guard settings.isEnabled,
                  let next = nextEvent(targets: targets, now: now) else { return }
            deadline = wake(for: next.record, now: now)
        }
        timer = Task { [weak self, weak store] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSince(now))))
            guard !Task.isCancelled, let self, let store else { return }
            timer = nil
            await advance(store)
        }
    }

    struct Target: Equatable, Sendable {
        let account: ProviderAccount
        let owner: AccountIdentity
        let generation: UInt64
    }

    private func nextEvent(targets: [Target], now: Date) -> (record: ExpiringResetRecord, target: Target)? {
        var seen = Set<AccountIdentity>()
        return targets.compactMap { target -> (ExpiringResetRecord, Target)? in
            guard seen.insert(target.owner).inserted,
                  let earliest = records.filter({ $0.event.owner == target.owner && $0.isPending })
                    .min(by: { $0.event.expiry < $1.event.expiry })
            else { return nil }
            return (earliest, target)
        }.min { wake(for: $0.0, now: now) < wake(for: $1.0, now: now) }
    }

    private func wake(for record: ExpiringResetRecord, now: Date) -> Date {
        now < record.event.expiry ? record.nextWake(lead: settings.leadTime) : record.canReportExpiryAt
    }

    func advance(_ store: UsageStore) async {
        guard !running, let attempt else { return }
        running = true
        defer {
            running = false
            reconcile(store)
        }
        reconcile(store)
        let date = store.now()
        guard settings.isEnabled, !journalUnavailable,
              let (record, target) = nextEvent(targets: store.expiringResetTargets(), now: date),
              !(date < wake(for: record, now: date))
        else { return }

        if !(date < record.event.expiry) {
            if transact({ $0.finish(record.event, outcome: .expired, now: date) }) == true {
                Self.logger.info("An expiring reset reached its deadline.")
                if record.lastAttempt != nil {
                    store.notifyExpiringReset(target: target, eventID: record.idempotencyKey, used: false)
                }
            }
            return
        }

        guard let reserved = transact({ $0.reserve(record.event, now: date) }) ?? nil else { return }
        let revision = consentRevision
        activeEvent = record.event
        defer { activeEvent = nil }
        let operation = CodexResetOperation(attempt: reserved) { [weak self, weak store] inventory in
            guard let self, let store, revision == self.consentRevision,
                  store.isCurrentExpiringResetTarget(target)
            else { return nil }
            let now = store.now()
            let available = inventory.filter { now < $0.expiry }.sorted {
                $0.expiry == $1.expiry ? $0.id < $1.id : $0.expiry < $1.expiry
            }
            return self.transact { state -> String? in
                guard state.settings.isEnabled else { return nil }
                state.observe(available.map { .init(owner: target.owner, expiry: $0.expiry) })
                let earliest = state.records.filter { $0.event.owner == target.owner && $0.isPending }
                    .map(\.event.expiry).min()
                guard earliest == reserved.event.expiry,
                      let selected = available.first(where: { $0.expiry == earliest && reserved.matchesPin($0.id) }),
                      state.authorize(reserved, creditID: selected.id, now: now)
                else { return nil }
                return selected.id
            } ?? nil
        }
        guard await attempt(operation, target.account) == .used else { return }
        if transact({ $0.finish(record.event, outcome: .used, now: store.now()) }) == true {
            await store.confirmExpiringReset(target: target, eventID: record.idempotencyKey)
        }
    }

    func activity(owner: AccountIdentity?, fallbackDates: [Date], now: Date) -> ExpiringResetActivity {
        if let owner, activeEvent?.owner == owner { return .using }
        let history = records.filter { $0.event.owner == owner }
        let last = history.filter { !$0.isPending }.max { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }
        let pending = history.filter(\.isPending).min { $0.event.expiry < $1.event.expiry }
        if pending?.outcome == .retrying { return .retrying }
        let next = pending?.nextWake(lead: settings.leadTime)
        if let last {
            if last.outcome == .used, let time = last.completedAt { return .used(time, next: next) }
            return .expired(attempted: last.lastAttempt != nil, next: next)
        }
        if let next { return .next(next) }
        if let expiry = fallbackDates.min() { return .next(expiry.addingTimeInterval(-settings.leadTime.interval)) }
        return .noExpiry
    }

    @discardableResult
    private func transact<Result>(_ change: (inout ExpiringResetLedger.State) -> Result) -> Result? {
        guard let ledger else { return nil }
        do {
            let (state, result) = try ledger.transaction(change)
            if settings != state.settings { settings = state.settings }
            if records != state.records { records = state.records }
            if journalUnavailable { journalUnavailable = false }
            return result
        } catch {
            if !journalUnavailable { journalUnavailable = true }
            return nil
        }
    }
}

public enum ExpiringResetActivity: Equatable, Sendable {
    case next(Date), used(Date, next: Date? = nil), using, retrying, expired(attempted: Bool, next: Date? = nil), noExpiry

    public func text(now: Date) -> String {
        func nextText(_ date: Date) -> String {
            now < date ? "Next in \(Countdown.string(to: date, now: now))" : "Next attempt due now"
        }
        func following(_ date: Date?) -> String {
            date.map { " · \(nextText($0))" } ?? ""
        }
        switch self {
        case .next(let date): return nextText(date)
        case .used(let date, let next):
            let age = now.timeIntervalSince(date)
            if age < 60 { return "Used a reset just now" + following(next) }
            return "Used a reset \(Countdown.string(to: now, now: date)) ago" + following(next)
        case .using: return "Checking expiring resets…"
        case .retrying: return "Failed, retrying"
        case .expired(let attempted, let next):
            return (attempted ? "Couldn’t use an expiring reset" : "Reset expired") + following(next)
        case .noExpiry: return "No reset with a known expiry"
        }
    }
}
