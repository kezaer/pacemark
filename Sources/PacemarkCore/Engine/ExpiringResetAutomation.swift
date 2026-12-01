import Foundation
import Observation
import OSLog

enum ExpiringResetStop: String, Codable, Sendable {
    case signIn, subscriptionRequired, updateCodex, identityChanged, installCodex, noCredit
    case noEligibleLimit, unexpectedReply, couldNotStart, refused

    var reason: FailureReason {
        switch self {
        case .signIn: .needsReauth("Sign in to Codex again")
        case .subscriptionRequired: .scopeDenied("Sign in to Codex with a ChatGPT subscription")
        case .updateCodex: .providerSetup(.codexAppServerUnsupported)
        case .identityChanged: .needsReauth("The Codex account changed")
        case .installCodex: .providerSetup(.codexCLIMissing)
        case .noCredit: .scopeDenied("Codex reports no reset available")
        case .noEligibleLimit: .scopeDenied("No Codex limit can be reset")
        case .unexpectedReply: .decode("Couldn’t read the Codex reset response")
        case .couldNotStart: .providerSetup(.codexAppServerUnavailable)
        case .refused: .scopeDenied("Codex declined the reset")
        }
    }

    var message: String {
        switch self {
        case .updateCodex: "Update Codex"
        case .installCodex: "Install the Codex CLI"
        default: reason.message
        }
    }
}

enum ExpiringResetResult: Sendable, Equatable, Error {
    case used, gone, declined
    case retry(FailureReason)
    case stopped(ExpiringResetStop)
}

@MainActor
@Observable public final class ExpiringResetAutomation {
    typealias Attempt = @MainActor (CodexResetOperation, ProviderAccount) async -> ExpiringResetResult
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    public private(set) var settings = ExpiringResetSettings()
    public private(set) var journalUnavailable = false
    private var records: [ExpiringResetRecord] = []
    private var activeEvent: ExpiringResetEvent?

    @ObservationIgnored private let ledger: ExpiringResetLedger?
    @ObservationIgnored private let attempt: Attempt?
    @ObservationIgnored private let sleep: Sleep?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var reload: Task<Void, Never>?
    @ObservationIgnored private var edit: Task<Void, Never>?
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var consentRevision = 0
    @ObservationIgnored private var leadRevision = 0
    @ObservationIgnored private var localConsentBlocked = false
    @ObservationIgnored private var settingsWriteFailed = false
    @ObservationIgnored private var journalRetryAt: Date?
    @ObservationIgnored private var appliedRevision: UInt64 = 0
    @ObservationIgnored private var confirmed: [ExpiringResetEvent: Target] = [:]
    private static let logger = Logger(subsystem: "com.kezaer.pacemark", category: "ExpiringResets")

    public init() {
        ledger = nil
        attempt = nil
        sleep = nil
    }

    public convenience init(transport: CodexExpiringResetTransport) {
        self.init(journal: ExpiringResetLedger(file: AccountStorage.baseDirectoryURL.deletingLastPathComponent()
            .appendingPathComponent("expiring-resets.v1.json")), attempt: transport.attempt)
    }

    init(
        journal: ExpiringResetLedger,
        sleep: Sleep? = { try await Task.sleep(for: .seconds($0)) },
        attempt: @escaping Attempt
    ) {
        ledger = journal
        self.attempt = attempt
        self.sleep = sleep
    }

    deinit { timer?.cancel() }

    func setEnabled(_ enabled: Bool, store: UsageStore) {
        consentRevision += 1
        guard ledger != nil else {
            settings.isEnabled = enabled
            return
        }
        localConsentBlocked = true
        if !enabled { settings.isEnabled = false }
        timer?.cancel()
        timer = nil
        let revision = consentRevision
        changeSettings(store) { $0.isEnabled = enabled } saved: { [weak self] saved in
            guard let self, revision == consentRevision else { return }
            localConsentBlocked = !saved
        }
    }

    func setLeadTime(_ lead: ExpiringResetLeadTime, store: UsageStore) {
        leadRevision += 1
        guard ledger != nil else {
            settings.leadTime = lead
            return
        }
        changeSettings(store) { $0.leadTime = lead }
    }

