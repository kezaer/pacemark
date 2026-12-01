import Foundation
import Observation
import OSLog

enum ExpiringResetStop: String, Codable, Sendable {
    case signIn, subscriptionRequired, updateCodex, identityChanged, installCodex, noCredit
    case noEligibleLimit, unexpectedReply, couldNotStart, refused

    var isHomeLocal: Bool {
        switch self {
        case .signIn, .subscriptionRequired, .identityChanged, .installCodex, .updateCodex, .couldNotStart: true
        case .noCredit, .noEligibleLimit, .unexpectedReply, .refused: false
        }
    }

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
        case .updateCodex: "Update Codex to use resets"
        case .installCodex: "Install the Codex CLI"
        default: reason.message
        }
    }
}

enum ExpiringResetResult: Sendable, Equatable, Error {
    case used, gone, expired, declined, waitingForEligibleLimit
    case retry(FailureReason)
    case unconfirmed(FailureReason)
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
    private(set) var sendingAccount: AccountKey?
    var sendingOwner: AccountIdentity? { sendingAccount == nil ? nil : activeEvent?.owner }

    @ObservationIgnored private let ledger: ExpiringResetLedger?
    @ObservationIgnored private let attempt: Attempt?
    @ObservationIgnored private let sleep: Sleep?
    @ObservationIgnored private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var reload: Task<Void, Never>?
    @ObservationIgnored private var edit: Task<Void, Never>?
    @ObservationIgnored private var needsReload = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var consentRevision = 0
    @ObservationIgnored private var leadRevision = 0
    @ObservationIgnored private var localConsentBlocked = false
    @ObservationIgnored private var disablePending = false
    @ObservationIgnored private var disableMarkerWriteFailed = false
    @ObservationIgnored private var settingsWriteFailed = false
    @ObservationIgnored private var journalRetryAt: ContinuousClock.Instant?
    @ObservationIgnored private var appliedRevision: UInt64 = 0
    @ObservationIgnored private var confirmed: [ExpiringResetEvent: (target: Target, sentAt: Date?)] = [:]
    private static let logger = Logger(subsystem: "com.kezaer.pacemark", category: "ExpiringResets")

    public init() {
        ledger = nil
        attempt = nil
        sleep = nil
        monotonicNow = { ContinuousClock.now }
    }

    public convenience init(transport: CodexExpiringResetTransport) {
        let file = AccountStorage.baseDirectoryURL.deletingLastPathComponent().appendingPathComponent("expiring-resets.v1.json")
        let marker = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.kezaer.pacemark.expiring-resets/pending-disable")
        self.init(journal: ExpiringResetLedger(file: file, disableMarker: marker), attempt: transport.attempt)
    }

    init(
        journal: ExpiringResetLedger,
        sleep: Sleep? = { try await Task.sleep(for: .seconds($0)) },
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        attempt: @escaping Attempt
    ) {
        ledger = journal
        self.attempt = attempt
        self.sleep = sleep
        self.monotonicNow = monotonicNow
    }

    deinit { timer?.cancel() }

