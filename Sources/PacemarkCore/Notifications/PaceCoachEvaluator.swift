import Foundation

// P3/P4 package 1: the pure pace-coach evaluator skeleton. Types and the per-limit tier state
// machine of §3.1 as replaced by R4. Nothing here proposes, posts or stores a notification:
// package 2 adds proposals, the ledger and delivery. The replay harness drives it.

/// The meter's pace tier for one limit (MenuBarPace with the user's PaceTolerance), as the
/// coach tracks it. Ordered by rank: green < yellow < red.
public enum PaceCoachTier: Sendable, Equatable, CustomStringConvertible {
    case green
    case yellow(MenuBarPace.Direction)
    case red(MenuBarPace.Direction)

    init(_ tier: MenuBarPace.Tier) {
        switch tier {
        case .onPace: self = .green
        case .offPace(let direction): self = .yellow(direction)
        case .farOffPace(let direction): self = .red(direction)
        }
    }

    public var rank: Int {
        switch self {
        case .green: 0
        case .yellow: 1
        case .red: 2
        }
    }

    public var direction: MenuBarPace.Direction? {
        switch self {
        case .green: nil
        case .yellow(let direction), .red(let direction): direction
        }
    }

    public var description: String {
        switch self {
        case .green: "green"
        case .yellow(.fast): "yellow fast"
        case .yellow(.slow): "yellow slow"
        case .red(.fast): "red fast"
        case .red(.slow): "red slow"
        }
    }
}

/// The coach's moments (§3.2). W1 and W2 are time-gated: R4 checks a gate on every live
/// reading of a confirmed stint, not only on entry. Package 2 ships W1, W3 and P2
/// (`shipped`); W2's gate is still tracked as eligibility for package 3 but never proposed.
public enum PaceCoachMoment: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// W1 "Using very fast": confirmed red fast, e ≥ 0.10.
    case usingVeryFast = "W1"
    /// W2 "Using very slowly": confirmed red slow, 0.50 ≤ e ≤ 0.85, at least 1 point used.
    case usingVerySlowly = "W2"
    /// W3 "Out of quota early": the window reports 0% left or the source says it is limited,
    /// e ≤ 0.90. Once per cycle.
    case outOfQuotaEarly = "W3"
    /// P2 "Back on pace": after a confirmed red stint, confirmed green. Once per red stint.
    case backOnPace = "P2"

    /// R13 item 2: the moments this release proposes.
    public static let shipped: [PaceCoachMoment] = [.usingVeryFast, .outOfQuotaEarly, .backOnPace]

    public var category: PaceCoachCategory {
        switch self {
        case .usingVeryFast, .usingVerySlowly, .outOfQuotaEarly: .warning
        case .backOnPace: .praise
        }
    }

    /// §3.2 precedence inside one evaluation of one limit: W3 > W1/W2 > P2.
    var precedence: Int {
        switch self {
        case .outOfQuotaEarly: 0
        case .usingVeryFast, .usingVerySlowly: 1
        case .backOnPace: 2
        }
    }
}

/// §3.5: the banner families, each with its own daily cap. Fix round 1 (N2): the sound belongs
/// to the moment, not the family.
public enum PaceCoachCategory: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// W1–W3 (and later stall, X1): at most 3 accepted banners a day.
    case warning
    /// P1–P4: at most 2 accepted banners a day.
    case praise
    /// F1, X2, X3 (later packages): at most 2 accepted banners a day.
    case info

    public var dailyCap: Int {
        switch self {
        case .warning: 3
        case .praise, .info: 2
        }
    }
}

extension PaceCoachMoment {
    /// §3.5: warnings with sound; praise silent. A banner is active if any member is.
    public var level: NotificationLevel {
        switch self {
        case .usingVeryFast, .usingVerySlowly, .outOfQuotaEarly: .active
        case .backOnPace: .passive
        }
    }
}

