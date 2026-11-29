import Foundation

// P3/P4 package 2: the pace coach's decision state (§0.2, R2). Observation lives in the usage
// history; everything the coach decides lives here: each limit's tier machine, what is owed,
// what was delivered, mutes, and the global daily caps. Written only by the main-actor
// coordinator; deliveries and caps only after the poster accepts (KTD6, R2).
//
// Keyed by history owner and window id, never by `AccountKey`: the owner token already parks
// and restores with its login across default-login changes (R1), so the coach's state follows
// the account with no extra parking, and a delivery accepted after the row changed login lands
// on the original owner. Global daily caps are never parked (R1).

/// One limit as the coach addresses it: the engine row that read it, the owner its reading
/// was recorded under and the window.
public struct PaceLimitRef: Hashable, Sendable {
    public let slot: AccountKey
    public let owner: HistoryOwner
    public let windowID: String

    public init(slot: AccountKey, owner: HistoryOwner, windowID: String) {
        self.slot = slot
        self.owner = owner
        self.windowID = windowID
    }

    public var seriesKey: HistorySeriesKey { HistorySeriesKey(owner: owner, windowID: windowID) }
}

/// A moment the coach has evidence for but has not delivered yet (R2). Warnings stay owed
/// while their evidence lasts; praise also expires 6 hours after its confirming reading.
public struct PaceCoachOwed: Sendable, Equatable {
    public let moment: PaceCoachMoment
    /// The stint the moment belongs to (W1, P2), nil for a per-cycle moment (W3).
    public let stintStartedAt: Date?
    /// The reading that confirmed it.
    public let evidenceAt: Date
    /// P2: the side the red stint was on, for its copy ("slowed" or "caught up").
    public let direction: MenuBarPace.Direction?

    public init(moment: PaceCoachMoment, stintStartedAt: Date?, evidenceAt: Date, direction: MenuBarPace.Direction? = nil) {
        self.moment = moment
        self.stintStartedAt = stintStartedAt
        self.evidenceAt = evidenceAt
        self.direction = direction
    }
}

/// Mute until reset (§3.9): the limit stays quiet until its cycle ends with refill evidence
/// (R3), or until a later cycle is observed after the muted deadline has passed.
public struct PaceCoachMute: Sendable, Equatable {
    public let cycleIndex: Int
    public let deadline: Date?
    public let mutedAt: Date
}

/// One limit's decision state.
public struct PaceCoachLimitRecord: Sendable, Equatable {
    public let key: HistorySeriesKey
    public var tier: PaceTierState?
    /// Counts the cycles this record has seen; a member and an action payload carry it, so a
    /// late flush or click from an earlier cycle is refused.
    public var cycleIndex: Int
    public var cycleDeadline: Date?
    public var duration: TimeInterval
    /// W1 deliveries accepted in this cycle (cooldown D/7, at most 2 per cycle).
    public var veryFastDeliveries: [Date]
    /// W3 accepted in this cycle.
    public var outOfQuotaDelivered: Bool
    /// Stints whose W1 or P2 was already accepted (once per red stint).
    public var deliveredInStint: [PaceCoachMoment: Date]
    public var owed: [PaceCoachOwed]
    public var mute: PaceCoachMute?
    public var lastEvaluatedAt: Date

    public init(key: HistorySeriesKey, duration: TimeInterval, now: Date) {
        self.key = key
        tier = nil
        cycleIndex = 0
        cycleDeadline = nil
        self.duration = duration
        veryFastDeliveries = []
        outOfQuotaDelivered = false
        deliveredInStint = [:]
        owed = []
        mute = nil
        lastEvaluatedAt = now
    }

    public var isMuted: Bool { mute.map { $0.cycleIndex == cycleIndex } ?? false }

    public func owes(_ moment: PaceCoachMoment, stint: Date?) -> Bool {
        owed.contains { $0.moment == moment && $0.stintStartedAt == stint }
    }
}