    func setEnabled(_ enabled: Bool, store: UsageStore) {
        consentRevision += 1
        guard let ledger else {
            settings.isEnabled = enabled
            return
        }
        localConsentBlocked = true
        timer?.cancel()
        timer = nil
        if !enabled {
            disablePending = true
            settings.isEnabled = false
            journalUnavailable = true
            // Publish revocation before the asynchronous journal write or another send.
            do {
                try ledger.disableMarker.request()
                disableMarkerWriteFailed = false
            } catch {
                disableMarkerWriteFailed = true
                Self.logger.error("Couldn’t write the automatic reset revocation marker.")
            }
            journalRetryAt = nil
            reconcile(store)
            return
        }
        guard !disablePending else {
            reconcile(store)
            return
        }
        let revision = consentRevision
        changeSettings(store) { settings in
            guard try ledger.disableMarker.token() == nil else { return false }
            settings.isEnabled = true
            return true
        } saved: { [weak self] saved in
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
        changeSettings(store) { $0.leadTime = lead; return true }
    }

    private func changeSettings(
        _ store: UsageStore, change: @escaping @Sendable (inout ExpiringResetSettings) throws -> Bool,
        saved: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        let previous = edit
        edit = Task { [weak self, weak store] in
            await previous?.value
            guard let self, let store, let ledger else { return }
            do {
                let (state, changed, revision) = try await ledger.transaction { try change(&$0.settings) }
                settingsWriteFailed = false
                journalRetryAt = nil
                saved(changed)
                apply(state, revision: revision)
                reconcile(store)
            } catch {
                saved(false)
                settingsWriteFailed = !settings.isEnabled
                journalUnavailable = true
                backOffJournal()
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
        guard let ledger, journalBackoffRemaining == nil else { return }
        let revision = consentRevision
        let token: Data?
        do { token = try await ledger.pendingDisableToken(republish: disableMarkerWriteFailed) }
        catch {
            if disablePending { await persistDisable(ledger, force: true) }
            else {
                journalUnavailable = true
                backOffJournal()
            }
            return
        }
        guard consentRevision == revision else { return }
        if token != nil || disableMarkerWriteFailed {
            if token != nil { disableMarkerWriteFailed = false }
            disablePending = true
            await persistDisable(ledger, force: disableMarkerWriteFailed)
            await store.updateExpiringResetCacheLead(nil)
            return
        }
        if disablePending {
            // Another instance durably consumed the marker while this one was backing off.
            disablePending = false
            localConsentBlocked = false
            settingsWriteFailed = false
        }
        let observations = store.expiringResetTargets().flatMap { target in
            store.expiringResetDates(for: target.account.key, after: date).map {
                ExpiringResetEvent(owner: target.owner, expiry: $0)
            }
        }
        await transact { state in
            state.prune(now: date)
            if state.settings.isEnabled { state.observe(observations) }
        }
        if journalUnavailable { backOffJournal() }
        await store.updateExpiringResetCacheLead(settings.isEnabled ? settings.leadTime : nil)
    }

    private func persistDisable(_ ledger: ExpiringResetLedger, force: Bool) async {
        settings.isEnabled = false
        journalUnavailable = true
        let revision = consentRevision
        let persisted = await transact({ state -> Data? in
            // Re-read under the journal lock so a stale retry can't undo a newer enable
            // after another instance already persisted and cleared this revocation.
            let token = force ? try? ledger.disableMarker.token() : try ledger.disableMarker.token()
            if token != nil || force { state.settings.isEnabled = false }
            return token
        }, afterSave: { _, token in
            if let token { try ledger.disableMarker.clear(token) }
        })
        if persisted != nil, consentRevision == revision {
            disablePending = false
            disableMarkerWriteFailed = false
            localConsentBlocked = false
            settingsWriteFailed = false
            journalUnavailable = false
        } else if persisted == nil {
            backOffJournal()
        }
    }

    private func schedule(_ store: UsageStore) {
        timer?.cancel()
        timer = nil
        guard let sleep, !running, reload == nil else { return }
        let now = store.now()
        let interval: TimeInterval
        if let remaining = journalBackoffRemaining {
            guard needsJournalRetry else { return }
            interval = remaining
        } else if journalUnavailable {
            guard needsJournalRetry else { return }
            interval = journalRetryAt == nil ? 60 : 0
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

    private func nextEvent(targets: [Target], now: Date) -> (record: ExpiringResetRecord, targets: [Target])? {
        let byOwner = Dictionary(grouping: targets, by: \.owner)
        return records.compactMap { record -> (ExpiringResetRecord, [Target])? in
            guard record.isPending, let homes = byOwner[record.event.owner] else { return nil }
            return (record, homes)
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
            sendingAccount = nil
            activeEvent = nil
            running = false
            if journalUnavailable { backOffJournal() }
            if needsReload { reconcile(store) } else { schedule(store) }
        }
        await edit?.value
        await reload?.value
        guard journalBackoffRemaining == nil else { return }
        await reloadState(store)
        await persistConfirmations(store)
        let date = store.now()
        guard settings.isEnabled, !journalUnavailable,
              let next = nextEvent(targets: store.expiringResetTargets(), now: date),
              !(date < wake(for: next.record, now: date))
        else { return }

        var record = next.record
        let candidates = next.targets.sorted { store.expiringResetTargetPriority($0) < store.expiringResetTargetPriority($1) }
        guard let first = candidates.first else { return }
        let event = record.event
        let expired = !(date < event.expiry)
        if expired && !record.isPinned {
            await expire(record, target: first, store: store)
            return
        }

        let revision = consentRevision
        let lead = leadRevision
        activeEvent = event
        let mayContinue: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, revision == consentRevision, lead == leadRevision, !localConsentBlocked,
                  !disablePending, !journalUnavailable
            else { return false }
            return true
        }
        var terminalFailures: [AttemptOutcome] = []
        var preflightRetry: AttemptOutcome?
        var afterHomeFailure = false
        for target in candidates {
            guard mayContinue(), expired || store.now() < event.expiry else { break }
            guard store.isCurrentExpiringResetTarget(target) else { continue }
            let outcome = await attemptReset(attempt, record: record, target: target, store: store,
                                             afterHomeFailure: afterHomeFailure, mayContinue: mayContinue)
            switch outcome.result {
            case .stopped(let reason) where reason.isHomeLocal:
                terminalFailures.append(outcome)
                if candidates.count > 1, let sentAt = outcome.sentAt {
                    // The server refused this send definitively. Keep its pin and key when trying another home.
                    guard let updated = await recordDefinitiveHomeFailure(event, sentAt: sentAt) else { return }
                    record = updated
                    afterHomeFailure = true
                }
            case .retry where outcome.sentAt == nil:
                preflightRetry = preflightRetry ?? outcome
            default:
                await applyOutcome(outcome, to: record, expired: expired, store: store, mayContinue: mayContinue)
                return
            }
        }

        if let preflightRetry {
            await applyOutcome(preflightRetry, to: record, expired: expired, store: store, mayContinue: mayContinue)
        } else if let last = terminalFailures.last,
                  store.expiringResetTargets().filter({ $0.owner == event.owner }).allSatisfy({ target in
                      terminalFailures.contains { $0.target == target }
                  }) {
            await applyOutcome(last, to: record, expired: expired, store: store, mayContinue: mayContinue)
        }
    }

    private struct AttemptOutcome {
        let target: Target
        let result: ExpiringResetResult
        let sentAt: Date?
    }

    private func attemptReset(
        _ attempt: Attempt, record: ExpiringResetRecord, target: Target, store: UsageStore,
        afterHomeFailure: Bool, mayContinue: @escaping @MainActor @Sendable () -> Bool
    ) async -> AttemptOutcome {
        let maySend: @MainActor @Sendable () -> Bool = { [weak store] in
            mayContinue() && store?.isCurrentExpiringResetTarget(target) == true
        }
        var sentAt: Date?
        let operation = CodexResetOperation(event: record.event) { [weak self, weak store] inventory, send in
            guard let self, let store, maySend() else { return .resolved(.declined) }
            let previousSendingAccount = sendingAccount
            sendingAccount = target.account.key
            let decision = await authorize(record, inventory: inventory, now: store.now, maySend: maySend,
                                           send: send, afterHomeFailure: afterHomeFailure)
            if decision == .sent {
                sentAt = records.first { $0.event == record.event }?.lastAttempt
            } else {
                sendingAccount = previousSendingAccount
            }
            return decision
        }
        let log = CodexResetLog.automatic
        let started = log.attemptStarted()
        let result = await attempt(operation, target.account)
        log.attemptEnded(result, since: started)
        return .init(target: target, result: result, sentAt: sentAt)
    }

    private func recordDefinitiveHomeFailure(_ event: ExpiringResetEvent, sentAt: Date) async -> ExpiringResetRecord? {
        await transact { state -> ExpiringResetRecord? in
            guard let index = state.records.firstIndex(where: { $0.event == event && $0.isPending }),
                  state.records[index].lastAttempt == sentAt, state.records[index].lastSendReply == .unconfirmed
            else { return nil }
            state.recordDefinitiveReply(event, sentAt: sentAt)
            return state.records[index]
        } ?? nil
    }

    private func applyOutcome(
        _ outcome: AttemptOutcome, to record: ExpiringResetRecord, expired: Bool, store: UsageStore,
        mayContinue: @MainActor @Sendable () -> Bool
    ) async {
        let event = record.event
        let (target, result, sentAt) = (outcome.target, outcome.result, outcome.sentAt)
        if result == .used {
            confirmed[event] = (target, sentAt)
            await persistConfirmations(store)
            return
        }
        switch result {
        case .used: break
        case .gone:
            let date = store.now()
            await transact { _ = $0.finish(event, outcome: .gone, now: date) }
        case .stopped(let reason):
            let date = store.now()
            let lastSend = sentAt
            if let finished = await transact({ state -> ExpiringResetRecord? in
                if reason.isHomeLocal {
                    guard let current = state.records.first(where: { $0.event == event && $0.isPending }),
                          current == record || (lastSend != nil && current.lastAttempt == lastSend && current.lastSendReply == .unconfirmed)
                    else { return nil }
                }
                state.recordDefinitiveReply(event, sentAt: lastSend)
                return state.finish(event, outcome: .stopped, stop: reason, now: date)
            }) ?? nil {
                store.notifyExpiringReset(target: target, eventID: finished.idempotencyKey, used: false, failure: reason.message)
            }
        case .expired:
            await expire(record, target: target, store: store, inventoryConfirmed: true)
        case .declined:
            if expired, mayContinue(), store.isCurrentExpiringResetTarget(target) {
                await expire(record, target: target, store: store)
            }
        case .unconfirmed:
            // The journal already records this send as unconfirmed.
            break
        case .waitingForEligibleLimit, .retry:
            if let sentAt {
                let retryAt = result == .waitingForEligibleLimit ? store.now().addingTimeInterval(5 * 60) : nil
                await transact { $0.recordDefinitiveReply(event, sentAt: sentAt, retryAt: retryAt) }
            } else if expired {
                await expire(record, target: target, store: store)
            } else {
                let retryAt = store.now().addingTimeInterval(60)
                await transact { state in
                    guard let index = state.records.firstIndex(where: { $0.event == event && $0.isPending }),
                          state.records[index].lastAttempt == record.lastAttempt,
                          state.records[index].lastSendReply == record.lastSendReply
                    else { return }
                    state.records[index].preflightRetryAt = retryAt
                    state.records[index].eligibilityRetryAt = nil
                }
            }
        }
    }

    private func authorize(
        _ record: ExpiringResetRecord, inventory: CodexResetInventory, now: @escaping @Sendable () -> Date,
        maySend: @escaping @MainActor @Sendable () -> Bool, send: @escaping CodexResetOperation.Send,
        afterHomeFailure: Bool
    ) async -> CodexResetDecision {
        guard let ledger else { return .resolved(.declined) }
        let decision = await transact({ state -> CodexResetDecision in
            guard DispatchQueue.main.sync(execute: { maySend() }), try ledger.disableMarker.token() == nil
            else { return .resolved(.declined) }
            let date = now()
            let event = record.event
            guard state.settings.isEnabled,
                  let current = state.records.first(where: { $0.event == event && $0.isPending }),
                  current.lastAttempt == record.lastAttempt, current.preflightRetryAt == record.preflightRetryAt,
                  current.eligibilityRetryAt == record.eligibilityRetryAt, current.lastSendReply == record.lastSendReply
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
                let unconfirmed = current.lastSendReply == .unconfirmed
                if pinned?.status == "redeemed" { return .resolved(unconfirmed ? .used : .gone) }
                if pinned?.status == "expired" || !(date < event.expiry) { return .resolved(.expired) }
                if pinned?.status == "redeeming" { return .resolved(.retry(.transient("Codex is still processing the reset"))) }
                if unconfirmed, pinned == nil, inventory.isComplete,
                   let previousCount = current.availableCountAtSend, inventory.count < previousCount {
                    return .resolved(.used)
                }
            }
            guard let selected else {
                if inventory.isComplete { return .resolved(.gone) }
                return .resolved(.stopped(.unexpectedReply))
            }
            guard date < event.expiry,
                  !(date < current.nextWake(lead: state.settings.leadTime, afterHomeFailure: afterHomeFailure)) else {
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
                decision = (try? ledger.disableMarker.whileEnabled { send(creditID, previous.idempotencyKey) })
                    ?? .resolved(.declined)
                if decision == .sent { return }
            } else {
                decision = .resolved(.declined)
            }
            // The request is one atomic pipe write. A declined or failed write sent no bytes.
            if let index = state.records.firstIndex(where: { $0.event == record.event }) { state.records[index] = previous }
        })
        return decision ?? .resolved(.declined)
    }

    private func expire(
        _ record: ExpiringResetRecord, target: Target, store: UsageStore, inventoryConfirmed: Bool = false
    ) async {
        let date = store.now()
        let finished = await transact { state -> ExpiringResetRecord? in
            guard state.settings.isEnabled,
                  let current = state.records.first(where: { $0.event == record.event }) else { return nil }
            let reportAt = inventoryConfirmed && current.lastAttempt == record.lastAttempt
                ? current.lastAttempt?.addingTimeInterval(CodexExpiringResetTransport.expiryGrace) ?? date
                : current.canReportExpiryAt
            guard !(date < reportAt) else { return nil }
            return state.finish(record.event, outcome: .expired, now: date)
        } ?? nil
        if let finished {
            Self.logger.info("An expiring reset reached its deadline.")
            if finished.wasAttempted {
                store.notifyExpiringReset(target: target, eventID: finished.idempotencyKey, used: false)
            }
        }
    }

    private func persistConfirmations(_ store: UsageStore) async {
        for (event, confirmation) in confirmed {
            let date = store.now()
            guard let receipt = await transact({ state in
                state.recordDefinitiveReply(event, sentAt: confirmation.sentAt)
                return state.finish(event, outcome: .used, now: date)
            }) else { return }
            confirmed.removeValue(forKey: event)
            if let receipt { await store.confirmExpiringReset(target: confirmation.target, eventID: receipt.idempotencyKey) }
        }
    }

    func activity(owner: AccountIdentity?, fallbackDates: [Date], now: Date) -> ExpiringResetActivity {
        if let owner, activeEvent?.owner == owner { return .using }
        let history = records.filter { $0.event.owner == owner }
        let last = history.filter { !$0.isPending && $0.outcome != .gone }.max {
            ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast)
        }
        let pending = history.filter(\.isPending).min { wake(for: $0, now: now) < wake(for: $1, now: now) }
        if pending?.eligibilityRetryAt != nil { return .waitingForEligibleLimit }
        if pending?.outcome == .retrying || pending?.preflightRetryAt != nil { return .retrying }
        let next = pending?.nextWake(lead: settings.leadTime)
        if let last {
            if let stop = last.stop { return .stopped(stop.message, next: next) }
            if last.outcome == .used, let time = last.completedAt { return .used(time, next: next) }
            return .expired(attempted: last.wasAttempted, pinned: last.isPinned, next: next)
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

    private var needsJournalRetry: Bool { settings.isEnabled || disablePending || !confirmed.isEmpty }

    private var journalBackoffRemaining: TimeInterval? {
        guard let journalRetryAt else { return nil }
        let now = monotonicNow()
        guard now < journalRetryAt else { return nil }
        let parts = now.duration(to: journalRetryAt).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private func backOffJournal() {
        guard needsJournalRetry, journalBackoffRemaining == nil else { return }
        journalRetryAt = monotonicNow().advanced(by: .seconds(60))
    }

    private func apply(_ state: ExpiringResetLedger.State, revision: UInt64) {
        guard appliedRevision < revision else { return }
        appliedRevision = revision
        var updated = state.settings
        if localConsentBlocked || disablePending { updated.isEnabled = false }
        if settings != updated { settings = updated }
        if records != state.records { records = state.records }
        journalUnavailable = settingsWriteFailed || disablePending
    }

    @discardableResult
    private func transact<Result: Sendable>(
        _ change: @escaping @Sendable (inout ExpiringResetLedger.State) throws -> Result,
        afterSave: @escaping @Sendable (inout ExpiringResetLedger.State, inout Result) throws -> Void = { _, _ in }
    ) async -> Result? {
        guard let ledger else { return nil }
        do {
            let (state, result, revision) = try await ledger.transaction(change, afterSave: afterSave)
            journalRetryAt = nil
            apply(state, revision: revision)
            return result
        } catch {
            journalUnavailable = true
            return nil
        }
    }
}
public enum ExpiringResetActivity: Equatable, Sendable {
    case next(Date), used(Date, next: Date? = nil), using, retrying, waitingForEligibleLimit
    case expired(attempted: Bool, pinned: Bool = false, next: Date? = nil), noExpiry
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
        case .waitingForEligibleLimit: return "Waiting: no limit to refill yet"
        case .stopped(let reason, let next): return "Stopped: \(reason)" + following(next)
        case .expired(let attempted, let pinned, let next):
            return (attempted && !pinned ? "Couldn’t use an expiring reset" : "Reset expired") + following(next)
        case .noExpiry: return "No reset with a known expiry"
        }
    }
}