/// One live reading of one limit, as the evaluator needs it.
public struct PaceCoachReading: Sendable, Equatable {
    public let observedAt: Date
    /// M4: the meter's displayed remaining value in tenths (`UsageDisplayValue`), so the coach
    /// classifies exactly what the meter shows, fractional ties included.
    public let remainingTenths: Int
    public let deadline: Date?
    public let duration: TimeInterval
    public let behavior: WindowBehavior
    /// S3: how precise the deadline is, for package 2's wording.
    public let resetPrecision: ResetPrecision
    public let isLimited: Bool
    /// From the history recorder: a gap longer than max(3 × effective interval, 20 min), or
    /// a system wake, since the previous live reading (R4 continuity).
    public let breaksContinuity: Bool
    /// From the history recorder: this reading began a new cycle, and how (R3).
    public let newCycle: HistoryCycleStart?

    public init(
        observedAt: Date, remainingTenths: Int, deadline: Date?, duration: TimeInterval,
        behavior: WindowBehavior = .scheduled, resetPrecision: ResetPrecision = .exact, isLimited: Bool = false,
        breaksContinuity: Bool = false, newCycle: HistoryCycleStart? = nil
    ) {
        self.observedAt = observedAt
        self.remainingTenths = min(1_000, max(0, remainingTenths))
        self.deadline = deadline
        self.duration = duration
        self.behavior = behavior
        self.resetPrecision = resetPrecision
        self.isLimited = isLimited
        self.breaksContinuity = breaksContinuity
        self.newCycle = newCycle
    }

    /// A reported percent used, displayed the way the meter displays it (decimal conversion
    /// before subtracting, ties away from zero).
    public init(
        observedAt: Date, usedPercent: Double, deadline: Date?, duration: TimeInterval,
        behavior: WindowBehavior = .scheduled, resetPrecision: ResetPrecision = .exact, isLimited: Bool = false,
        breaksContinuity: Bool = false, newCycle: HistoryCycleStart? = nil
    ) {
        let remaining = UsageDisplayValue(utilization: usedPercent)?.percentRemaining ?? 0
        self.init(observedAt: observedAt, remainingTenths: Int((remaining * 10).rounded()), deadline: deadline,
                  duration: duration, behavior: behavior, resetPrecision: resetPrecision, isLimited: isLimited,
                  breaksContinuity: breaksContinuity, newCycle: newCycle)
    }

    public init(observation: HistoryObservation, outcome: HistoryRecordOutcome) {
        let newCycle: HistoryCycleStart? = if case .began(let start) = outcome.cycle { start } else { nil }
        self.init(
            observedAt: observation.observedAt,
            remainingTenths: observation.remainingTenths,
            deadline: observation.deadline,
            duration: observation.duration,
            behavior: observation.behavior,
            resetPrecision: observation.precision,
            isLimited: observation.isLimited,
            breaksContinuity: outcome.afterGap,
            newCycle: newCycle
        )
    }

    /// Displayed percent used.
    public var usedPercent: Double { Double(1_000 - remainingTenths) / 10 }

    /// Elapsed fraction of the window, e.
    public var elapsed: Double? {
        guard let deadline, duration > 0 else { return nil }
        let left = min(duration, max(0, deadline.timeIntervalSince(observedAt)))
        // Elapsed over duration, not 1 − left/D, so a gate at e = 0.10 opens at exactly 10%.
        return (duration - left) / duration
    }

    /// The meter's pace for this reading, under the shared eligibility (M4, R7): a scheduled
    /// window (never a rolling one) with a deadline still ahead.
    func pace(_ tolerance: PaceTolerance) -> MenuBarPace? {
        guard PaceEligibility.allowsTier(behavior), let deadline, deadline > observedAt else { return nil }
        return MenuBarPace(remainingTenths: remainingTenths, duration: duration, reset: deadline, now: observedAt,
                           paceTolerance: tolerance)
    }
}