/// The global daily caps (§3.5): accepted banners per category since local midnight.
public struct PaceCoachCaps: Sendable, Equatable {
    public var day: String
    public var counts: [PaceCoachCategory: Int]

    public static func dayKey(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func count(_ category: PaceCoachCategory, day: String) -> Int {
        self.day == day ? counts[category, default: 0] : 0
    }
}

/// Where the ledger keeps its bytes. UserDefaults in the app, memory in tests and harnesses.
public protocol PaceCoachLedgerStoring: AnyObject, Sendable {
    func read() -> Data?
    func write(_ data: Data)
}

public final class InMemoryPaceCoachLedgerStorage: PaceCoachLedgerStoring, @unchecked Sendable { // guarded by `lock`
    private let lock = NSLock()
    private var data: Data?
    public init() {}
    public func read() -> Data? { lock.withLock { data } }
    public func write(_ data: Data) { lock.withLock { self.data = data } }
}

public final class DefaultsPaceCoachLedgerStorage: PaceCoachLedgerStoring, @unchecked Sendable { // UserDefaults is thread-safe
    public static let key = "paceCoach.v1"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }
    public func read() -> Data? { defaults.data(forKey: Self.key) }
    public func write(_ data: Data) { defaults.set(data, forKey: Self.key) }
}

/// The persisted decision state. Main actor: only the coordinator and the store touch it.
@MainActor
public final class PaceCoachLedger {
    /// Same bound as the history's series limit (140 accounts × 6 windows).
    public static let maximumRecords = HistoryLimits.maximumSeries
    /// A record not evaluated for two window lengths (at least two days) says nothing current.
    public static let minimumRetention: TimeInterval = 2 * 86_400

    public private(set) var records: [HistorySeriesKey: PaceCoachLimitRecord]
    public private(set) var caps: PaceCoachCaps
    private let storage: any PaceCoachLedgerStoring

    public init(storage: any PaceCoachLedgerStoring = InMemoryPaceCoachLedgerStorage()) {
        self.storage = storage
        let decoded = storage.read().flatMap { try? JSONDecoder().decode(StoredLedger.self, from: $0) }
        records = Dictionary(
            (decoded?.records ?? []).compactMap(\.record).map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        caps = decoded?.caps.value ?? PaceCoachCaps(day: "", counts: [:])
    }

    public func record(for key: HistorySeriesKey) -> PaceCoachLimitRecord? { records[key] }

    /// Replaces one record. Tier advances happen on every live reading, so this writes often;
    /// the payload is small (one entry per limit).
    public func update(_ record: PaceCoachLimitRecord) {
        guard records[record.key] != record else { return }
        records[record.key] = record
        save()
    }

    /// Applies `change` to an existing record only: a delivery accepted after the owner was
    /// purged must not recreate it (KTD6).
    @discardableResult
    public func modify(_ key: HistorySeriesKey, _ change: (inout PaceCoachLimitRecord) -> Void) -> Bool {
        guard var record = records[key] else { return false }
        change(&record)
        update(record)
        return true
    }

    public func noteAccepted(_ category: PaceCoachCategory, at date: Date, calendar: Calendar) {
        let day = PaceCoachCaps.dayKey(for: date, calendar: calendar)
        if caps.day != day { caps = PaceCoachCaps(day: day, counts: [:]) }
        caps.counts[category, default: 0] += 1
        save()
    }

    public func acceptedToday(_ category: PaceCoachCategory, now: Date, calendar: Calendar) -> Int {
        caps.count(category, day: PaceCoachCaps.dayKey(for: now, calendar: calendar))
    }

    /// Account removal, Forget-adjacent purges and the launch repair: records of owners
    /// nothing references any more go with their history.
    public func retain(owners: Set<HistoryOwner>) {
        let kept = records.filter { owners.contains($0.key.owner) }
        guard kept.count != records.count else { return }
        records = kept
        save()
    }

    public func purge(owner: HistoryOwner) {
        retain(owners: Set(records.keys.map(\.owner)).subtracting([owner]))
    }

    /// Drops records nobody has evaluated for two window lengths and enforces the bound.
    public func prune(now: Date) {
        var kept = records.filter { _, record in
            !(now.timeIntervalSince(record.lastEvaluatedAt) > max(Self.minimumRetention, 2 * record.duration))
        }
        if kept.count > Self.maximumRecords {
            let oldest = kept.values.sorted { $0.lastEvaluatedAt < $1.lastEvaluatedAt }
                .prefix(kept.count - Self.maximumRecords).map(\.key)
            for key in oldest { kept.removeValue(forKey: key) }
        }
        guard kept.count != records.count else { return }
        records = kept
        save()
    }

    private func save() {
        let stored = StoredLedger(records: records.values.sorted { ($0.key.owner.raw, $0.key.windowID) < ($1.key.owner.raw, $1.key.windowID) }
            .map(StoredRecord.init), caps: StoredCaps(caps))
        guard let data = try? JSONEncoder().encode(stored) else { return }
        storage.write(data)
    }
}

// MARK: - Stored format (`paceCoach.v1`)
//
// Plain Codable mirrors, so the decision types stay free of persistence concerns and an older
// or damaged entry is dropped instead of failing the whole ledger.

private struct StoredLedger: Codable {
    var version = 1
    var records: [StoredRecord]
    var caps: StoredCaps
}

private struct StoredCaps: Codable {
    var day: String
    var warnings: Int
    var praise: Int

