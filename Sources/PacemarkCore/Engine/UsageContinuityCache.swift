import Foundation

/// Redaction-safe persistence for last-known subscription windows. This cache stores
/// only display-ready values keyed by provider/account — usage numbers plus the plan
/// label and account email the UI already shows; credentials, raw provider responses,
/// CLI output, paths, and failure details never cross this boundary.
public protocol UsageContinuityCaching: Sendable {
    func load() -> [AccountKey: UsageSnapshot]
    func save(_ snapshot: UsageSnapshot, for key: AccountKey)
    func remove(for key: AccountKey)
    func loadLastObservations() -> [AccountKey: UsageObservation]
    func save(_ snapshot: UsageSnapshot?, observation: UsageObservation?, for key: AccountKey)
}

public extension UsageContinuityCaching {
    func loadLastObservations() -> [AccountKey: UsageObservation] { load().mapValues { UsageObservation($0) } }

    func save(_ snapshot: UsageSnapshot?, observation: UsageObservation?, for key: AccountKey) {
        if let snapshot { save(snapshot, for: key) } else { remove(for: key) }
    }
}

/// The latest accepted observation can outlive the cached usage windows.
public struct UsageObservation: Codable, Equatable, Sendable {
    let account: Date?
    let gemini: Date?
    let claudeGPT: Date?
    let identity: AccountIdentity?
    let antigravitySource: String?

    init(_ snapshot: UsageSnapshot, prior: Self? = nil) {
        let identity = snapshot.identity?.identity
        let source = snapshot.antigravitySource?.recordValue
        let sameIdentity = identity == nil || prior?.identity == nil || identity == prior?.identity
        let sameSource = source == nil || prior?.antigravitySource == nil || source == prior?.antigravitySource
        let prior = sameIdentity && sameSource ? prior : nil
        let dates = snapshot.windows.compactMap { window -> (Date, AntigravityRowLabels.Pool?)? in
            let capture = window.freshness == .live ? snapshot.capturedAt : nil
            guard let date = window.observedAt ?? window.freshness.observedAt ?? capture else { return nil }
            return (date, AntigravityRowLabels.parse(window.kind)?.pool)
        }
        account = snapshot.capturedAt ?? dates.map(\.0).max() ?? prior?.account
        gemini = dates.filter { $0.1 == .gemini }.map(\.0).max() ?? prior?.gemini
        claudeGPT = dates.filter { $0.1 == .other }.map(\.0).max() ?? prior?.claudeGPT
        self.identity = identity ?? prior?.identity
        antigravitySource = source ?? prior?.antigravitySource
    }

    func date(for pool: AgentPool?) -> Date? {
        switch pool {
        case .gemini: gemini
        case .claudeGPT: claudeGPT
        case nil: account
        }
    }
}