/// Per-limit decision state (§3.1, R4). Package 2 stores it in the notification ledger.
public struct PaceTierState: Sendable, Equatable {
    public struct Candidate: Sendable, Equatable {
        public let tier: PaceCoachTier
        public let since: Date
        public var lastObservedAt: Date
        public var observations: Int
    }

    /// A confirmed off-pace run (yellow or red) and what it has reached so far.
    public struct Stint: Sendable, Equatable {
        public let direction: MenuBarPace.Direction
        public let startedAt: Date
        /// Largest |d| seen, tenths of a point (R5 keeps the stint's peak).
        public var peakDeviationTenths: Int
        public var reachedRed: Bool
        public var openedGates: Set<PaceCoachMoment>
        /// The stint already existed at a baseline (first reading, new cycle or tolerance
        /// change). R9: states that already existed are adopted silently, so its gates stay shut.
        public var isBaseline: Bool
    }

    public let tolerance: PaceTolerance
    public var confirmed: PaceCoachTier
    public var candidate: Candidate?
    public var stint: Stint?
    public var lastObservedAt: Date
    /// R3: observed exhaustion is decision state, recorded whether or not W3 is enabled.
    public var exhaustionObserved: Bool
}

/// What one reading did to a limit's state. The replay harness prints these.
public enum PaceCoachDecision: Sendable, Equatable {
    /// First reading of a limit (or of a new cycle): the current tier is taken as is, silently.
    case baselined(PaceCoachTier)
    /// The user's tolerance changed: silent rebaseline, never a banner from moving sliders.
    case rebaselined(PaceCoachTier)
    case candidateStarted(PaceCoachTier)
    case candidateHeld(PaceCoachTier, observations: Int)
    case candidateDropped(PaceCoachTier, reason: DropReason)
    case confirmed(from: PaceCoachTier, to: PaceCoachTier)
    /// The meter's tier is better than the confirmed one, but not by h yet (recovery-only
    /// hysteresis, R4): the confirmed tier holds and no candidate starts.
    case heldByHysteresis(raw: PaceCoachTier, confirmed: PaceCoachTier)
    /// S3: a confirmed off-pace stint ended (recovery, or a turn to the other side), with what
    /// it reached, for package 2's praise rules.
    case stintClosed(PaceTierState.Stint)
    /// A new cycle closed the previous one's state (R3: refill evidence or unknown), with
    /// whether the closed cycle ran out (N3, for F1 later).
    case cycleEnded(start: HistoryCycleStart, lastTier: PaceCoachTier, exhaustionObserved: Bool)
    /// A time gate of the current stint opened on this reading. Eligibility only.
    case gateOpened(PaceCoachMoment, elapsed: Double)
    case exhaustionObserved
    /// The reading is not pace-eligible: a rolling window (R7, `PaceEligibility.allowsTier`),
    /// no deadline, a passed deadline, or no duration.
    case ineligible

    public enum DropReason: String, Sendable, Equatable {
        /// A wake or a gap broke continuity (R4).
        case continuity
        /// The tier moved back to the confirmed one, or to another candidate.
        case superseded
    }
}

/// The per-limit tier state machine (§3.1 as replaced by R4). Pure.
public enum PaceTierMachine {
    /// h = min(2, G/2, (Y − G)/2) points, in tenths. Hysteresis applies to recovery only.
    public static func hysteresisTenths(_ tolerance: PaceTolerance) -> Int {
        min(20, tolerance.greenLimit * 5, (tolerance.yellowLimit - tolerance.greenLimit) * 5)
    }

    /// R4: two distinct live observations spanning min(30 min, max(4 min, 1% of D)).
    public static func confirmationSpan(duration: TimeInterval) -> TimeInterval {
        min(30 * 60, max(4 * 60, duration / 100))
    }

