import Foundation

// P3/P4 shared usage history (package 1, "Foundations"). The spec's REVISION 1 overrides its
// first draft: R1 (ownership), R3 (cycles), R10 (storage). This file holds the value types;
// `UsageHistoryRecorder.swift` holds the pure recording rules, `UsageHistoryCodec.swift` the
// bounded file format and `UsageHistoryStore.swift` the main-actor store and its writer.
//
// Privacy (R12): a series holds an opaque owner token, a window id and numbers. Never a label,
// an email, an identity digest or an `AccountKey` description beyond the `key:` owner form,
// which names a row only as provider and Pacemark-local account id.

/// The account a series belongs to (R1). Either an opaque token minted for one account and
/// parked with it across default-login changes, or, for a row that has no default-login slot
/// record (a provider with no observable identity, OpenCode and Antigravity), the row itself.
public struct HistoryOwner: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String

    public init(raw: String) { self.raw = raw }

    /// R1: providers without observable identity are recorded under their `AccountKey`.
    public static func accountKey(_ key: AccountKey) -> HistoryOwner {
        HistoryOwner(raw: "key:\(key.description)")
    }

    /// A fresh owner for an account that has no history yet. Random, so the token says
    /// nothing about the account it stands for.
    public static func mint() -> HistoryOwner {
        HistoryOwner(raw: "t:\(UUID().uuidString.lowercased())")
    }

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
/// (the only authorized writer is that row's merge); `owner` is the account its default-login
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

/// Fixed bounds (R10). Sized so the worst case (140 accounts × 6 windows, every series full)
/// encodes below 1.5 MB; `UsageHistoryCodec.maximumSeriesBytes` is the per-series ceiling.
public enum HistoryLimits {
    /// Full-fidelity plateaus kept per series (the "recent tail").
    public static let tailCapacity = 96
    /// Coarse coverage bins for the current cycle, at equal fractions of it.
    public static let binCount = 48
    /// Previous-cycle summary checkpoints, at equal fractions of that cycle.
    public static let checkpointCount = 48
    /// Global series limit: 140 accounts (7 providers × the tested 20) × 6 windows.
    public static let maximumSeries = 840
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
    /// Saturation values for the fixed-width fields.
    public static let unobservedTenths: UInt16 = .max

