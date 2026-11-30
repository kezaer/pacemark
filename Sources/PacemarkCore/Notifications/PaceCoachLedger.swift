import Foundation

// P3/P4 package 2: the pace coach's decision state (§0.2, R2). Observation lives in the usage
// history; everything the coach decides lives here: each limit's tier machine, what is owed,
// what was delivered, mutes, the global daily caps and which accepted banner carried which
// moments. Written only by the main-actor coordinator; deliveries and caps only after the
// poster accepts (KTD6, R2), in one persisted update.
//
// Keyed by history owner and window id, never by `AccountKey`: the owner token already parks
// and restores with its login across default-login changes (R1), so the coach's state follows
// the account with no extra parking, and a delivery accepted after the row changed login lands
// on the original owner. Global daily caps are never parked (R1).
//
// Fix round 1 (N1): the stored format is forward-compatible before `paceCoach.v1` ships. Caps
// and per-cycle deliveries are tables keyed by raw values, so later categories and moments add
// rows rather than fields; the envelope's version is checked and an unknown one is never
// overwritten; records decode one by one, so a record this build cannot read is skipped
// instead of wiping the ledger.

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

/// Mute until reset (§3.9): the limit stays quiet until a new cycle begins with refill evidence
/// (R3, fix round 1 M2). A correction or a skipped cycle carries the mute forward.
public struct PaceCoachMute: Sendable, Equatable {
    public let cycleIndex: Int
    public let deadline: Date?
    public let mutedAt: Date
}

/// What the previous cycle ended with (N3), for package 3's P4 and F1.
public struct PaceCoachCycleEnd: Sendable, Equatable {
    public let start: HistoryCycleStart
    public let lastTier: PaceCoachTier
    public let exhaustionObserved: Bool
}

/// One limit's decision state.
public struct PaceCoachLimitRecord: Sendable, Equatable {
    public let key: HistorySeriesKey
    /// A5: minted when the record is created and never reused, so a member, a delivery or a
    /// banner action from an earlier lifetime of the same owner and window (a key-owned
    /// account removed and added again) can never touch this one.
    public let lifetime: String
    public var tier: PaceTierState?
    /// Counts the cycles this record has seen; a member and an action payload carry it, so a
    /// late flush or click from an earlier cycle is refused.
    public var cycleIndex: Int
    public var cycleDeadline: Date?
    public var duration: TimeInterval
    /// N1: accepted deliveries in this cycle, per moment.
    public var cycleDeliveries: [PaceCoachMoment: [Date]]
    /// Stints whose W1 or P2 was already accepted (once per red stint).
    public var deliveredInStint: [PaceCoachMoment: Date]
    public var owed: [PaceCoachOwed]
    public var mute: PaceCoachMute?
    /// M1: W3 may fire only after the limit was seen with quota left since the last baseline,
    /// so an exhaustion adopted at a baseline stays silent and a fresh one re-arms it.
    public var exhaustionArmed: Bool
    /// Fix round 2 (M3): the window ran out at some point in this cycle, kept across a silent
    /// rebaseline and a hide/unhide of the row.
    public var exhaustedThisCycle: Bool
    /// Fix round 2 (M2): deliveries of moments this build does not know, kept as stored.
    public var unknownDeliveries: [String: [Date]]
    /// N3: how the previous cycle ended.
    public var previousCycle: PaceCoachCycleEnd?
    public var lastEvaluatedAt: Date

    public init(key: HistorySeriesKey, duration: TimeInterval, now: Date, lifetime: String = UUID().uuidString.lowercased()) {
        self.key = key
        self.lifetime = lifetime
        tier = nil
        cycleIndex = 0
        cycleDeadline = nil
        self.duration = duration
        cycleDeliveries = [:]
        deliveredInStint = [:]
        owed = []
        mute = nil
        exhaustionArmed = false
        exhaustedThisCycle = false
        unknownDeliveries = [:]
        previousCycle = nil
        lastEvaluatedAt = now
    }

    public var isMuted: Bool { mute.map { $0.cycleIndex == cycleIndex } ?? false }