    private func changeSettings(
        _ store: UsageStore, change: @escaping @Sendable (inout ExpiringResetSettings) -> Void,
        saved: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        let previous = edit
        edit = Task { [weak self, weak store] in
            await previous?.value
            guard let self, let store, let ledger else { return }
            do {
                let (state, _, revision) = try await ledger.transaction { change(&$0.settings) }
                settingsWriteFailed = false
                journalRetryAt = nil
                saved(true)
                apply(state, revision: revision)
                reconcile(store)
            } catch {
                saved(false)
                settingsWriteFailed = !settings.isEnabled
                journalUnavailable = true
                backOffJournal(at: store.now())
                schedule(store)
            }
        }
    }

    func waitForSettingsEdit() async { await edit?.value }

    func waitForReconciliation() async { await reload?.value }

    func reconcile(_ store: UsageStore) {
        guard ledger != nil else { return }
        timer?.cancel()
        timer = nil
        needsReload = true
        guard reload == nil, !running else { return }
        reload = Task { [weak self, weak store] in
            guard let self, let store else { return }
            await edit?.value
            repeat {
                needsReload = false
                await reloadState(store)
            } while needsReload && !running
            reload = nil
            schedule(store)
        }
    }

    private func reloadState(_ store: UsageStore) async {
        let date = store.now()
        if let journalRetryAt, date < journalRetryAt { return }
        let observations = store.expiringResetTargets().flatMap { target in
            store.expiringResetDates(for: target.account.key, after: date).map {
                ExpiringResetEvent(owner: target.owner, expiry: $0)
            }
        }
        await transact { state in
            state.prune(now: date)
            if state.settings.isEnabled { state.observe(observations) }
        }
        if journalUnavailable { backOffJournal(at: date) }
        await store.updateExpiringResetCacheLead(settings.isEnabled ? settings.leadTime : nil)
    }