    init(_ caps: PaceCoachCaps) {
        day = caps.day
        warnings = caps.counts[.warning, default: 0]
        praise = caps.counts[.praise, default: 0]
    }

    var value: PaceCoachCaps {
        PaceCoachCaps(day: day, counts: [.warning: warnings, .praise: praise].filter { $0.value > 0 })
    }
}

private struct StoredTier: Codable {
    var rank: Int
    var fast: Bool

    init(_ tier: PaceCoachTier) {
        rank = tier.rank
        fast = tier.direction == .fast
    }

    var value: PaceCoachTier? {
        switch rank {
        case 0: .green
        case 1: .yellow(fast ? .fast : .slow)
        case 2: .red(fast ? .fast : .slow)
        default: nil
        }
    }
}

private struct StoredTierState: Codable {
    struct Candidate: Codable {
        var tier: StoredTier
        var since: Date
        var lastObservedAt: Date
        var observations: Int
    }

    struct Stint: Codable {
        var fast: Bool
        var startedAt: Date
        var peakDeviationTenths: Int
        var reachedRed: Bool
        var openedGates: [String]
        var isBaseline: Bool
    }

    var green: Int
    var yellow: Int
    var confirmed: StoredTier
    var candidate: Candidate?
    var stint: Stint?
    var lastObservedAt: Date
    var exhaustionObserved: Bool

    init(_ state: PaceTierState) {
        green = state.tolerance.greenLimit
        yellow = state.tolerance.yellowLimit
        confirmed = StoredTier(state.confirmed)
        candidate = state.candidate.map {
            Candidate(tier: StoredTier($0.tier), since: $0.since, lastObservedAt: $0.lastObservedAt, observations: $0.observations)
        }
        stint = state.stint.map {
            Stint(fast: $0.direction == .fast, startedAt: $0.startedAt, peakDeviationTenths: $0.peakDeviationTenths,
                  reachedRed: $0.reachedRed, openedGates: $0.openedGates.map(\.rawValue).sorted(), isBaseline: $0.isBaseline)
        }
        lastObservedAt = state.lastObservedAt
        exhaustionObserved = state.exhaustionObserved
    }

