import CryptoKit
import Foundation

// P3/P4 shared usage history (package 1, "Foundations"). The spec's REVISION 1 overrides its
// first draft: R1 (ownership), R3 (cycles), R10 (storage); fix round 1 amends the format (N1,
// N2) and the cycle rules (N3). This file holds the value types; `UsageHistoryRecorder.swift`
// the pure recording rules, `UsageHistoryCodec.swift` the bounded file format and
// `UsageHistoryStore.swift` the main-actor store and its writer.
//
// Privacy (R12): a series holds an opaque owner token, a window id and numbers. Never a label,
// an email, an identity digest, a path or an `AccountKey` in clear: the key owner is a digest.

/// The account a series belongs to (R1). An opaque token minted for one login and parked with
/// it across default-login changes; or, for a provider that cannot report identity (OpenCode,
/// Antigravity), a digest of the row's key.
public struct HistoryOwner: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String

    public init(raw: String) { self.raw = raw }

    /// R1: providers without observable identity are recorded under their `AccountKey`. Hashed,
    /// because a borrowed home's account id is its path.
    public static func accountKey(_ key: AccountKey) -> HistoryOwner {
        let digest = SHA256.hash(data: Data(key.description.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return HistoryOwner(raw: "key:\(digest)")
    }

    /// A fresh owner for a login that has no history yet. Random, so the token says nothing
    /// about the account it stands for.
    public static func mint() -> HistoryOwner {
        HistoryOwner(raw: "t:\(UUID().uuidString.lowercased())")
    }

    public var isAccountKey: Bool { raw.hasPrefix("key:") }
    public var description: String { raw }

    public init(from decoder: Decoder) throws {
        raw = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

/// R1: the explicit writer authority for one engine row's readings. `slot` is the engine row
/// (the only authorized writer is that row's merge); `owner` is the login its default-login
/// slot record is bound to right now.
public struct HistorySeriesRef: Hashable, Sendable {
    public let slot: AccountKey
    public let owner: HistoryOwner

    public init(slot: AccountKey, owner: HistoryOwner) {
        self.slot = slot
        self.owner = owner
    }
}

/// One series: one owner's one window (by `WindowKind.persistentID`).
public struct HistorySeriesKey: Hashable, Sendable {
    public let owner: HistoryOwner
    public let windowID: String

    public init(owner: HistoryOwner, windowID: String) {
        self.owner = owner
        self.windowID = windowID
    }
}

/// Fixed bounds (R10, M2). Sized so the worst case (140 accounts × 6 windows, every series
/// full) encodes below 1.5 MB; anything larger is evicted least recently seen first.
public enum HistoryLimits {
    /// Full-fidelity plateaus kept per series (the "recent tail").
    public static let tailCapacity = 96
    /// Coarse coverage bins for the current cycle, at equal fractions of it.
    public static let binCount = 48
    /// Previous-cycle summary checkpoints, at equal fractions of that cycle.
    public static let checkpointCount = 48
    /// Global series limit: 140 accounts (7 providers × the tested 20) × 6 windows.
    public static let maximumSeries = 840
    /// Global byte limit for the encoded envelope, strings included (M2).
    public static let maximumBytes = 1_450_000
    /// Window ids and owners longer than this are not recorded (they bound the string table).
    public static let maximumStringBytes = 96
    /// A plateau is split once it spans this share of the window, so poll counts stay
    /// provable inside a trailing span (R10) at 1/96 of D resolution.
    public static let subSpanDivisor: Int64 = 96
    /// Floor for the sub-span, so a 5-hour window does not split every poll.
    public static let minimumSubSpan: Int64 = 5 * 60
    /// R4 continuity: a gap longer than max(3 × effective interval, 20 min) breaks a series.
    public static let gapFloor: TimeInterval = 20 * 60
    public static let gapIntervals: Double = 3
    /// Same cycle when deadlines sit within 30 minutes (UseItUpLedger.cycleTolerance).
    public static let cycleTolerance = Int64(UseItUpLedger.cycleTolerance)
    /// R3 refill evidence: "deadline moved forward by about one window length" means within
    /// max(cycle tolerance, 10% of D) of D, plus the deadline's precision slack.
    public static let refillToleranceShare = 0.1
    public static let unobservedTenths: UInt16 = .max
    /// M2: decoded times outside this range (Unix seconds, through year 36812) are corrupt.
    public static let validTimes: ClosedRange<Int64> = 0...(1 << 40)
    /// M2: decoded window lengths outside this range are corrupt (one minute to 400 days).
    public static let validDurations: ClosedRange<Int64> = 60...(400 * 86_400)
    /// F6 (fix round 4): the highest persisted generation the store keeps counting from.
    public static let maximumLoadedGeneration: UInt64 = 1 << 62
    /// F5 (fix round 4): a bin anchor is a first reading or a deadline − duration, so it may lie
    /// up to one longest window before the earliest valid time.
    public static let validBinAnchors: ClosedRange<Int64> =
        (validTimes.lowerBound - validDurations.upperBound)...validTimes.upperBound

    public static func gapThreshold(effectiveInterval: TimeInterval) -> Int64 {
        Int64(max(gapFloor, gapIntervals * max(0, min(effectiveInterval, 86_400))).rounded(.up))
    }

    public static func subSpan(duration: Int64) -> Int64 {
        max(minimumSubSpan, duration / subSpanDivisor)
    }

    public static func refillTolerance(duration: Int64, precision: ResetPrecision) -> Int64 {
        max(cycleTolerance, Int64((Double(duration) * refillToleranceShare).rounded())) + Int64(precision.slack)
    }
}

/// One run of equal readings without a gap, at most one sub-span long (§1, R10). `lastSeen`
/// advancing on unchanged live polls is the evidence of silence; failed polls record nothing.
/// Times are whole Unix seconds, so the recorder compares integers, never `Date`s.
public struct HistoryPlateau: Sendable, Equatable {
    public var firstSeen: Int64
    public var lastSeen: Int64
    /// Displayed percent used, in tenths (0...1000), as the meter shows it (M4).
    public var tenths: UInt16
    /// Live polls inside this sub-span, saturating; a full count splits the plateau.
    public var livePolls: UInt8
    /// The first reading after a gap or a system wake inside its cycle. Averages may span it;
    /// tick timing and silence evidence may not.
    public var afterGap: Bool
    /// The source itself said the window is at its limit (`UsageWindow.isLimited`).
    public var limited: Bool

    public init(firstSeen: Int64, lastSeen: Int64, tenths: UInt16, livePolls: UInt8, afterGap: Bool, limited: Bool) {
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.tenths = tenths
        self.livePolls = livePolls
        self.afterGap = afterGap
        self.limited = limited
    }
}

/// Coarse coverage for the part of the current cycle that fell out of the tail (R10).
public struct HistoryBin: Sendable, Equatable {
    /// Highest reading folded in; `HistoryLimits.unobservedTenths` when nothing was.
    public var maxTenths: UInt16
    /// Lowest reading folded in (S2), so a fall inside a bin stays visible.
    public var minTenths: UInt16
    public var livePolls: UInt16
    public var afterGap: Bool

    public static let unobserved = HistoryBin(
        maxTenths: HistoryLimits.unobservedTenths, minTenths: HistoryLimits.unobservedTenths, livePolls: 0, afterGap: false
    )

    public var isObserved: Bool { maxTenths != HistoryLimits.unobservedTenths }

    public init(maxTenths: UInt16, minTenths: UInt16, livePolls: UInt16, afterGap: Bool) {
        self.maxTenths = maxTenths
        self.minTenths = minTenths
        self.livePolls = livePolls
        self.afterGap = afterGap
    }
}

/// How a cycle began (R3). Only `.refill` is adjacent-cycle evidence for P4/F1; `.unknown`
/// is a correction or a skipped cycle and allows neither, nor an unmute.
public enum HistoryCycleStart: UInt8, Sendable, Equatable {
    case firstObservation = 0
    case refill = 1
    case unknown = 2
}

public struct HistoryCycle: Sendable, Equatable {
    /// Whole Unix seconds; nil while the source gives no deadline (or an unused pool, N3).
    public var deadline: Int64?
    /// Window length D, seconds.
    public var duration: Int64
    public var firstObserved: Int64
    public var start: HistoryCycleStart
    public var behavior: WindowBehavior
    public var precision: ResetPrecision
    /// N1: the source's resolution in tenths (10 = whole percent).
    public var quantumTenths: UInt8
    /// A fall in value inside the cycle: no rate across it (§1).
    public var nonMonotone: Bool
    /// The window read 100% used, or the source said it was limited, at some point (R3:
    /// observed exhaustion is recorded whether or not any notification was sent).
    public var sawExhaustion: Bool
    /// N2: the longest time between two live observations in this cycle, saturating.
    public var maxGapSeconds: UInt32

    public init(
        deadline: Int64?, duration: Int64, firstObserved: Int64, start: HistoryCycleStart,
        behavior: WindowBehavior, precision: ResetPrecision, quantumTenths: UInt8 = 10,
        nonMonotone: Bool = false, sawExhaustion: Bool = false, maxGapSeconds: UInt32 = 0, binAnchor: Int64? = nil
    ) {
        self.deadline = deadline
        self.duration = duration
        self.firstObserved = firstObserved
        self.start = start
        self.behavior = behavior
        self.precision = precision
        self.quantumTenths = quantumTenths
        self.nonMonotone = nonMonotone
        self.sawExhaustion = sawExhaustion
        self.maxGapSeconds = maxGapSeconds
        self.binAnchor = binAnchor
    }

    /// R5 (fix round 3): where the current bins were laid out, fixed when the first bin is
    /// written, so a same-cycle deadline correction never moves evidence already in bins.
    /// Nil while there are no bins.
    public var binAnchor: Int64?

    /// Where the cycle's coverage is anchored: deadline − D when known, else first reading.
    var anchor: Int64 {
        guard let deadline, behavior == .scheduled else { return firstObserved }
        return deadline - duration
    }

    /// R6 (fix round 3): fraction `index` of 48 starts at anchor + D × index / 48, so the last
    /// fraction ends exactly at the end of the window. Shared by bin lookup, span queries and
    /// summaries.
    static func fractionStart(_ index: Int, anchor: Int64, duration: Int64) -> Int64 {
        anchor + duration * Int64(index) / Int64(HistoryLimits.binCount)
    }

    /// The fraction holding `time`, or nil outside [anchor, anchor + D): the greatest index
    /// whose `fractionStart` is at or before `time` (F3, fix round 4). With integer starts
    /// a + ⌊D × i / 48⌋, that is the greatest i with D × i < 48 × (t − a + 1).
    static func fractionIndex(of time: Int64, anchor: Int64, duration: Int64) -> Int? {
        guard duration > 0, !(time < anchor), time - anchor < duration else { return nil }
        let count = Int64(HistoryLimits.binCount)
        return Int(((time - anchor + 1) * count - 1) / duration)
    }

    /// F4 follow-up (fix round 4): how far the reported anchor may drift from the bins' anchor
    /// before the bins are cleared. A source that reports "resets in N seconds" (Codex without
    /// an epoch) moves its deadline by seconds on every poll; that jitter keeps the bins.
    /// max(120 s, the precision step), never more than half a bin width (D / 96).
    static func binAnchorTolerance(duration: Int64, precision: ResetPrecision) -> Int64 {
        min(max(120, Int64(precision.slack)), duration / Int64(2 * HistoryLimits.binCount))
    }

    /// The bins' own geometry: their fixed anchor, or the cycle's for bins not yet written.
    var binGeometryAnchor: Int64 { binAnchor ?? anchor }
}

/// The previous cycle, kept as 48 checkpoints at equal fractions of it (§1) plus the evidence
/// P4/F1 need later (R3, R5, N2): how it ended, when it was first and last observed and its
/// longest observation gap, so a night's sleep is told apart from a multi-day blackout.
public struct HistoryCycleSummary: Sendable, Equatable {
    public var deadline: Int64?
    public var duration: Int64
    public var start: HistoryCycleStart
    /// How the cycle after it began. `.refill` means the two cycles are adjacent.
    public var endedBy: HistoryCycleStart
    public var firstObservedAt: Int64
    public var lastObservedAt: Int64
    public var lastTenths: UInt16
    public var quantumTenths: UInt8
    public var sawExhaustion: Bool
    public var nonMonotone: Bool
    public var maxGapSeconds: UInt32
    /// Fix round 5: where fraction 0 of the checkpoints starts, whole Unix seconds. Fraction i
    /// is [anchor + D × i / 48, anchor + D × (i + 1) / 48). It is the closed cycle's bin
    /// geometry, which may sit within the jitter tolerance of deadline − duration, so it is
    /// stored rather than derived.
    public var anchor: Int64
    /// `checkpoints[i]` is the reading at the end of fraction (i + 1) / 48, or
    /// `HistoryLimits.unobservedTenths` where no observation covers that fraction (N2: never
    /// carried forward across an unobserved span).
    public var checkpoints: [UInt16]

    public var isAdjacentToNext: Bool { endedBy == .refill }

    /// Fraction `index`'s span, using only the summary's own fields.
    public func fractionSpan(_ index: Int) -> Range<Int64> {
        HistoryCycle.fractionStart(index, anchor: anchor, duration: duration)
            ..< HistoryCycle.fractionStart(index + 1, anchor: anchor, duration: duration)
    }

    public init(
        deadline: Int64?, duration: Int64, start: HistoryCycleStart, endedBy: HistoryCycleStart,
        firstObservedAt: Int64, lastObservedAt: Int64, lastTenths: UInt16, quantumTenths: UInt8,
        sawExhaustion: Bool, nonMonotone: Bool, maxGapSeconds: UInt32, anchor: Int64? = nil, checkpoints: [UInt16]
    ) {
        self.anchor = anchor ?? deadline.map { $0 - duration } ?? firstObservedAt
        self.deadline = deadline
        self.duration = duration
        self.start = start
        self.endedBy = endedBy
        self.firstObservedAt = firstObservedAt
        self.lastObservedAt = lastObservedAt
        self.lastTenths = lastTenths
        self.quantumTenths = quantumTenths
        self.sawExhaustion = sawExhaustion
        self.nonMonotone = nonMonotone
        self.maxGapSeconds = maxGapSeconds
        self.checkpoints = checkpoints
    }
}

public struct HistorySeries: Sendable, Equatable {
    public var owner: HistoryOwner
    public var windowID: String
    public var cycle: HistoryCycle
    /// Oldest first, at most `HistoryLimits.tailCapacity`.
    public var tail: [HistoryPlateau]
    /// Empty until the first compaction, then `HistoryLimits.binCount` entries.
    public var bins: [HistoryBin]
    public var previous: HistoryCycleSummary?

    public init(
        owner: HistoryOwner, windowID: String, cycle: HistoryCycle, tail: [HistoryPlateau] = [],
        bins: [HistoryBin] = [], previous: HistoryCycleSummary? = nil
    ) {
        self.owner = owner
        self.windowID = windowID
        self.cycle = cycle
        self.tail = tail
        self.bins = bins
        self.previous = previous
    }

    public var key: HistorySeriesKey { HistorySeriesKey(owner: owner, windowID: windowID) }
    public var lastSeen: Int64 { tail.last?.lastSeen ?? cycle.firstObserved }
    public var isRolling: Bool { cycle.behavior == .rolling }

    /// Bin `index`'s span of the current cycle, whole Unix seconds.
    public func binSpan(_ index: Int) -> ClosedRange<Int64> {
        let anchor = cycle.binGeometryAnchor
        let start = HistoryCycle.fractionStart(index, anchor: anchor, duration: cycle.duration)
        let end = HistoryCycle.fractionStart(index + 1, anchor: anchor, duration: cycle.duration)
        return start...max(start, end - 1)
    }

    /// Live polls inside [from, to] (whole Unix seconds), counted per sub-span: a plateau or
    /// a coarse bin contributes only when it lies wholly inside the span, so the count is a
    /// provable lower bound (R10, S2).
    public func livePolls(from: Int64, to: Int64) -> Int {
        let plateaus = tail.reduce(0) { total, plateau in
            plateau.firstSeen < from || plateau.lastSeen > to ? total : total + Int(plateau.livePolls)
        }
        let coarse = bins.indices.reduce(0) { total, index in
            let span = binSpan(index)
            return bins[index].isObserved && !(span.lowerBound < from) && !(span.upperBound > to)
                ? total + Int(bins[index].livePolls) : total
        }
        return plateaus + coarse
    }

    /// The current cycle's observed coverage in seconds (fix round 4 handover rule): each tail
    /// plateau's observed span plus the width of each observed bin.
    public var observedCoverage: Int64 {
        let plateaus = tail.reduce(Int64(0)) { $0 + ($1.lastSeen - $1.firstSeen) }
        let coarse = bins.indices.reduce(Int64(0)) { total, index in
            guard bins[index].isObserved else { return total }
            let span = binSpan(index)
            return total + span.upperBound - span.lowerBound + 1
        }
        return plateaus + coarse
    }

    /// Every live poll the current cycle holds, tail and bins.
    public var totalLivePolls: Int {
        tail.reduce(0) { $0 + Int($1.livePolls) } + bins.reduce(0) { $0 + Int($1.livePolls) }
    }

    /// S2 (for the stall package): the last rise in the tail and the live polls strictly after
    /// it, all of them at or below the risen value. Nil when the tail shows no rise.
    public func pollsAfterLastRise() -> (risenAt: Int64, polls: Int)? {
        guard let index = tail.indices.dropFirst().last(where: { tail[$0].tenths > tail[$0 - 1].tenths }) else {
            return nil
        }
        let after = tail[(index + 1)...].reduce(Int(tail[index].livePolls) - 1) { $0 + Int($1.livePolls) }
        return (tail[index].firstSeen, after)
    }
}

/// Everything the history store keeps. A value, so the writer can encode a copy off the main
/// actor while the store keeps recording.
public struct UsageHistoryState: Sendable, Equatable {
    public var series: [HistorySeriesKey: HistorySeries]
    /// The last system wake (whole Unix seconds). A series last seen before it records its
    /// next reading as after a gap.
    public var lastWakeAt: Int64?
    /// R10 generation barrier: Forget History and account deletion bump it, and the writer
    /// never writes a state older than the newest erase.
    public var generation: UInt64

    public init(series: [HistorySeriesKey: HistorySeries] = [:], lastWakeAt: Int64? = nil, generation: UInt64 = 0) {
        self.series = series
        self.lastWakeAt = lastWakeAt
        self.generation = generation
    }

    public var owners: Set<HistoryOwner> { Set(series.keys.map(\.owner)) }
}

/// One live window reading, reduced to what history keeps. Built only from a window whose
/// own freshness is live and whose duration is known (pace needs D).
public struct HistoryObservation: Sendable, Equatable {
    public let windowID: String
    public let observedAt: Date
    /// Displayed percent used in tenths: 1000 minus the meter's remaining tenths (M4).
    public let tenths: UInt16
    public let deadline: Date?
    public let duration: TimeInterval
    public let behavior: WindowBehavior
    public let precision: ResetPrecision
    public let quantumTenths: UInt8
    public let isLimited: Bool
    /// The provider's effective poll interval, for the gap threshold (R4).
    public let effectiveInterval: TimeInterval

    public init(
        windowID: String, observedAt: Date, tenths: UInt16, deadline: Date?, duration: TimeInterval,
        behavior: WindowBehavior = .scheduled, precision: ResetPrecision = .exact, quantumTenths: UInt8 = 10,
        isLimited: Bool = false, effectiveInterval: TimeInterval
    ) {
        self.windowID = windowID
        self.observedAt = observedAt
        self.tenths = min(1_000, tenths)
        self.deadline = deadline
        self.duration = duration
        self.behavior = behavior
        self.precision = precision
        self.quantumTenths = max(1, quantumTenths)
        self.isLimited = isLimited
        self.effectiveInterval = effectiveInterval
    }

    /// Nil for a window that is not live, has no known duration, no displayable value or an
    /// over-long id. The value is the meter's (M4); an Antigravity unused pool's elapsed
    /// deadline is dropped exactly as the Ledger drops it (N3).
    public init?(window: UsageWindow, capturedAt: Date?, fallback: Date, effectiveInterval: TimeInterval) {
        let windowID = window.kind.persistentID
        guard window.freshness.isLive, windowID.utf8.count <= HistoryLimits.maximumStringBytes,
              let duration = MenuBarPace.duration(for: window), duration.isFinite, duration > 0,
              let displayed = UsageDisplayValue(window: window)
        else { return nil }
        let observedAt = window.observedAt ?? capturedAt ?? fallback
        let remainingTenths = Int((displayed.percentRemaining * 10).rounded())
        self.init(
            windowID: windowID,
            observedAt: observedAt,
            tenths: UInt16(1_000 - min(1_000, max(0, remainingTenths))),
            deadline: PaceEligibility.effectiveDeadline(for: window, now: observedAt),
            duration: duration,
            behavior: window.behavior,
            precision: window.resetPrecision,
            quantumTenths: window.utilizationQuantumTenths,
            isLimited: window.isLimited,
            effectiveInterval: effectiveInterval
        )
    }

    /// The meter's remaining value in tenths.
    public var remainingTenths: Int { 1_000 - Int(tenths) }
}

/// What recording one observation did, for the replay harness and the evaluator.
public struct HistoryRecordOutcome: Sendable, Equatable {
    public enum Cycle: Sendable, Equatable {
        /// The first reading of a new series.
        case first
        case continuing
        /// A new cycle began; the associated start says whether it is adjacent (refill).
        case began(HistoryCycleStart)
    }

    public let recorded: Bool
    public let cycle: Cycle
    /// A gap or wake since the previous live reading of this series, new cycle or not. The
    /// evaluator breaks continuity on it; the stored plateau carries it only within a cycle.
    public let afterGap: Bool
    /// The value fell inside a scheduled cycle (non-monotone from here on).
    public let valueFell: Bool

    public static let ignored = HistoryRecordOutcome(recorded: false, cycle: .continuing, afterGap: false, valueFell: false)

    public init(recorded: Bool, cycle: Cycle, afterGap: Bool, valueFell: Bool) {
        self.recorded = recorded
        self.cycle = cycle
        self.afterGap = afterGap
        self.valueFell = valueFell
    }
}

extension Date {
    /// Whole Unix seconds, rounded down and clamped to the valid range: history's resolution.
    var historySeconds: Int64 {
        let seconds = timeIntervalSince1970.rounded(.down)
        guard seconds.isFinite else { return 0 }
        return Int64(min(Double(HistoryLimits.validTimes.upperBound), max(0, seconds)))
    }

    init(historySeconds: Int64) { self.init(timeIntervalSince1970: TimeInterval(historySeconds)) }
}