    private func schedule(_ store: UsageStore) {
        timer?.cancel()
        timer = nil
        guard let sleep, !running, reload == nil else { return }
        let now = store.now()
        let interval: TimeInterval
        if let journalRetryAt, now < journalRetryAt {
            guard settings.isEnabled || !confirmed.isEmpty else { return }
            interval = journalRetryAt.timeIntervalSince(now)
        } else if journalUnavailable {
            guard settings.isEnabled || !confirmed.isEmpty else { return }
            interval = 60
        } else if settings.isEnabled, let next = nextEvent(targets: store.expiringResetTargets(), now: now) {
            let soon = next.record.event.expiry.addingTimeInterval(-settings.leadTime.interval).timeIntervalSince(now)
            let untilWake = wake(for: next.record, now: now).timeIntervalSince(now)
            interval = min(untilWake, soon > 3_600 ? soon - 3_600 : 60)
        } else if !confirmed.isEmpty {
            interval = 60
        } else { return }

        timer = Task { [weak self, weak store] in
            try? await sleep(max(0, interval))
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
        let byOwner = Dictionary(targets.map { ($0.owner, $0) }, uniquingKeysWith: { first, _ in first })
        return records.compactMap { record -> (ExpiringResetRecord, Target)? in
            guard record.isPending, let target = byOwner[record.event.owner] else { return nil }
            return (record, target)
        }.min {
            let first = wake(for: $0.0, now: now), second = wake(for: $1.0, now: now)
            return first == second ? $0.0.event.expiry < $1.0.event.expiry : first < second
        }
    }

    private func wake(for record: ExpiringResetRecord, now: Date) -> Date {
        now < record.event.expiry ? record.nextWake(lead: settings.leadTime) : record.canReportExpiryAt
    }

    func advance(_ store: UsageStore) async {
        guard !running, let attempt else { return }
        running = true
        defer {
            activeEvent = nil
            running = false
            if journalUnavailable { backOffJournal(at: store.now()) }
            if needsReload { reconcile(store) } else { schedule(store) }
        }
        await edit?.value
        await reload?.value
        if let journalRetryAt, store.now() < journalRetryAt { return }
        await reloadState(store)
        await persistConfirmations(store)
        let date = store.now()
        guard settings.isEnabled, !journalUnavailable,
              let (record, target) = nextEvent(targets: store.expiringResetTargets(), now: date),
              !(date < wake(for: record, now: date))
        else { return }

        let event = record.event
        let expired = !(date < event.expiry)
        if expired && !record.isPinned {
            await expire(record, target: target, store: store)
            return
        }

        let revision = consentRevision
        let lead = leadRevision
        activeEvent = event
        let maySend: @MainActor @Sendable () -> Bool = { [weak self, weak store] in
            guard let self, let store, revision == consentRevision, lead == leadRevision, !localConsentBlocked,
                  !journalUnavailable, store.isCurrentExpiringResetTarget(target)
            else { return false }
            return true
        }
        let operation = CodexResetOperation(event: event) { [weak self, weak store] inventory, send in
            guard let self, let store, maySend() else { return .resolved(.declined) }
            return await authorize(record, inventory: inventory, now: store.now, maySend: maySend, send: send)
        }
        let result = await attempt(operation, target.account)
        if result == .used {
            confirmed[event] = target
            await persistConfirmations(store)
            return
        }
        guard maySend() else { return }
        switch result {
        case .used: break
        case .gone:
            let date = store.now()
            await transact { _ = $0.finish(event, outcome: .gone, now: date) }
        case .stopped(let reason):
            let date = store.now()
            if let finished = await transact({ $0.finish(event, outcome: .stopped, stop: reason, now: date) }) ?? nil {
                store.notifyExpiringReset(target: target, eventID: finished.idempotencyKey, used: false, failure: reason.message)
            }
        case .declined, .retry:
            if expired {
                await expire(record, target: target, store: store)
            } else if case .retry = result {
                let retryAt = store.now().addingTimeInterval(60)
                await transact { state in
                    guard let index = state.records.firstIndex(where: { $0.event == event && $0.isPending }),
                          state.records[index].lastAttempt == record.lastAttempt
                    else { return }
                    state.records[index].preflightRetryAt = retryAt
                }
            }
        }
    }

    private func authorize(
        _ record: ExpiringResetRecord, inventory: CodexResetInventory, now: @escaping @Sendable () -> Date,
        maySend: @escaping @MainActor @Sendable () -> Bool, send: @escaping CodexResetOperation.Send
    ) async -> CodexResetDecision {
        let decision = await transact({ state -> CodexResetDecision in
            guard DispatchQueue.main.sync(execute: { maySend() }) else { return .resolved(.declined) }
            let date = now()
            let event = record.event
            guard state.settings.isEnabled,
                  let current = state.records.first(where: { $0.event == event && $0.isPending }),
                  current.lastAttempt == record.lastAttempt, current.preflightRetryAt == record.preflightRetryAt
            else { return .resolved(.declined) }

            let available = inventory.available
            state.observe(available.compactMap { row in
                guard let expiry = row.expiry, date < expiry else { return nil }
                return .init(owner: event.owner, expiry: expiry)
            })
            let candidates = available.filter { $0.expiry == event.expiry }
            let selected = current.isPinned
                ? candidates.first(where: { current.matchesPin($0.id) })
                : candidates.min(by: { $0.id < $1.id })
            if current.isPinned {
                let pinned = inventory.rows.first(where: { current.matchesPin($0.id) })
                if pinned?.status == "redeemed" { return .resolved(.used) }
                if pinned?.status == "redeeming" { return .resolved(.retry(.transient("Codex is still processing the reset"))) }
                if pinned == nil, inventory.isComplete,
                   date < event.expiry, let previousCount = current.availableCountAtSend, inventory.count < previousCount {
                    return .resolved(.used)
                }
            }
            guard let selected else {
                if inventory.isComplete { return .resolved(.gone) }
                return .resolved(.stopped(.unexpectedReply))
            }
            guard date < event.expiry, !(date < current.nextWake(lead: state.settings.leadTime)) else {
                return .resolved(.declined)
            }
            // New earlier credits take priority only if ready. An earlier event in backoff
            // must never block a different credit approaching its own deadline.
            let earlier = state.records.contains { candidate in
                let earlier = candidate.event
                return candidate.isPending && earlier.owner == event.owner && date < earlier.expiry
                    && earlier.expiry < event.expiry && !(date < candidate.nextWake(lead: state.settings.leadTime))
                    && available.contains { $0.expiry == earlier.expiry && (!candidate.isPinned || candidate.matchesPin($0.id)) }
            }
            guard !earlier, let index = state.records.firstIndex(where: { $0.event == event }) else {
                return .resolved(.declined)
            }
            state.records[index].reserve(creditID: selected.id, count: inventory.count, now: date)
            return .reserved(previous: current, creditID: selected.id)
        }, afterSave: { state, decision in
            guard case let .reserved(previous, creditID) = decision else { return }
            if DispatchQueue.main.sync(execute: { maySend() }), now() < record.event.expiry {
                decision = send(creditID, previous.idempotencyKey)
                if decision == .sent { return }
            } else {
                decision = .resolved(.declined)
            }
            // The request is one atomic pipe write. A declined or failed write sent no bytes.
            if let index = state.records.firstIndex(where: { $0.event == record.event }) { state.records[index] = previous }
        })
        return decision ?? .resolved(.declined)
    }

    private func expire(_ record: ExpiringResetRecord, target: Target, store: UsageStore) async {
        let date = store.now()
        let finished = await transact { state -> ExpiringResetRecord? in
            guard state.settings.isEnabled,
                  let current = state.records.first(where: { $0.event == record.event }),
                  !(date < current.canReportExpiryAt) else { return nil }
            return state.finish(record.event, outcome: .expired, now: date)
        } ?? nil
        if let finished {
            Self.logger.info("An expiring reset reached its deadline.")
            if finished.lastAttempt != nil {
                store.notifyExpiringReset(target: target, eventID: finished.idempotencyKey, used: false)
            }
        }
    }

    private func persistConfirmations(_ store: UsageStore) async {
        for (event, target) in confirmed {
            let date = store.now()
            guard let receipt = await transact({ $0.finish(event, outcome: .used, now: date) }) else { return }
            confirmed.removeValue(forKey: event)
            if let receipt { await store.confirmExpiringReset(target: target, eventID: receipt.idempotencyKey) }
        }
    }

    func activity(owner: AccountIdentity?, fallbackDates: [Date], now: Date) -> ExpiringResetActivity {
        if let owner, activeEvent?.owner == owner { return .using }
        let history = records.filter { $0.event.owner == owner }
        let last = history.filter { !$0.isPending && $0.outcome != .gone }.max {
            ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast)
        }
        let pending = history.filter(\.isPending).min { wake(for: $0, now: now) < wake(for: $1, now: now) }
        if pending?.outcome == .retrying || pending?.preflightRetryAt != nil { return .retrying }
        let next = pending?.nextWake(lead: settings.leadTime)
        if let last {
            if let stop = last.stop { return .stopped(stop.message, next: next) }
            if last.outcome == .used, let time = last.completedAt { return .used(time, next: next) }
            return .expired(attempted: last.lastAttempt != nil, next: next)
        }
        if let next { return .next(next) }
        let fallback = fallbackDates.first { expiry in
            guard let owner else { return true }
            let event = ExpiringResetEvent(owner: owner, expiry: expiry)
            return !history.contains { $0.event == event }
        }
        if let fallback { return .next(fallback.addingTimeInterval(-settings.leadTime.interval)) }
        return .noExpiry
    }