    public static func gapThreshold(effectiveInterval: TimeInterval) -> Int64 {
        Int64(max(gapFloor, gapIntervals * max(0, effectiveInterval)).rounded(.up))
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
    /// Reported percent used, in tenths (0...1000).
    public var tenths: UInt16
    /// Live polls inside this sub-span, saturating; a full count splits the plateau.
    public var livePolls: UInt8
    /// The first reading after a gap or a system wake. Averages may span it; tick timing and
    /// silence evidence may not.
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
    public var livePolls: UInt16
    public var afterGap: Bool

    public static let unobserved = HistoryBin(maxTenths: HistoryLimits.unobservedTenths, livePolls: 0, afterGap: false)

    public var isObserved: Bool { maxTenths != HistoryLimits.unobservedTenths }

    public init(maxTenths: UInt16, livePolls: UInt16, afterGap: Bool) {
        self.maxTenths = maxTenths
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
    /// Whole Unix seconds; nil while the source gives no deadline.
    public var deadline: Int64?
    /// Window length D, seconds.
    public var duration: Int64
    public var firstObserved: Int64
    public var start: HistoryCycleStart
    public var behavior: WindowBehavior
    public var precision: ResetPrecision
    /// A fall in value inside the cycle: no rate across it (§1).
    public var nonMonotone: Bool
    /// The window read 100% used, or the source said it was limited, at some point (R3:
    /// observed exhaustion is recorded whether or not any notification was sent).
    public var sawExhaustion: Bool

    public init(
        deadline: Int64?, duration: Int64, firstObserved: Int64, start: HistoryCycleStart,
        behavior: WindowBehavior, precision: ResetPrecision, nonMonotone: Bool = false, sawExhaustion: Bool = false
    ) {
        self.deadline = deadline
        self.duration = duration
        self.firstObserved = firstObserved
        self.start = start
        self.behavior = behavior
        self.precision = precision
        self.nonMonotone = nonMonotone
        self.sawExhaustion = sawExhaustion
    }

    /// Where the cycle's coverage is anchored: deadline − D when known, else first reading.
    var anchor: Int64 {
        guard let deadline, behavior == .scheduled else { return firstObserved }
        return deadline - duration
    }
}

/// The previous cycle, kept as 48 checkpoints at equal fractions of it (§1) plus the evidence
/// P4/F1 need later (R3, R5): how it ended, its last observation and whether it had gaps.
public struct HistoryCycleSummary: Sendable, Equatable {
    public var deadline: Int64?
    public var duration: Int64
    public var start: HistoryCycleStart
    /// How the cycle after it began. `.refill` means the two cycles are adjacent.
    public var endedBy: HistoryCycleStart
    public var lastObservedAt: Int64
    public var lastTenths: UInt16
    public var sawExhaustion: Bool
    public var nonMonotone: Bool
    public var hadGap: Bool
    /// `checkpoints[i]` is the reading at the end of fraction (i + 1) / 48, or
    /// `HistoryLimits.unobservedTenths` where the cycle was not observed.
    public var checkpoints: [UInt16]

    public var isAdjacentToNext: Bool { endedBy == .refill }

    public init(
        deadline: Int64?, duration: Int64, start: HistoryCycleStart, endedBy: HistoryCycleStart,
        lastObservedAt: Int64, lastTenths: UInt16, sawExhaustion: Bool, nonMonotone: Bool, hadGap: Bool,
        checkpoints: [UInt16]
    ) {
        self.deadline = deadline
        self.duration = duration
        self.start = start
        self.endedBy = endedBy
        self.lastObservedAt = lastObservedAt
        self.lastTenths = lastTenths
        self.sawExhaustion = sawExhaustion
        self.nonMonotone = nonMonotone
        self.hadGap = hadGap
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

    /// Live polls recorded in the tail inside [from, to] (whole Unix seconds). Counted per
    /// sub-span, so a plateau only partly inside the span contributes only when its whole
    /// sub-span is inside: the count is a provable lower bound (R10).
    public func livePolls(from: Int64, to: Int64) -> Int {
        tail.reduce(0) { total, plateau in
            plateau.firstSeen < from || plateau.lastSeen > to ? total : total + Int(plateau.livePolls)
        }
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
    public let tenths: UInt16
    public let deadline: Date?
    public let duration: TimeInterval
    public let behavior: WindowBehavior
    public let precision: ResetPrecision
    public let isLimited: Bool
    /// The provider's effective poll interval, for the gap threshold (R4).
    public let effectiveInterval: TimeInterval

    public init(
        windowID: String, observedAt: Date, tenths: UInt16, deadline: Date?, duration: TimeInterval,
        behavior: WindowBehavior = .scheduled, precision: ResetPrecision = .exact, isLimited: Bool = false,
        effectiveInterval: TimeInterval
    ) {
        self.windowID = windowID
        self.observedAt = observedAt
        self.tenths = tenths
        self.deadline = deadline
        self.duration = duration
        self.behavior = behavior
        self.precision = precision
        self.isLimited = isLimited
        self.effectiveInterval = effectiveInterval
    }

    /// Nil for a window that is not live, has no known duration or no finite value.
    public init?(window: UsageWindow, capturedAt: Date?, fallback: Date, effectiveInterval: TimeInterval) {
        guard window.freshness.isLive, window.utilization.isFinite,
              let duration = MenuBarPace.duration(for: window.kind), duration.isFinite, duration > 0
        else { return nil }
        let used = min(100, max(0, window.utilization))
        self.init(
            windowID: window.kind.persistentID,
            observedAt: window.observedAt ?? capturedAt ?? fallback,
            tenths: UInt16((used * 10).rounded()),
            deadline: window.resetSchedule.deadline,
            duration: duration,
            behavior: window.behavior,
            precision: window.resetPrecision,
            isLimited: window.isLimited,
            effectiveInterval: effectiveInterval
        )
    }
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
    /// Whole Unix seconds, rounded down: history's time resolution.
    var historySeconds: Int64 { Int64(timeIntervalSince1970.rounded(.down)) }

    init(historySeconds: Int64) { self.init(timeIntervalSince1970: TimeInterval(historySeconds)) }
}