    /// The meter's tier at the inclusive displayed-tenths boundaries of PR #8, with recovery
    /// hysteresis against `confirmed`: a better tier counts only h past its boundary, and only
    /// on the confirmed tier's own side (M6). A reading on the other side is classified by that
    /// side's real boundaries: from red fast, +19.0 at 10/20 is yellow slow.
    public static func effectiveTier(
        deviationTenths: Int, tolerance: PaceTolerance, confirmed: PaceCoachTier?
    ) -> PaceCoachTier {
        let direction: MenuBarPace.Direction = deviationTenths < 0 ? .fast : .slow
        let magnitude = abs(deviationTenths)
        func classify(margin: Int) -> PaceCoachTier {
            if magnitude <= tolerance.greenLimit * 10 - margin { return .green }
            if magnitude <= tolerance.yellowLimit * 10 - margin { return .yellow(direction) }
            return .red(direction)
        }
        let raw = classify(margin: 0)
        guard let confirmed, raw.rank < confirmed.rank, confirmed.direction == direction || deviationTenths == 0 else {
            return raw
        }
        return classify(margin: hysteresisTenths(tolerance))
    }

    /// Advances `state` by one live reading and returns what happened, in order.
    public static func advance(
        _ state: inout PaceTierState?, with reading: PaceCoachReading, tolerance: PaceTolerance
    ) -> [PaceCoachDecision] {
        var decisions: [PaceCoachDecision] = []
        // M5: continuity is judged before eligibility, so an ineligible reading after a wake or
        // gap still breaks the candidate and a fresh confirmation span is required.
        if reading.breaksContinuity, var current = state, let candidate = current.candidate,
           reading.observedAt > current.lastObservedAt {
            decisions.append(.candidateDropped(candidate.tier, reason: .continuity))
            current.candidate = nil
            state = current
        }
        // M13/P1 (fix round 2): a new cycle the recorder confirmed ends the old state before
        // eligibility is checked, so an ineligible first reading of the cycle (Antigravity's
        // Available pool, no deadline) still closes it and the next prompt baselines afresh.
        if let current = state, let start = reading.newCycle {
            decisions.append(.cycleEnded(start: start, lastTier: current.confirmed, exhaustionObserved: current.exhaustionObserved))
            state = nil
        }
        guard let pace = reading.pace(tolerance), let deviation = pace.deviationTenths, let elapsed = reading.elapsed else {
            return decisions + [.ineligible]
        }

        guard var current = state else {
            let tier = effectiveTier(deviationTenths: deviation, tolerance: tolerance, confirmed: nil)
            state = PaceTierState(
                tolerance: tolerance, confirmed: tier, candidate: nil,
                stint: stint(for: tier, at: reading.observedAt, deviation: deviation, baseline: true),
                lastObservedAt: reading.observedAt, exhaustionObserved: false
            )
            decisions.append(.baselined(tier))
            observeExhaustion(reading, state: &state, decisions: &decisions)
            return decisions
        }
        guard reading.observedAt > current.lastObservedAt else { return decisions }

        if current.tolerance != tolerance {
            let tier = effectiveTier(deviationTenths: deviation, tolerance: tolerance, confirmed: nil)
            state = PaceTierState(
                tolerance: tolerance, confirmed: tier, candidate: nil,
                stint: stint(for: tier, at: reading.observedAt, deviation: deviation, baseline: true),
                lastObservedAt: reading.observedAt, exhaustionObserved: current.exhaustionObserved
            )
            decisions.append(.rebaselined(tier))
            observeExhaustion(reading, state: &state, decisions: &decisions)
            return decisions
        }

        let tier = effectiveTier(deviationTenths: deviation, tolerance: tolerance, confirmed: current.confirmed)
        let raw = effectiveTier(deviationTenths: deviation, tolerance: tolerance, confirmed: nil)
        if raw != tier, tier == current.confirmed {
            decisions.append(.heldByHysteresis(raw: raw, confirmed: tier))
        }
        if tier == current.confirmed {
            if let candidate = current.candidate {
                decisions.append(.candidateDropped(candidate.tier, reason: .superseded))
                current.candidate = nil
            }
        } else if var candidate = current.candidate, candidate.tier == tier {
            if reading.observedAt > candidate.lastObservedAt {
                candidate.observations += 1
                candidate.lastObservedAt = reading.observedAt
            }
            let span = reading.observedAt.timeIntervalSince(candidate.since)
            if candidate.observations >= 2, !(span < confirmationSpan(duration: reading.duration)) {
                decisions.append(.confirmed(from: current.confirmed, to: tier))
                let enteredRed = tier.rank == 2 && current.confirmed.rank < 2
                current.confirmed = tier
                current.candidate = nil
                // A stint lasts while the confirmed tier stays off pace on the same side.
                let continues = current.stint?.direction == tier.direction && tier.rank > 0
                if !continues, let closed = current.stint { decisions.append(.stintClosed(closed)) }
                current.stint = continues
                    ? current.stint
                    : stint(for: tier, at: reading.observedAt, deviation: deviation, baseline: false)
                // Entering red is an observed change even inside a stint adopted at a baseline.
                if enteredRed { current.stint?.isBaseline = false }
            } else {
                current.candidate = candidate
                decisions.append(.candidateHeld(tier, observations: candidate.observations))
            }
        } else {
            if let previous = current.candidate {
                decisions.append(.candidateDropped(previous.tier, reason: .superseded))
            }
            current.candidate = PaceTierState.Candidate(tier: tier, since: reading.observedAt,
                                          lastObservedAt: reading.observedAt, observations: 1)
            decisions.append(.candidateStarted(tier))
        }

        if var stint = current.stint {
            // M14 (fix round 2): the peak counts only deviations on the stint's own side.
            if (deviation < 0) == (stint.direction == .fast) {
                stint.peakDeviationTenths = max(stint.peakDeviationTenths, abs(deviation))
            }
            stint.reachedRed = stint.reachedRed || current.confirmed.rank == 2
            // R4: gates are re-evaluated on every live reading of the stint.
            for moment in openGates(confirmed: current.confirmed, elapsed: elapsed, usedPercent: reading.usedPercent)
            where !stint.isBaseline && !stint.openedGates.contains(moment) {
                stint.openedGates.insert(moment)
                decisions.append(.gateOpened(moment, elapsed: elapsed))
            }
            current.stint = stint
        }
        current.lastObservedAt = reading.observedAt
        state = current
        observeExhaustion(reading, state: &state, decisions: &decisions)
        return decisions
    }

    /// §3.2 time gates for the skeleton's moments, against the confirmed tier.
    static func openGates(confirmed: PaceCoachTier, elapsed: Double, usedPercent: Double) -> [PaceCoachMoment] {
        switch confirmed {
        case .red(.fast) where !(elapsed < 0.10):
            [.usingVeryFast]
        case .red(.slow) where !(elapsed < 0.50) && !(elapsed > 0.85) && !(usedPercent < 1):
            [.usingVerySlowly]
        default:
            []
        }
    }

    private static func stint(for tier: PaceCoachTier, at date: Date, deviation: Int, baseline: Bool) -> PaceTierState.Stint? {
        guard let direction = tier.direction else { return nil }
        return PaceTierState.Stint(direction: direction, startedAt: date, peakDeviationTenths: abs(deviation),
                                   reachedRed: tier.rank == 2, openedGates: [], isBaseline: baseline)
    }

    private static func observeExhaustion(
        _ reading: PaceCoachReading, state: inout PaceTierState?, decisions: inout [PaceCoachDecision]
    ) {
        guard reading.isLimited || !(reading.usedPercent < 100), state?.exhaustionObserved == false else { return }
        state?.exhaustionObserved = true
        decisions.append(.exhaustionObserved)
    }
}