    public var veryFastDeliveries: [Date] {
        get { cycleDeliveries[.usingVeryFast] ?? [] }
        set { cycleDeliveries[.usingVeryFast] = newValue.isEmpty ? nil : newValue }
    }

    public var outOfQuotaDelivered: Bool {
        get { !(cycleDeliveries[.outOfQuotaEarly] ?? []).isEmpty }
        set { cycleDeliveries[.outOfQuotaEarly] = newValue ? [lastEvaluatedAt] : nil }
    }

    public func owes(_ moment: PaceCoachMoment, stint: Date?) -> Bool {
        owed.contains { $0.moment == moment && $0.stintStartedAt == stint }
    }
}

/// The global daily caps (§3.5): accepted banners per category since local midnight.
public struct PaceCoachCaps: Sendable, Equatable {
    public var day: String
    public var counts: [PaceCoachCategory: Int]
    /// Fix round 2 (M2): counts of categories this build does not know, kept for the same day.
    public var unknownCounts: [String: Int] = [:]

    public init(day: String, counts: [PaceCoachCategory: Int], unknownCounts: [String: Int] = [:]) {
        self.day = day
        self.counts = counts
        self.unknownCounts = unknownCounts
    }

    public static func dayKey(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func count(_ category: PaceCoachCategory, day: String) -> Int {
        self.day == day ? counts[category, default: 0] : 0
    }
}

/// An accepted banner (M6): its request identifier and the members it carries, so one member
/// can be withdrawn without spending another cap.
public struct PaceCoachAcceptedBanner: Sendable, Equatable {
    public let identifier: String
    public let category: PaceCoachCategory
    public let memberIDs: [String]
    public let acceptedAt: Date
    /// Fix round 2 (M6): the members' copy, persisted so a banner can be rebuilt without one of
    /// its members after a relaunch.
    public var members: [PaceCoachMember]

