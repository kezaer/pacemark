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
        case .noCredit: .scopeDenied("Codex reports no resets left")
        case .noEligibleLimit: .scopeDenied("Your Codex usage doesn’t need a reset yet")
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

    var manualReason: FailureReason {
        switch self {
        case .updateCodex: .scopeDenied("Update Codex to use resets.")
        case .couldNotStart, .unexpectedReply: .transient("Couldn’t use the reset. Try again.")
        case .installCodex: .notLoggedIn("Install the Codex CLI to use resets.")
        default: reason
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
    @ObservationIgnored private var confirmed: [ExpiringResetEvent: (target: Target, key: UUID)] = [:]
    @ObservationIgnored private var manualFailures: [ExpiringResetEvent: (result: ExpiringResetResult, send: ExpiringResetRecord.SendReceipt?)] = [:]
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

    /// The QA fixture exercises the production decision, journal and UI without a CLI.
    public static func demo(expiry: Date, count: Int, showsFailure: Bool = false) -> ExpiringResetAutomation {
        .init(journal: ExpiringResetLedger(), sleep: nil) { operation, _ in
            let rows: [CodexResetCredit] = operation.selectsCreditOnServer ? [] : [.init(id: "fixture-credit", expiry: expiry)]
            let inventory = CodexResetInventory(count: count, rows: rows)
            switch await operation.authorize(inventory, { _, _ in .sent }) {
            case .sent:
                if showsFailure { return .stopped(.couldNotStart) }
                try? await Task.sleep(for: .seconds(8))
                return .used
            case .resolved(let result): return result
            case .reserved: return .stopped(.unexpectedReply)
            }
        }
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

    var canRedeem: Bool { attempt != nil }

    func isUsing(owner: AccountIdentity) -> Bool { activeEvent?.owner == owner }

    func awaitsInventory(owner: AccountIdentity, observedAt: Date) -> Bool {
        confirmed.keys.contains { $0.owner == owner } || records.contains { $0.wasUsed(since: observedAt, by: owner) }
    }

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
        } else {
            let targets = store.expiringResetTargets()
            let owners = Set(targets.map(\.owner))
            var wakeIntervals = records.compactMap {
                pinCheckAt($0, hasTarget: owners.contains($0.event.owner))?.timeIntervalSince(now)
            }
            if settings.isEnabled, let next = nextEvent(targets: targets, now: now) {
                let soon = next.record.event.expiry.addingTimeInterval(-settings.leadTime.interval).timeIntervalSince(now)
                let untilWake = wake(for: next.record, now: now).timeIntervalSince(now)
                wakeIntervals.append(min(untilWake, soon > 3_600 ? soon - 3_600 : 60))
            }
            if !confirmed.isEmpty || !manualFailures.isEmpty { wakeIntervals.append(60) }
            guard let earliest = wakeIntervals.min() else { return }
            interval = earliest
        }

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
            // A second credit with the same deadline requires its own manual confirmation.
            guard record.isPending, record.event.sequence == nil,
                  !record.isPinned || now < record.event.expiry,
                  let target = byOwner[record.event.owner] else { return nil }
            if let pending = records.first(where: {
                $0.event.owner == record.event.owner && $0.event.sequence != nil && $0.blocksSibling(at: now)
            }) {
                guard !pending.selectsCreditOnServer, record.event.expiry == pending.event.expiry,
                      !record.isPinned || record.sharesPinnedCredit(with: pending) else { return nil }
            }
            return (record, target)
        }.min {
            let first = wake(for: $0.0, now: now), second = wake(for: $1.0, now: now)
            return first == second ? $0.0.event.expiry < $1.0.event.expiry : first < second
        }
    }

    private func wake(for record: ExpiringResetRecord, now: Date) -> Date {
        guard now < record.event.expiry else {
            let manualCheck = records.lazy.filter {
                $0.event.owner == record.event.owner && $0.event.expiry == record.event.expiry && $0.event.sequence != nil
            }.compactMap { self.pinCheckAt($0, hasTarget: true) }.max()
            return max(record.canReportExpiryAt, manualCheck ?? record.canReportExpiryAt)
        }
        let base = record.nextWake(lead: settings.leadTime)
        let sendDeadline = records.lazy.filter {
            $0.event != record.event && $0.event.owner == record.event.owner && $0.isPending && $0.event.sequence != nil
        }.compactMap(\.sendGraceDeadline).max()
        return min(record.event.expiry, max(base, sendDeadline ?? base))
    }

    private func pinCheckAt(_ record: ExpiringResetRecord, hasTarget: Bool) -> Date? {
        guard record.isPending, let hardEnd = record.pinHardEnd else { return nil }
        if record.selectsCreditOnServer || !hasTarget { return hardEnd }
        return min(hardEnd, max(record.canReportExpiryAt, record.preflightRetryAt ?? record.event.expiry))
    }

    private func settleExpiredPins(_ store: UsageStore, owner: AccountIdentity? = nil) async {
        guard let attempt else { return }
        let targets = Dictionary(store.expiringResetTargets().map { ($0.owner, $0) }, uniquingKeysWith: { first, _ in first })
        for record in records where owner == nil || owner == record.event.owner {
            let target = targets[record.event.owner]
            guard let hardEnd = record.pinHardEnd, let checkAt = pinCheckAt(record, hasTarget: target != nil),
                  !(store.now() < checkAt), records.contains(record) else { continue }

            // A balance-only pin has no credit to look up. Dated pins get a read-only check.
            var result = ExpiringResetResult.expired
            if let target, !record.selectsCreditOnServer {
                let check = CodexResetOperation(event: record.event) { [weak store] inventory, _ in
                    guard store?.isCurrentExpiringResetTarget(target) == true else { return .resolved(.declined) }
                    let pinned = inventory.rows.first { record.matchesPin($0.id) }
                    if pinned?.status == "redeemed" {
                        return .resolved(record.mayHaveRedeemed ? .used : .gone)
                    }
                    if pinned?.status == "expired" || (inventory.isComplete && pinned?.status != "redeeming") {
                        return .resolved(.expired)
                    }
                    return .resolved(.declined)
                }
                result = await attempt(check, target.account)
            }

            let date = store.now()
            let outcome: ExpiringResetRecord.Outcome? = switch result {
            case .used: .used
            case .gone: .gone
            case .expired: .expired
            default: date < hardEnd ? nil : .expired
            }
            let finished = await transact { state -> ExpiringResetRecord? in
                guard let index = state.records.firstIndex(of: record) else { return nil }
                guard let outcome else {
                    state.records[index].preflightRetryAt = hardEnd
                    return nil
                }
                if outcome == .used {
                    let shared = state.records.filter { $0.isPending && $0.idempotencyKey == record.idempotencyKey }
                    state.settleKey(record, now: date)
                    for other in shared where other.event != record.event {
                        _ = state.finish(other.event, outcome: .used, now: date)
                    }
                }
                return state.finish(record.event, outcome: outcome, now: date)
            } ?? nil
            guard let finished, let target else { continue }
            let manual = finished.event.sequence != nil
            if finished.outcome == .used {
                await store.confirmExpiringReset(target: target, eventID: finished.idempotencyKey, manual: manual, notify: !manual)
            } else if manual {
                if owner == nil { store.clearManualResetFeedback(for: target.account.key) }
            } else if finished.outcome == .expired, settings.isEnabled {
                store.notifyExpiringReset(target: target, eventID: finished.idempotencyKey, used: false)
            }
        }
    }

    func advance(_ store: UsageStore) async {
        guard !running, let attempt else { return }
        running = true
        defer { finishRun(store) }
        await edit?.value
        await reload?.value
        guard journalBackoffRemaining == nil else { return }
        await reloadState(store)
        await persistConfirmations(store)
        await settleManualFailures(store)
        await settleExpiredPins(store)
        let date = store.now()
        guard settings.isEnabled, !journalUnavailable,
              let (record, target) = nextEvent(targets: store.expiringResetTargets(), now: date),
              !(date < wake(for: record, now: date))
        else { return }

        let event = record.event
        if !(date < event.expiry) {
            await expire(record, target: target, store: store)
            return
        }

        let revision = consentRevision
        let lead = leadRevision
        activeEvent = event
        let maySend: @MainActor @Sendable () -> Bool = { [weak self, weak store] in
            guard let self, let store, revision == consentRevision, lead == leadRevision, !localConsentBlocked,
                  !disablePending, !journalUnavailable, store.isCurrentExpiringResetTarget(target)
            else { return false }
            return true
        }
        var send: ExpiringResetRecord.SendReceipt?
        let operation = operation(for: record, store: store, maySend: maySend) { send = $0 }
        let result = await attempt(operation, target.account)
        if result == .used {
            await recordUse(event, target: target, send: send, store: store)
            return
        }
        switch result {
        case .used: break
        case .gone:
            let date = store.now()
            await transact { _ = $0.finish(event, outcome: .gone, now: date) }
        case .stopped(let reason):
            let date = store.now()
            let lastSend = send
            if let finished = await transact({ state in
                if let lastSend, !state.records.contains(where: { $0.event == event && $0.idempotencyKey == lastSend.key }) {
                    return nil as ExpiringResetRecord?
                }
                state.recordDefinitiveReply(event, send: lastSend, stop: reason, now: date)
                return state.finish(event, outcome: .stopped, stop: reason, now: date)
            }) ?? nil {
                store.notifyExpiringReset(target: target, eventID: finished.idempotencyKey, used: false, failure: reason.message)
            }
        case .expired:
            await expire(record, target: target, store: store, inventoryConfirmed: true)
        case .declined: break
        case .unconfirmed:
            let lastSend = send
            await transact { $0.recordRetry(event, send: lastSend, unconfirmed: true) }
        case .waitingForEligibleLimit:
            let date = store.now()
            let lastSend = send
            let retryAt = date.addingTimeInterval(5 * 60)
            await transact { $0.recordDefinitiveReply(event, send: lastSend, retryAt: retryAt, now: date) }
        case .retry:
            if let send {
                await transact { $0.recordRetry(event, send: send, unconfirmed: false) }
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

    private struct ManualAuthorization: Sendable {
        let count: Int
        let observedAt: Date
        let selectsCreditOnServer: Bool
    }

    func useReset(_ offer: UsageStore.ManualResetOffer, observedAt: Date, store: UsageStore) async -> ExpiringResetResult {
        guard !running, let attempt else { return .retry(.transient("A reset is already in progress.")) }
        // Undated manual records use the attempt time for journal retention.
        let event = ExpiringResetEvent(owner: offer.target.owner, expiry: offer.expiry ?? store.now())
        running = true
        activeEvent = event
        defer { finishRun(store) }
        await edit?.value
        await reload?.value
        await persistConfirmations(store)
        await settleManualFailures(store)
        await settleExpiredPins(store, owner: event.owner)
        let maySend: @MainActor @Sendable () -> Bool = { [weak store] in
            store?.isCurrentExpiringResetTarget(offer.target) == true
        }
        guard maySend() else { return .declined }
        let date = store.now()
        guard let record = await transact({ $0.prepareManual(event, observedAt: observedAt, now: date) }) ?? nil else {
            return journalUnavailable ? .retry(.transient("Pacemark couldn’t open the reset history.")) : .declined
        }
        let manual = ManualAuthorization(count: offer.count, observedAt: observedAt,
                                         selectsCreditOnServer: record.isPinned ? record.selectsCreditOnServer : offer.expiry == nil)
        var send: ExpiringResetRecord.SendReceipt?
        let operation = operation(for: record, manual: manual, store: store, maySend: maySend) { send = $0 }
        let result = await attempt(operation, offer.target.account)
        guard result == .used else {
            manualFailures[record.event] = (result, send)
            await settleManualFailures(store)
            return result
        }
        await recordUse(record.event, target: offer.target, send: send, store: store)
        if confirmed[record.event] != nil {
            return .retry(.transient("Codex used the reset, but Pacemark couldn’t save it."))
        }
        return .used
    }

    private func finishRun(_ store: UsageStore) {
        activeEvent = nil
        running = false
        if journalUnavailable { backOffJournal() }
        if needsReload { reconcile(store) } else { schedule(store) }
    }

    private func recordUse(
        _ event: ExpiringResetEvent, target: Target, send: ExpiringResetRecord.SendReceipt?, store: UsageStore
    ) async {
        guard let key = send?.key ?? records.first(where: { $0.event == event })?.idempotencyKey else { return }
        confirmed[event] = (target, key)
        await persistConfirmations(store)
    }

    private func settleManualFailures(_ store: UsageStore) async {
        for (event, failure) in manualFailures {
            let date = store.now()
            let settled: Void? = await transact { state in
                guard let record = state.records.first(where: { $0.event == event && $0.isPending }) else { return }
                if let send = failure.send, record.idempotencyKey != send.key { return }
                switch failure.result {
                case .used: break
                case .stopped(let stop):
                    guard failure.send != nil || !record.isPinned else { return }
                    state.recordDefinitiveReply(event, send: failure.send, stop: stop, now: date)
                    _ = state.finish(event, outcome: .stopped, stop: stop, now: date)
                case .waitingForEligibleLimit:
                    state.recordDefinitiveReply(event, send: failure.send, retryAt: date.addingTimeInterval(5 * 60), now: date)
                    _ = state.finish(event, outcome: .stopped, stop: .noEligibleLimit, now: date)
                case .gone: _ = state.finish(event, outcome: .gone, now: date)
                case .declined:
                    if !record.isPinned { _ = state.finish(event, outcome: .gone, now: date) }
                case .expired: _ = state.finish(event, outcome: .expired, now: date)
                case .retry, .unconfirmed:
                    if record.isPinned {
                        if case .unconfirmed = failure.result {
                            state.recordRetry(event, send: failure.send, unconfirmed: true)
                        } else {
                            state.recordRetry(event, send: failure.send, unconfirmed: false)
                        }
                    } else {
                        _ = state.finish(event, outcome: .gone, now: date)
                    }
                }
            }
            guard settled != nil else { return }
            manualFailures.removeValue(forKey: event)
        }
    }

    private func operation(
        for record: ExpiringResetRecord, manual: ManualAuthorization? = nil, store: UsageStore,
        maySend: @escaping @MainActor @Sendable () -> Bool,
        onSend: @escaping @MainActor @Sendable (ExpiringResetRecord.SendReceipt?) -> Void
    ) -> CodexResetOperation {
        CodexResetOperation(event: record.event, selectsCreditOnServer: manual?.selectsCreditOnServer == true) {
            [weak self, weak store] inventory, send in
            guard let self, let store, maySend() else { return .resolved(.declined) }
            let decision = await authorize(record, inventory: inventory, manual: manual, now: store.now, maySend: maySend, send: send)
            if decision == .sent { onSend(records.first { $0.event == record.event }?.sendReceipt) }
            return decision
        }
    }

    private func authorize(
        _ record: ExpiringResetRecord, inventory: CodexResetInventory,
        manual: ManualAuthorization?, now: @escaping @Sendable () -> Date,
        maySend: @escaping @MainActor @Sendable () -> Bool, send: @escaping CodexResetOperation.Send
    ) async -> CodexResetDecision {
        guard let ledger else { return .resolved(.declined) }
        let decision = await transact({ state -> CodexResetDecision in
            guard DispatchQueue.main.sync(execute: { maySend() }) else { return .resolved(.declined) }
            if manual == nil, try ledger.disableMarker.token() != nil { return .resolved(.declined) }
            let date = now()
            let event = record.event
            guard manual != nil || state.settings.isEnabled,
                  let index = state.records.firstIndex(where: { $0.event == event && $0.isPending })
            else { return .resolved(.declined) }
            let current = state.records[index]
            guard current.lastAttempt == record.lastAttempt, current.preflightRetryAt == record.preflightRetryAt,
                  current.eligibilityRetryAt == record.eligibilityRetryAt, current.lastSendReply == record.lastSendReply,
                  current.awaitingReply == record.awaitingReply, current.idempotencyKey == record.idempotencyKey
            else { return .resolved(.declined) }

            let pendingManual = state.pendingManual(for: event.owner, at: date)
            if let pendingManual, pendingManual.event != event {
                if manual != nil { return .resolved(.retry(.transient("A previous reset is still pending. Try again."))) }
                guard !pendingManual.selectsCreditOnServer, pendingManual.event.expiry == event.expiry,
                      !current.isPinned || current.sharesPinnedCredit(with: pendingManual) else { return .resolved(.declined) }
            }
            let sending = state.records.contains {
                $0.event.owner == event.owner && $0.isPending && $0.isSending(at: date)
                    && (manual != nil || $0.event.sequence != nil || $0.event == event)
            }
            guard !sending else { return .resolved(.retry(.transient("A reset is already in progress."))) }

            let used = state.records.filter { $0.event.owner == event.owner && $0.outcome == .used }
            let available = inventory.available.filter { credit in !used.contains { $0.matchesPin(credit.id) } }
            if manual == nil {
                state.observe(available.compactMap { row in
                    guard let expiry = row.expiry, date < expiry else { return nil }
                    return .init(owner: event.owner, expiry: expiry)
                })
            }
            let selectsCreditOnServer = manual?.selectsCreditOnServer == true
            let automaticPin = state.records.first {
                manual != nil && !selectsCreditOnServer && $0.event.sequence == nil && $0.event.owner == event.owner
                    && $0.event.expiry == event.expiry && $0.lastSendReply != .definitive && $0.blocksSibling(at: date)
            }
            let pin = pendingManual ?? automaticPin ?? current
            let pendingKey = pin.isPinned && pin.lastSendReply != .definitive ? pin.idempotencyKey : nil
            let candidates = available.filter { $0.expiry == event.expiry }
            let selected = pin.isPinned
                ? candidates.first(where: { pin.matchesPin($0.id) })
                : candidates.min(by: { $0.id < $1.id })
            func resolvePin(_ result: ExpiringResetResult, outcome: ExpiringResetRecord.Outcome) -> CodexResetDecision {
                if pin.event != event {
                    if result == .used { state.records[index].adoptPin(from: pin) }
                    else { _ = state.finish(pin.event, outcome: outcome, now: date) }
                }
                return .resolved(result)
            }
            if pin.isPinned, !selectsCreditOnServer {
                if used.contains(where: { $0.sharesPinnedCredit(with: pin) }) { return resolvePin(.gone, outcome: .gone) }
                let pinned = inventory.rows.first(where: { pin.matchesPin($0.id) })
                if pinned?.status == "redeemed" {
                    return pin.mayHaveRedeemed ? resolvePin(.used, outcome: .used) : resolvePin(.gone, outcome: .gone)
                }
                if pinned?.status == "redeeming" { return .resolved(.retry(.transient("Codex is still processing the reset"))) }
                if pinned?.status == "expired" || (!(date < event.expiry) && inventory.isComplete) {
                    return resolvePin(.expired, outcome: .expired)
                }
                if pin.mayHaveRedeemed, pinned == nil, inventory.isComplete,
                   let previousCount = pin.availableCountAtSend, inventory.count < previousCount {
                    return resolvePin(.used, outcome: .used)
                }
            }
            // Older journals contain only a digest. A matching row can recover its ID,
            // but replaying without the ID would let Codex select another credit.
            let creditID = selected?.id ?? (pendingKey != nil && !inventory.isComplete ? pin.pinnedCreditID : nil)
            if !selectsCreditOnServer, creditID == nil {
                if inventory.isComplete { return resolvePin(.gone, outcome: .gone) }
                if pin.isPinned { return .resolved(.retry(.transient("Couldn’t confirm the previous reset yet."))) }
                if !inventory.hasCreditDetails { return .resolved(.retry(.transient("Couldn’t read Codex reset details"))) }
                return .resolved(.stopped(.unexpectedReply))
            }
            guard selectsCreditOnServer ? !pin.isPinned || pin.blocksSibling(at: date) : date < event.expiry
            else { return .resolved(.declined) }
            if let manual {
                guard !used.contains(where: { $0.wasUsed(since: manual.observedAt, by: event.owner) }),
                      pendingKey != nil || (inventory.count == manual.count
                          && available.compactMap(\.expiry).filter({ date < $0 }).min() == (selectsCreditOnServer ? nil : event.expiry))
                else { return .resolved(.declined) }
            } else {
                guard !(date < current.nextWake(lead: state.settings.leadTime)) else { return .resolved(.declined) }
            }
            // New earlier credits take priority only if ready. An earlier event in backoff
            // must never block a different credit approaching its own deadline.
            let earlier = state.records.contains { candidate in
                let earlier = candidate.event
                return manual == nil && pendingManual == nil && candidate.isPending && earlier.sequence == nil
                    && earlier.owner == event.owner && date < earlier.expiry
                    && earlier.expiry < event.expiry && !(date < candidate.nextWake(lead: state.settings.leadTime))
                    && available.contains { $0.expiry == earlier.expiry && (!candidate.isPinned || candidate.matchesPin($0.id)) }
            }
            guard !earlier else {
                return .resolved(.declined)
            }
            let requestCreditID = selectsCreditOnServer ? nil : creditID
            let key = pendingKey ?? state.unresolvedKey(for: requestCreditID, owner: event.owner)
                ?? (current.isPinned ? UUID() : current.idempotencyKey)
            let alreadyUnconfirmed = state.records.contains { $0.idempotencyKey == key && $0.mayHaveRedeemed }
            let countAtSend = key == pin.idempotencyKey ? (pin.availableCountAtSend ?? inventory.count) : inventory.count
            state.records[index].reserve(creditID: requestCreditID, count: countAtSend, now: date,
                                         key: key, alreadyUnconfirmed: alreadyUnconfirmed)
            return .reserved(previous: current, creditID: requestCreditID)
        }, afterSave: { state, decision in
            guard case let .reserved(previous, creditID) = decision else { return }
            if DispatchQueue.main.sync(execute: { maySend() }), creditID == nil || now() < record.event.expiry,
               let current = state.records.first(where: { $0.event == record.event }) {
                if manual != nil {
                    decision = send(creditID, current.idempotencyKey)
                } else {
                    decision = (try? ledger.disableMarker.whileEnabled { send(creditID, current.idempotencyKey) })
                        ?? .resolved(.declined)
                }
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
                guard let record = state.records.first(where: { $0.event == event && $0.idempotencyKey == confirmation.key }),
                      record.mayHaveRedeemed else { return nil as ExpiringResetRecord? }
                state.settleKey(record, now: date)
                return state.finish(event, outcome: .used, now: date)
            }) else { return }
            confirmed.removeValue(forKey: event)
            if let receipt {
                await store.confirmExpiringReset(target: confirmation.target, eventID: receipt.idempotencyKey,
                                                manual: event.sequence != nil)
            }
        }
    }

    func activity(owner: AccountIdentity?, fallbackDates: [Date], now: Date) -> ExpiringResetActivity {
        if let owner, activeEvent?.owner == owner { return .using }
        let history = records.filter { $0.event.owner == owner && $0.event.sequence == nil }
        let last = history.filter { !$0.isPending && $0.outcome != .gone }.max {
            ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast)
        }
        let pending = history.filter(\.isPending)
            .min { wake(for: $0, now: now) < wake(for: $1, now: now) }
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

    private var needsJournalRetry: Bool {
        settings.isEnabled || disablePending || !confirmed.isEmpty || !manualFailures.isEmpty
            || records.contains { $0.isPending && $0.isPinned }
    }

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