    var value: PaceTierState? {
        guard let confirmed = confirmed.value else { return nil }
        var candidateValue: PaceTierState.Candidate?
        if let candidate {
            guard let tier = candidate.tier.value else { return nil }
            candidateValue = PaceTierState.Candidate(tier: tier, since: candidate.since,
                                                     lastObservedAt: candidate.lastObservedAt, observations: candidate.observations)
        }
        return PaceTierState(
            tolerance: PaceTolerance(greenLimit: green, yellowLimit: yellow),
            confirmed: confirmed,
            candidate: candidateValue,
            stint: stint.map {
                PaceTierState.Stint(direction: $0.fast ? .fast : .slow, startedAt: $0.startedAt,
                                    peakDeviationTenths: $0.peakDeviationTenths, reachedRed: $0.reachedRed,
                                    openedGates: Set($0.openedGates.compactMap(PaceCoachMoment.init(rawValue:))),
                                    isBaseline: $0.isBaseline)
            },
            lastObservedAt: lastObservedAt,
            exhaustionObserved: exhaustionObserved
        )
    }
}

private struct StoredRecord: Codable {
    struct Owed: Codable {
        var moment: String
        var stintStartedAt: Date?
        var evidenceAt: Date
        var fast: Bool?
    }

    struct Mute: Codable {
        var cycleIndex: Int
        var deadline: Date?
        var mutedAt: Date
    }

    struct StintDelivery: Codable {
        var moment: String
        var stintStartedAt: Date
    }

    var owner: HistoryOwner
    var windowID: String
    var tier: StoredTierState?
    var cycleIndex: Int
    var cycleDeadline: Date?
    var duration: TimeInterval
    var veryFastDeliveries: [Date]
    var outOfQuotaDelivered: Bool
    var deliveredInStint: [StintDelivery]
    var owed: [Owed]
    var mute: Mute?
    var lastEvaluatedAt: Date

    init(_ record: PaceCoachLimitRecord) {
        owner = record.key.owner
        windowID = record.key.windowID
        tier = record.tier.map(StoredTierState.init)
        cycleIndex = record.cycleIndex
        cycleDeadline = record.cycleDeadline
        duration = record.duration
        veryFastDeliveries = record.veryFastDeliveries
        outOfQuotaDelivered = record.outOfQuotaDelivered
        deliveredInStint = record.deliveredInStint
            .map { StintDelivery(moment: $0.key.rawValue, stintStartedAt: $0.value) }
            .sorted { $0.moment < $1.moment }
        owed = record.owed.map {
            Owed(moment: $0.moment.rawValue, stintStartedAt: $0.stintStartedAt, evidenceAt: $0.evidenceAt,
                 fast: $0.direction.map { $0 == .fast })
        }
        mute = record.mute.map { Mute(cycleIndex: $0.cycleIndex, deadline: $0.deadline, mutedAt: $0.mutedAt) }
        lastEvaluatedAt = record.lastEvaluatedAt
    }

    var record: PaceCoachLimitRecord? {
        guard duration.isFinite, duration > 0 else { return nil }
        var record = PaceCoachLimitRecord(key: HistorySeriesKey(owner: owner, windowID: windowID), duration: duration,
                                          now: lastEvaluatedAt)
        record.tier = tier?.value
        record.cycleIndex = cycleIndex
        record.cycleDeadline = cycleDeadline
        record.veryFastDeliveries = veryFastDeliveries
        record.outOfQuotaDelivered = outOfQuotaDelivered
        record.deliveredInStint = Dictionary(
            deliveredInStint.compactMap { entry in PaceCoachMoment(rawValue: entry.moment).map { ($0, entry.stintStartedAt) } },
            uniquingKeysWith: { first, _ in first }
        )
        record.owed = owed.compactMap { entry in
            PaceCoachMoment(rawValue: entry.moment).map {
                PaceCoachOwed(moment: $0, stintStartedAt: entry.stintStartedAt, evidenceAt: entry.evidenceAt,
                              direction: entry.fast.map { $0 ? .fast : .slow })
            }
        }
        record.mute = mute.map { PaceCoachMute(cycleIndex: $0.cycleIndex, deadline: $0.deadline, mutedAt: $0.mutedAt) }
        return record
    }
}