    public init(identifier: String, category: PaceCoachCategory, memberIDs: [String], acceptedAt: Date,
                members: [PaceCoachMember] = []) {
        self.identifier = identifier
        self.category = category
        self.memberIDs = memberIDs
        self.acceptedAt = acceptedAt
        self.members = members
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

/// A1: the bundled app's ledger, in its launch defaults.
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
    /// The envelope version this build reads and writes.
    public static let version = 1
    /// Same bound as the history's series limit (140 accounts × 6 windows).
    public static let maximumRecords = HistoryLimits.maximumSeries
    /// A record not evaluated for two window lengths (at least two days) says nothing current.
    public static let minimumRetention: TimeInterval = 2 * 86_400
    /// Accepted banners kept for withdrawal (M6); older ones are left to Notification Center.
    public static let maximumAcceptedBanners = 64

    public private(set) var records: [HistorySeriesKey: PaceCoachLimitRecord]
    public private(set) var caps: PaceCoachCaps
    public private(set) var acceptedBanners: [PaceCoachAcceptedBanner]
    /// N1: the stored envelope has a version this build does not know. It is never overwritten;
    /// the coach runs on empty in-memory state for this launch.
    public private(set) var isReadOnly: Bool
    private let storage: any PaceCoachLedgerStoring

    public init(storage: any PaceCoachLedgerStoring = InMemoryPaceCoachLedgerStorage()) {
        self.storage = storage
        let data = storage.read()
        let decoded = data.flatMap { try? JSONDecoder().decode(StoredLedger.self, from: $0) }
        if data != nil, decoded?.version != Self.version {
            isReadOnly = true
            records = [:]
            caps = PaceCoachCaps(day: "", counts: [:])
            acceptedBanners = []
            return
        }
        isReadOnly = false
        records = Dictionary(
            (decoded?.records ?? []).compactMap(\.value?.record).map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        caps = decoded?.caps?.value?.value ?? PaceCoachCaps(day: "", counts: [:])
        acceptedBanners = (decoded?.accepted ?? []).compactMap(\.value?.value)
    }

    public func record(for key: HistorySeriesKey) -> PaceCoachLimitRecord? { records[key] }

    /// Replaces one record. Tier advances happen on every live reading, so this writes often;
    /// the payload is small (one entry per limit).
    public func update(_ record: PaceCoachLimitRecord) {
        guard records[record.key] != record else { return }
        records[record.key] = record
        save()
    }

    /// Applies `change` to an existing record of the given lifetime only: a delivery accepted
    /// after the owner was purged must not recreate it (KTD6), and a record minted since must
    /// not take it (A5).
    @discardableResult
    public func modify(_ key: HistorySeriesKey, lifetime: String? = nil, _ change: (inout PaceCoachLimitRecord) -> Void) -> Bool {
        guard var record = records[key], lifetime.map({ $0 == record.lifetime }) ?? true else { return false }
        change(&record)
        update(record)
        return true
    }

    /// N1 / Astra medium: an accepted banner commits its cap, every member's delivery and its
    /// membership in one persisted update.
    public func commitAcceptance(
        _ banner: PaceCoachAcceptedBanner, calendar: Calendar,
        deliveries: [(key: HistorySeriesKey, lifetime: String, change: (inout PaceCoachLimitRecord) -> Void)]
    ) {
        let day = PaceCoachCaps.dayKey(for: banner.acceptedAt, calendar: calendar)
        if caps.day != day { caps = PaceCoachCaps(day: day, counts: [:]) }
        caps.counts[banner.category, default: 0] += 1
        for delivery in deliveries {
            guard var record = records[delivery.key], record.lifetime == delivery.lifetime else { continue }
            delivery.change(&record)
            records[delivery.key] = record
        }
        acceptedBanners.removeAll { $0.identifier == banner.identifier }
        acceptedBanners.append(banner)
        if acceptedBanners.count > Self.maximumAcceptedBanners {
            acceptedBanners.removeFirst(acceptedBanners.count - Self.maximumAcceptedBanners)
        }
        save()
    }

    /// M6: a banner's membership after one or more members were withdrawn, written only once
    /// the poster took the replacement (or the withdrawal). Empty forgets it.
    public func replaceAcceptedBanner(_ identifier: String, memberIDs: [String]) {
        guard let index = acceptedBanners.firstIndex(where: { $0.identifier == identifier }) else { return }
        let banner = acceptedBanners[index]
        if memberIDs.isEmpty {
            acceptedBanners.remove(at: index)
        } else {
            acceptedBanners[index] = PaceCoachAcceptedBanner(
                identifier: banner.identifier, category: banner.category, memberIDs: memberIDs, acceptedAt: banner.acceptedAt,
                members: banner.members.filter { memberIDs.contains($0.id) }
            )
        }
        save()
    }

    /// Test and harness seam: count an accepted banner without members.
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
        guard !isReadOnly else { return }
        let stored = StoredLedger(
            version: Self.version,
            records: records.values.sorted { ($0.key.owner.raw, $0.key.windowID) < ($1.key.owner.raw, $1.key.windowID) }
                .map { Lossy(value: StoredRecord($0)) },
            caps: Lossy(value: StoredCaps(caps)),
            accepted: acceptedBanners.map { Lossy(value: StoredBanner($0)) }
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }
        storage.write(data)
    }
}

// MARK: - Stored format (`paceCoach.v1`)
//
// Plain Codable mirrors, so the decision types stay free of persistence concerns. Every field
// that may be added later decodes with a default; an element this build cannot read decodes as
// nil and is skipped (N1).

/// Decodes one element of an array without failing the array.
private struct Lossy<Value: Codable>: Codable {
    var value: Value?

    init(value: Value?) { self.value = value }

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        try value.encode(to: encoder)
    }
}

private struct StoredLedger: Codable {
    var version: Int
    var records: [Lossy<StoredRecord>]
    /// M2: a malformed caps field reads as empty, never failing the ledger.
    var caps: Lossy<StoredCaps>?
    var accepted: [Lossy<StoredBanner>]?
}

private struct StoredCaps: Codable {
    var day: String
    /// Category raw value → accepted banners that day.
    var counts: [String: Int]

    init(_ caps: PaceCoachCaps) {
        day = caps.day
        counts = caps.unknownCounts.merging(
            caps.counts.filter { $0.value > 0 }.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: { _, known in known }
        )
    }