    private func backOffJournal(at date: Date) {
        guard settings.isEnabled || !confirmed.isEmpty else { return }
        if let journalRetryAt, date < journalRetryAt { return }
        journalRetryAt = date.addingTimeInterval(60)
    }

    private func apply(_ state: ExpiringResetLedger.State, revision: UInt64) {
        guard appliedRevision < revision else { return }
        appliedRevision = revision
        var updated = state.settings
        if localConsentBlocked { updated.isEnabled = false }
        if settings != updated { settings = updated }
        if records != state.records { records = state.records }
        if journalUnavailable != settingsWriteFailed { journalUnavailable = settingsWriteFailed }
    }

    @discardableResult
    private func transact<Result: Sendable>(
        _ change: @escaping @Sendable (inout ExpiringResetLedger.State) -> Result,
        afterSave: @escaping @Sendable (inout ExpiringResetLedger.State, inout Result) -> Void = { _, _ in }
    ) async -> Result? {
        guard let ledger else { return nil }
        do {
            let (state, result, revision) = try await ledger.transaction(change, afterSave: afterSave)
            apply(state, revision: revision)
            return result
        } catch {
            journalUnavailable = true
            return nil
        }
    }
}
public enum ExpiringResetActivity: Equatable, Sendable {
    case next(Date), used(Date, next: Date? = nil), using, retrying, expired(attempted: Bool, next: Date? = nil), noExpiry
    case stopped(String, next: Date? = nil)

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
        case .stopped(let reason, let next): return "Stopped: \(reason)" + following(next)
        case .expired(let attempted, let next):
            return (attempted ? "Couldn’t use an expiring reset" : "Reset expired") + following(next)
        case .noExpiry: return "No reset with a known expiry"
        }
    }
}