/// UserDefaults-backed continuity across app launches. `UsageStore` still owns freshness
/// and expiry decisions; this type only round-trips bounded, non-secret snapshot data.
public struct UsageContinuityCache: UsageContinuityCaching, @unchecked Sendable {
    private static let storageKey = "usageContinuitySnapshots.v2"
    private static let legacyStorageKey = "usageContinuitySnapshots.v1"
    private static let maximumRecords = 64

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> [AccountKey: UsageSnapshot] {
        return Dictionary(
            readableRecords().compactMap { record in
                guard let snapshot = record.snapshot else { return nil }
                return (record.key, snapshot)
            },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    public func save(_ snapshot: UsageSnapshot, for key: AccountKey) {
        save(snapshot, observation: nil, for: key)
    }

    public func loadLastObservations() -> [AccountKey: UsageObservation] {
        Dictionary(readableRecords().compactMap { record in
            guard let observation = record.observation ?? record.snapshot.map({ UsageObservation($0) }),
                  observation.account != nil else { return nil }
            return (record.key, observation)
        }, uniquingKeysWith: { _, latest in latest })
    }

    public func save(_ snapshot: UsageSnapshot?, observation: UsageObservation?, for key: AccountKey) {
        if let snapshot, snapshot.providerID != key.providerID { return }
        guard var stored = writableRecords() else { return }
        stored.removeAll { $0.key == key }
        if snapshot?.windows.isEmpty == false || observation?.account != nil {
            stored.append(StoredSnapshot(key: key, snapshot: snapshot ?? .pending(for: key.providerID),
                                         observation: observation))
        }
        write(Array(stored.suffix(Self.maximumRecords)))
    }

    public func remove(for key: AccountKey) {
        guard let stored = writableRecords() else { return }
        write(stored.filter { $0.key != key })
    }

    private func readableRecords() -> [StoredSnapshot] {
        switch recordState() {
        case .records(let records): return records
        case .legacy(let records):
            let migrated = records.map(StoredSnapshot.init)
            write(migrated)
            return migrated
        case .missing, .blocked: return []
        }
    }

    private func writableRecords() -> [StoredSnapshot]? {
        switch recordState() {
        case .records(let records):
            return records
        case .legacy(let records):
            return records.map(StoredSnapshot.init)
        case .missing:
            return []
        case .blocked:
            return nil
        }
    }

    private func recordState() -> StoredRecordState {
        if let data = defaults.data(forKey: Self.storageKey) {
            guard let header = try? JSONDecoder().decode(StoredEnvelopeHeader.self, from: data),
                  header.schemaVersion == StoredEnvelope.currentSchemaVersion,
                  let envelope = try? JSONDecoder().decode(StoredEnvelope.self, from: data)
            else { return .blocked }
            return .records(envelope.records)
        }
        guard let data = defaults.data(forKey: Self.legacyStorageKey),
              let records = try? JSONDecoder().decode([LegacyStoredSnapshot].self, from: data)
        else {
            return defaults.data(forKey: Self.legacyStorageKey) == nil ? .missing : .blocked
        }
        return .legacy(records)
    }

    private func write(_ records: [StoredSnapshot]) {
        guard let data = try? JSONEncoder().encode(StoredEnvelope(records: records)) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

private enum StoredRecordState {
    case missing
    case blocked
    case records([StoredSnapshot])
    case legacy([LegacyStoredSnapshot])
}

private struct StoredEnvelopeHeader: Decodable {
    let schemaVersion: Int
}

private struct StoredEnvelope: Codable {
    static let currentSchemaVersion = 2

    let schemaVersion: Int
    let records: [StoredSnapshot]

    init(records: [StoredSnapshot]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.records = records
    }
}

struct StoredSnapshot: Codable, Equatable, Sendable {
    let key: AccountKey
    let windows: [StoredWindow]
    let planLabel: String?
    /// Persisted alongside the plan label so a relaunch still names the account before
    /// the first poll lands. Optional, so records written by earlier builds still decode.
    let accountEmail: String?
    /// Same continuity as `planLabel`. Optional, and the envelope stays at schema 2:
    /// a missing key is nil, and a later build's unknown keys are ignored on rollback (KTD2).
    let bankedCreditDetails: BankedCreditDetails?
    let bankedResets: Int?
    let capturedAt: Date?
    let observation: UsageObservation?
    /// Whose reading this is (default-login plan, KTD6): the digest of the account that
    /// produced it, never the upstream id. Optional, same schema: a record written by an
    /// earlier build has none, and an earlier build drops it when it rewrites the record,
    /// which is how the next launch knows another build wrote it.
    let identityDigest: String?
    let identityDigestVersion: Int?
    let identityStrength: AccountIdentity.Strength?
    /// KTD7 (OpenCode plan): the no-Go status, so a relaunch keeps the "No Go plan" row
    /// rather than a bare unavailable meter. Optional, same schema: an earlier build has no
    /// key and drops it on rewrite. Stored as the raw string and mapped leniently, so a value
    /// a later build adds reads as nil here instead of failing the whole record on rollback.
    let planStatus: String?
    let antigravitySource: String?

    init(key: AccountKey, snapshot: UsageSnapshot, observation: UsageObservation? = nil) {
        self.key = key
        self.windows = snapshot.windows.map(StoredWindow.init)
        self.planLabel = snapshot.planLabel
        self.accountEmail = snapshot.accountEmail
        self.bankedCreditDetails = snapshot.bankedCreditDetails
        self.bankedResets = snapshot.bankedResets
        self.capturedAt = snapshot.capturedAt
        self.observation = observation
        let identity = snapshot.identity?.identity
        self.identityDigest = identity?.digest
        self.identityDigestVersion = identity?.digestVersion
        self.identityStrength = identity?.strength
        self.planStatus = snapshot.planStatus?.rawValue
        self.antigravitySource = snapshot.antigravitySource?.recordValue
    }

    private var identity: AccountIdentityOutcome? {
        guard let identityDigest, let identityDigestVersion, let identityStrength else { return nil }
        return .known(AccountIdentity(
            providerID: key.providerID,
            strength: identityStrength,
            digest: identityDigest,
            digestVersion: identityDigestVersion
        ))
    }

    fileprivate init(_ legacy: LegacyStoredSnapshot) {
        self.key = legacy.key
        self.windows = legacy.windows.map {
            StoredWindow($0, providerID: legacy.key.providerID, capturedAt: legacy.capturedAt)
        }
        self.planLabel = legacy.planLabel
        self.accountEmail = legacy.accountEmail
        self.bankedCreditDetails = nil
        self.bankedResets = nil
        self.capturedAt = legacy.capturedAt
        self.observation = nil
        self.identityDigest = nil
        self.identityDigestVersion = nil
        self.identityStrength = nil
        self.planStatus = nil
        self.antigravitySource = nil
    }

    var snapshot: UsageSnapshot? {
        let restoredWindows = windows.compactMap(\.usageWindow)
        guard !restoredWindows.isEmpty, restoredWindows.count == windows.count else { return nil }
        return UsageSnapshot(
            providerID: key.providerID,
            windows: restoredWindows,
            planLabel: planLabel,
            accountEmail: accountEmail,
            bankedResets: bankedResets,
            bankedCreditDetails: bankedCreditDetails,
            capturedAt: capturedAt,
            freshness: .stale(.transient("Last known usage, refreshing")),
            identity: identity,
            planStatus: planStatus.flatMap(UsageSnapshot.PlanStatus.init(rawValue:)),
            antigravitySource: antigravitySource.flatMap(AntigravitySignInTarget.init(recordValue:))
        )
    }
}

enum StoredWindowKind: String, Codable, Sendable {
    case fiveHour
    case weekly
    case billingPeriod
    case other
}

struct StoredWindow: Codable, Equatable, Sendable {
    private let kind: StoredWindowKind
    let otherLabel: String?
    let billingPeriodDuration: TimeInterval?
    let utilization: Double
    let declaredDuration: TimeInterval?
    let reset: StoredResetEvidence
    let resetLabel: String?
    let resetTimeZoneIdentifier: String?
    let observedAt: Date?
    let staleObservedAt: Date?
    let unavailableSince: Date?

    init(_ window: UsageWindow) {
        switch window.kind {
        case .fiveHour:
            self.kind = .fiveHour
            self.otherLabel = nil
            self.billingPeriodDuration = nil
        case .weekly:
            self.kind = .weekly
            self.otherLabel = nil
            self.billingPeriodDuration = nil
        case .billingPeriod(let label, let duration):
            self.kind = .billingPeriod
            self.otherLabel = label
            self.billingPeriodDuration = duration
        case .other(let label):
            self.kind = .other
            self.otherLabel = label
            self.billingPeriodDuration = nil
        }
        self.utilization = window.utilization
        self.declaredDuration = window.declaredDuration
        self.reset = StoredResetEvidence(window.resetSchedule)
        self.resetLabel = window.resetLabel
        self.resetTimeZoneIdentifier = window.resetTimeZoneIdentifier
        self.observedAt = window.observedAt ?? window.freshness.observedAt
        switch window.freshness {
        case .live:
            self.staleObservedAt = nil
            self.unavailableSince = nil
        case .stale(let observedAt):
            self.staleObservedAt = observedAt
            self.unavailableSince = nil
        case .unavailable(let since):
            self.staleObservedAt = nil
            self.unavailableSince = since
        }
    }

    fileprivate init(_ legacy: LegacyStoredWindow, providerID: ProviderID, capturedAt: Date?) {
        self.kind = legacy.kind
        self.otherLabel = legacy.otherLabel
        self.billingPeriodDuration = legacy.billingPeriodDuration
        self.utilization = legacy.utilization
        self.declaredDuration = nil
        self.reset = StoredResetEvidence(
            LegacyResetClassifier.schedule(
                providerID: providerID,
                resetsAt: legacy.resetsAt,
                capturedAt: capturedAt
            )
        )
        self.resetLabel = legacy.resetLabel
        self.resetTimeZoneIdentifier = nil
        self.observedAt = legacy.staleObservedAt
        self.staleObservedAt = legacy.unavailableSince == nil
            ? (legacy.staleObservedAt ?? capturedAt)
            : nil
        self.unavailableSince = legacy.unavailableSince
    }

    var usageWindow: UsageWindow? {
        guard utilization.isFinite else { return nil }
        let restoredKind: WindowKind
        switch kind {
        case .fiveHour:
            restoredKind = .fiveHour
        case .weekly:
            restoredKind = .weekly
        case .billingPeriod:
            guard let otherLabel, !otherLabel.isEmpty,
                  let billingPeriodDuration,
                  billingPeriodDuration.isFinite,
                  billingPeriodDuration > 0
            else { return nil }
            restoredKind = .billingPeriod(label: otherLabel, duration: billingPeriodDuration)
        case .other:
            guard let otherLabel, !otherLabel.isEmpty else { return nil }
            restoredKind = .other(otherLabel)
        }
        guard let resetSchedule = reset.schedule else { return nil }
        return UsageWindow(
            kind: restoredKind,
            utilization: utilization,
            resetSchedule: resetSchedule,
            resetLabel: resetLabel,
            resetTimeZoneIdentifier: resetTimeZoneIdentifier,
            freshness: unavailableSince.map(UsageWindowFreshness.unavailable(since:))
                ?? staleObservedAt.map(UsageWindowFreshness.stale(observedAt:))
                ?? .live,
            observedAt: observedAt,
            declaredDuration: declaredDuration
        )
    }
}

struct StoredResetEvidence: Codable, Equatable, Sendable {
    private enum Kind: String, Codable {
        case scheduled
        case unresolved
    }

    private let kind: Kind
    private let deadline: Date?
    private let reason: String?

    init(_ schedule: ResetSchedule) {
        switch schedule {
        case .scheduled(let deadline):
            self.kind = .scheduled
            self.deadline = deadline
            self.reason = nil
        case .unresolved(let reason):
            self.kind = .unresolved
            self.deadline = nil
            self.reason = reason.rawValue
        }
    }

    var schedule: ResetSchedule? {
        switch kind {
        case .scheduled:
            guard let deadline, reason == nil else { return nil }
            return .scheduled(deadline)
        case .unresolved:
            guard deadline == nil,
                  let reason,
                  let decodedReason = ResetUnresolvedReason(rawValue: reason)
            else { return nil }
            return .unresolved(decodedReason)
        }
    }
}

private struct LegacyStoredSnapshot: Codable {
    let key: AccountKey
    let windows: [LegacyStoredWindow]
    let planLabel: String?
    let accountEmail: String?
    let capturedAt: Date?
}

private struct LegacyStoredWindow: Codable {
    let kind: StoredWindowKind
    let otherLabel: String?
    let billingPeriodDuration: TimeInterval?
    let utilization: Double
    let resetsAt: Date
    let resetLabel: String?
    let staleObservedAt: Date?
    let unavailableSince: Date?
}

/// Pure freshness and expiry policy shared by launch restoration and live merges.
/// Keeping the state machine here prevents provider-specific continuity rules from
/// spreading through the observable store.
enum UsageContinuityPolicy {
    static func restoredSnapshot(
        _ cached: UsageSnapshot?,
        for providerID: ProviderID,
        at restorationDate: Date
    ) -> UsageSnapshot {
        guard let cached, cached.providerID == providerID else {
            return .pending(for: providerID)
        }
        let windows = cached.windows.compactMap {
            restoredWindow(
                $0,
                providerID: providerID,
                capturedAt: cached.capturedAt,
                at: restorationDate
            )
        }
        guard !windows.isEmpty else { return .pending(for: providerID) }
        return UsageSnapshot(
            providerID: providerID,
            windows: windows,
            planLabel: cached.planLabel,
            accountEmail: cached.accountEmail,
            bankedResets: cached.bankedResets,
            bankedCreditDetails: cached.bankedCreditDetails,
            capturedAt: cached.capturedAt,
            freshness: .stale(.transient("Last known usage, refreshing")),
            identity: cached.identity,
            planStatus: cached.planStatus,
            antigravitySource: cached.antigravitySource
        )
    }

    /// KTD10 (default-login plan): how a remembered account's last reading ages while
    /// nothing reads it. Before its reset a window is last-known with its original
    /// observation time; from its reset on it is `.unavailable(since: reset)`, which
    /// already hides the number on every surface. A window with no scheduled reset fails
    /// closed after the ordinary fallback lifetime. Unlike the ordinary mode, no window is
    /// ever dropped and the snapshot never returns as pending: the row stays until the
    /// user removes it (R9).
    static func rememberedSnapshot(_ stored: UsageSnapshot, at date: Date) -> UsageSnapshot {
        let windows = stored.windows.filter {
            !(stored.providerID == .claude && ClaudeUsageParser.isMisreadAllModelsRow($0.kind))
        }.map { window -> UsageWindow in
            if case .unavailable = window.freshness { return window }
            guard let observedAt = window.observedAt ?? window.freshness.observedAt ?? stored.capturedAt else {
                return window.withFreshness(.unavailable(since: date))
            }
            let expiredAt = continuityExpiryDate(
                for: window,
                providerID: stored.providerID,
                capturedAt: observedAt
            )
            return expiredAt > date
                ? window.withFreshness(.stale(observedAt: observedAt))
                : window.withFreshness(.unavailable(since: expiredAt), observedAt: observedAt)
        }
        return stored.replacingWindows(windows, freshness: .stale(rememberedReason))
    }

    static let rememberedReason = FailureReason.transient("Last known usage")

    static func mergedSnapshot(
        _ fresh: UsageSnapshot,
        with prior: UsageSnapshot?,
        at mergeDate: Date
    ) -> UsageSnapshot {
        if case .stale(let reason) = fresh.freshness,
           fresh.windows.isEmpty,
           let prior,
           !prior.windows.isEmpty {
            return snapshotByRetainingValidWindows(prior, reason: reason, at: mergeDate)
        }
        if fresh.providerID == .codex, fresh.freshness == .live, (fresh.bankedResets ?? 0) > 0,
           fresh.bankedCreditDetails == nil, let prior, let details = prior.bankedCreditDetails,
           let identity = fresh.identity?.identity, prior.identity?.identity == identity,
           mergeDate.timeIntervalSince(details.observedAt) < 86400 {
            var retained = fresh
            retained.bankedCreditDetails = details
            return retained
        }
        guard fresh.providerID == .claude,
              fresh.freshness == .live,
              let prior
        else {
            return fresh
        }
        return preservingClaudeWeeklySubLimits(in: fresh, from: prior)
    }

    private static func snapshotByRetainingValidWindows(
        _ prior: UsageSnapshot,
        reason: FailureReason,
        at mergeDate: Date
    ) -> UsageSnapshot {
        let windows = prior.windows.compactMap { window in
            restoredWindow(
                window,
                providerID: prior.providerID,
                capturedAt: prior.capturedAt,
                at: mergeDate
            )
        }
        return UsageSnapshot(
            providerID: prior.providerID,
            windows: windows,
            planLabel: prior.planLabel,
            accountEmail: prior.accountEmail,
            bankedResets: prior.bankedResets,
            bankedCreditDetails: prior.bankedCreditDetails,
            capturedAt: prior.capturedAt,
            freshness: .stale(reason),
            identity: prior.identity,
            // KTD7: a failed poll says nothing about the plan, so the no-Go row survives it.
            planStatus: prior.planStatus,
            antigravitySource: prior.antigravitySource
        )
    }

    private static func continuityExpiryDate(
        for window: UsageWindow,
        providerID: ProviderID,
        capturedAt: Date
    ) -> Date {
        switch window.resetSchedule {
        case .scheduled(let deadline):
            // An unused pool's reset doesn't end its reading: a full pool is still full after
            // it, and the meter names no deadline for it (`PaceEligibility.effectiveDeadline`).
            // It keeps the bounded lifetime a reading without a deadline gets.
            if PaceEligibility.isUnusedPool(window, now: deadline) {
                return capturedAt.addingTimeInterval(ResetSchedulePolicy.fallbackLifetime(for: window.kind))
            }
            return deadline
        case .unresolved:
            // Copilot's allowance resets at the start of each UTC month even when no reading
            // said so. The generic 30-day lifetime would keep last month's number on screen
            // for most of this one after a failed poll.
            if providerID == .copilot {
                return CopilotLedgerCalculator.utcMonth(containing: capturedAt).upperBound
            }
            return capturedAt.addingTimeInterval(ResetSchedulePolicy.fallbackLifetime(for: window.kind))
        }
    }

    private static func restoredWindow(
        _ window: UsageWindow,
        providerID: ProviderID,
        capturedAt: Date?,
        at restorationDate: Date
    ) -> UsageWindow? {
        if providerID == .claude, ClaudeUsageParser.isMisreadAllModelsRow(window.kind) { return nil }
        if case .unavailable(let since) = window.freshness {
            return restorationDate.timeIntervalSince(since) < ResetSchedulePolicy.fallbackLifetime(for: window.kind)
                ? window
                : nil
        }

        guard let observedAt = window.observedAt ?? window.freshness.observedAt ?? capturedAt else {
            return nil
        }
        let expiredAt = continuityExpiryDate(
            for: window,
            providerID: providerID,
            capturedAt: observedAt
        )
        if expiredAt > restorationDate {
            return window.withFreshness(.stale(observedAt: observedAt))
        }
        guard (isClaudeWeeklySubLimit(window, providerID: providerID) || window.kind.isBillingPeriod),
              restorationDate.timeIntervalSince(expiredAt) < ResetSchedulePolicy.fallbackLifetime(for: window.kind)
        else {
            return nil
        }
        return window.withFreshness(.unavailable(since: expiredAt), observedAt: observedAt)
    }

    /// Claude's primary limits remain fresh while a separately rate-limited model
    /// breakdown is retained as last-known. Once invalid, the old percentage is hidden
    /// behind an unavailable row for one bounded lifetime before the row disappears.
    private static func preservingClaudeWeeklySubLimits(
        in fresh: UsageSnapshot,
        from prior: UsageSnapshot
    ) -> UsageSnapshot {
        guard fresh.windows.contains(where: { $0.kind == .weekly }),
              let capturedAt = fresh.capturedAt,
              retainsAcrossReadings(fresh: fresh, prior: prior)
        else {
            return fresh
        }
        let freshKinds = Set(fresh.windows.map(\.kind))
        let retained = prior.windows.compactMap { window -> UsageWindow? in
            guard isClaudeWeeklySubLimit(window, providerID: fresh.providerID),
                  !freshKinds.contains(window.kind)
            else {
                return nil
            }
            if case .unavailable(let since) = window.freshness {
                return capturedAt.timeIntervalSince(since) < ResetSchedulePolicy.fallbackLifetime(for: window.kind)
                    ? window
                    : nil
            }
            guard let observedAt = window.observedAt ?? window.freshness.observedAt ?? prior.capturedAt else {
                return nil
            }
            let expiredAt = continuityExpiryDate(
                for: window,
                providerID: fresh.providerID,
                capturedAt: observedAt
            )
            if expiredAt > capturedAt {
                return window.withFreshness(.stale(observedAt: observedAt))
            }
            return capturedAt.timeIntervalSince(expiredAt) < ResetSchedulePolicy.fallbackLifetime(for: window.kind)
                ? window.withFreshness(.unavailable(since: expiredAt), observedAt: observedAt)
                : nil
        }
        guard !retained.isEmpty else { return fresh }
        return UsageSnapshot(
            providerID: fresh.providerID,
            windows: fresh.windows + retained,
            planLabel: fresh.planLabel,
            accountEmail: fresh.accountEmail,
            bankedResets: fresh.bankedResets,
            bankedCreditDetails: fresh.bankedCreditDetails,
            capturedAt: fresh.capturedAt,
            freshness: .live,
            identity: fresh.identity,
            planStatus: fresh.planStatus
        )
    }

    /// A missing row is only retained from a reading of the same account. A provider that
    /// reports no identity keeps the earlier behavior. Once the fresh reading carries one,
    /// the prior must name the same account: a prior with no identity, an older build's
    /// record included, retains nothing (`BUGS.md`, the model row kept across a login
    /// switch).
    private static func retainsAcrossReadings(fresh: UsageSnapshot, prior: UsageSnapshot) -> Bool {
        guard let outcome = fresh.identity else { return true }
        guard let identity = outcome.identity else { return false }
        return prior.identity?.identity == identity
    }

    private static func isClaudeWeeklySubLimit(
        _ window: UsageWindow,
        providerID: ProviderID
    ) -> Bool {
        guard providerID == .claude,
              case .other(let label) = window.kind,
              !ClaudeUsageParser.isMisreadAllModelsRow(window.kind)
        else {
            return false
        }
        return label.localizedCaseInsensitiveContains("weekly")
    }

}

private extension WindowKind {
    var isBillingPeriod: Bool {
        if case .billingPeriod = self { return true }
        return false
    }
}