    var value: PaceCoachCaps {
        PaceCoachCaps(
            day: day,
            counts: Dictionary(
                counts.compactMap { raw, count in PaceCoachCategory(rawValue: raw).map { ($0, count) } }.filter { $0.1 > 0 },
                uniquingKeysWith: { first, _ in first }
            ),
            unknownCounts: counts.filter { PaceCoachCategory(rawValue: $0.key) == nil }
        )
    }
}

private struct StoredBanner: Codable {
    var identifier: String
    var category: String
    var memberIDs: [String]
    var acceptedAt: Date
    var members: [Lossy<StoredMember>]?

    init(_ banner: PaceCoachAcceptedBanner) {
        identifier = banner.identifier
        category = banner.category.rawValue
        memberIDs = banner.memberIDs
        acceptedAt = banner.acceptedAt
        members = banner.members.map { Lossy(value: StoredMember($0)) }
    }

    var value: PaceCoachAcceptedBanner? {
        PaceCoachCategory(rawValue: category).map {
            PaceCoachAcceptedBanner(identifier: identifier, category: $0, memberIDs: memberIDs, acceptedAt: acceptedAt,
                                    members: (members ?? []).compactMap(\.value?.value))
        }
    }
}

/// M6: enough of a member to rebuild its banner copy after a relaunch. Owner tokens, window ids,
/// the display label the banner already showed, and numbers.
private struct StoredMember: Codable {
    var slotProvider: String
    var slotAccount: String
    var owner: String
    var windowID: String
    var moment: String
    var lifetime: String
    var cycleIndex: Int
    var stintStartedAt: Date?
    var evidenceAt: Date
    var providerName: String
    var accountLabel: String?
    var observedAt: Date
    var remainingTenths: Int
    var deadline: Date?
    var duration: TimeInterval
    var precision: UInt8
    var isLimited: Bool
    var fast: Bool?

    init(_ member: PaceCoachMember) {
        slotProvider = member.ref.slot.providerID.raw
        slotAccount = member.ref.slot.accountID.raw
        owner = member.ref.owner.raw
        windowID = member.ref.windowID
        moment = member.moment.rawValue
        lifetime = member.lifetime
        cycleIndex = member.cycleIndex
        stintStartedAt = member.stintStartedAt
        evidenceAt = member.evidenceAt
        providerName = member.providerName
        accountLabel = member.accountLabel
        observedAt = member.reading.observedAt
        remainingTenths = member.reading.remainingTenths
        deadline = member.reading.deadline
        duration = member.reading.duration
        precision = member.reading.resetPrecision.rawValue
        isLimited = member.reading.isLimited
        fast = member.direction.map { $0 == .fast }
    }

    var value: PaceCoachMember? {
        guard let moment = PaceCoachMoment(rawValue: moment), let kind = WindowKind(persistentID: windowID) else { return nil }
        let slot = AccountKey(providerID: ProviderID(slotProvider), accountID: AccountID(slotAccount))
        return PaceCoachMember(
            ref: PaceLimitRef(slot: slot, owner: HistoryOwner(raw: owner), windowID: windowID),
            moment: moment, lifetime: lifetime, cycleIndex: cycleIndex, stintStartedAt: stintStartedAt, evidenceAt: evidenceAt,
            kind: kind, providerName: providerName, accountLabel: accountLabel,
            reading: PaceCoachReading(observedAt: observedAt, remainingTenths: remainingTenths, deadline: deadline,
                                      duration: duration, resetPrecision: ResetPrecision(rawValue: precision) ?? .exact,
                                      isLimited: isLimited),
            direction: fast.map { $0 ? .fast : .slow }, revision: 0
        )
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

    struct CycleEnd: Codable {
        var start: UInt8
        var lastTier: StoredTier
        var exhaustionObserved: Bool
    }

    var owner: HistoryOwner
    var windowID: String
    var lifetime: String
    var tier: StoredTierState?
    var cycleIndex: Int
    var cycleDeadline: Date?
    var duration: TimeInterval
    /// Moment raw value → accepted deliveries this cycle.
    var deliveries: [String: [Date]]
    var deliveredInStint: [StintDelivery]
    var owed: [Owed]
    var mute: Mute?
    var exhaustionArmed: Bool
    var exhaustedThisCycle: Bool
    var previousCycle: CycleEnd?
    var lastEvaluatedAt: Date

    init(_ record: PaceCoachLimitRecord) {
        owner = record.key.owner
        windowID = record.key.windowID
        lifetime = record.lifetime
        tier = record.tier.map(StoredTierState.init)
        cycleIndex = record.cycleIndex
        cycleDeadline = record.cycleDeadline
        duration = record.duration
        deliveries = record.unknownDeliveries.merging(record.cycleDeliveries.map { ($0.key.rawValue, $0.value) },
                                                      uniquingKeysWith: { _, known in known })
        deliveredInStint = record.deliveredInStint
            .map { StintDelivery(moment: $0.key.rawValue, stintStartedAt: $0.value) }
            .sorted { $0.moment < $1.moment }
        owed = record.owed.map {
            Owed(moment: $0.moment.rawValue, stintStartedAt: $0.stintStartedAt, evidenceAt: $0.evidenceAt,
                 fast: $0.direction.map { $0 == .fast })
        }
        mute = record.mute.map { Mute(cycleIndex: $0.cycleIndex, deadline: $0.deadline, mutedAt: $0.mutedAt) }
        exhaustionArmed = record.exhaustionArmed
        exhaustedThisCycle = record.exhaustedThisCycle
        previousCycle = record.previousCycle.map {
            CycleEnd(start: $0.start.rawValue, lastTier: StoredTier($0.lastTier), exhaustionObserved: $0.exhaustionObserved)
        }
        lastEvaluatedAt = record.lastEvaluatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        owner = try c.decode(HistoryOwner.self, forKey: .owner)
        windowID = try c.decode(String.self, forKey: .windowID)
        lifetime = try c.decodeIfPresent(String.self, forKey: .lifetime) ?? UUID().uuidString.lowercased()
        tier = try? c.decodeIfPresent(StoredTierState.self, forKey: .tier)
        cycleIndex = try c.decodeIfPresent(Int.self, forKey: .cycleIndex) ?? 0
        cycleDeadline = try c.decodeIfPresent(Date.self, forKey: .cycleDeadline)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        deliveries = (try? c.decodeIfPresent([String: [Date]].self, forKey: .deliveries)) ?? [:]
        deliveredInStint = (try? c.decodeIfPresent([StintDelivery].self, forKey: .deliveredInStint)) ?? []
        owed = (try? c.decodeIfPresent([Owed].self, forKey: .owed)) ?? []
        mute = try? c.decodeIfPresent(Mute.self, forKey: .mute)
        exhaustionArmed = try c.decodeIfPresent(Bool.self, forKey: .exhaustionArmed) ?? false
        exhaustedThisCycle = try c.decodeIfPresent(Bool.self, forKey: .exhaustedThisCycle) ?? false
        previousCycle = try? c.decodeIfPresent(CycleEnd.self, forKey: .previousCycle)
        lastEvaluatedAt = try c.decode(Date.self, forKey: .lastEvaluatedAt)
    }

    var record: PaceCoachLimitRecord? {
        guard duration.isFinite, duration > 0 else { return nil }
        var record = PaceCoachLimitRecord(key: HistorySeriesKey(owner: owner, windowID: windowID), duration: duration,
                                          now: lastEvaluatedAt, lifetime: lifetime)
        record.tier = tier?.value
        record.cycleIndex = cycleIndex
        record.cycleDeadline = cycleDeadline
        record.cycleDeliveries = Dictionary(
            deliveries.compactMap { raw, dates in PaceCoachMoment(rawValue: raw).map { ($0, dates) } },
            uniquingKeysWith: { first, _ in first }
        )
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
        record.exhaustionArmed = exhaustionArmed
        record.exhaustedThisCycle = exhaustedThisCycle
        record.unknownDeliveries = deliveries.filter { PaceCoachMoment(rawValue: $0.key) == nil }
        record.previousCycle = previousCycle.flatMap { end in
            guard let start = HistoryCycleStart(rawValue: end.start), let tier = end.lastTier.value else { return nil }
            return PaceCoachCycleEnd(start: start, lastTier: tier, exhaustionObserved: end.exhaustionObserved)
        }
        return record
    }
}
