import Foundation

// P3/P4 package 2: the pure rules that turn one live reading of one limit into decision state
// (§3.1, §3.2, R3–R5). The tier machine says what happened; these rules say what is owed and
// whether an owed moment may be proposed now. Nothing here posts or stores.

/// The user's switches and scope as one evaluation reads them (§3.7). `revision` bumps on any
/// change of the switches, the scope, the account filter or the tolerance, so a proposal made
/// before a change is dropped at flush (R2).
public struct PaceCoachSettings: Sendable, Equatable {
    public var warningsEnabled: Bool
    public var underPaceEnabled: Bool
    public var praiseEnabled: Bool
    public var scope: Set<ReminderScope>
    public var excludedAccounts: Set<AccountKey>
    public var tolerance: PaceTolerance
    public var revision: UInt64

    public init(
        warningsEnabled: Bool, underPaceEnabled: Bool = true, praiseEnabled: Bool,
        scope: Set<ReminderScope>, excludedAccounts: Set<AccountKey> = [],
        tolerance: PaceTolerance = .default, revision: UInt64 = 0
    ) {
        self.warningsEnabled = warningsEnabled
        self.underPaceEnabled = underPaceEnabled
        self.praiseEnabled = praiseEnabled
        self.scope = scope
        self.excludedAccounts = excludedAccounts
        self.tolerance = tolerance
        self.revision = revision
    }

    /// N2: delivery switches apply independently of the category caps.
    public func isEnabled(_ moment: PaceCoachMoment) -> Bool {
        switch moment {
        case .usingVeryFast, .outOfQuotaEarly: warningsEnabled
        case .usingVerySlowly: underPaceEnabled
        case .backOnPace: praiseEnabled
        }
    }

    /// Switch, Applies to and Accounts together.
    public func allows(_ moment: PaceCoachMoment, kind: WindowKind, slot: AccountKey) -> Bool {
        guard PaceCoachMoment.shipped.contains(moment), isEnabled(moment),
              !excludedAccounts.contains(slot),
              let family = UseItUpEvaluator.scope(for: kind, providerID: slot.providerID)
        else { return false }
        return scope.contains(family)
    }
}

public enum PaceCoachRules {
    /// §3.5: praise expires 6 hours after its confirming reading.
    public static let praiseLifetime: TimeInterval = 6 * 3_600
    /// §3.2: W1 at most twice per cycle, D/7 apart.
    public static let veryFastPerCycle = 2
    public static let veryFastCooldownShare = 1.0 / 7
    /// §3.2: W1 opens at e ≥ 0.10 (the tier machine's gate); W3 needs e ≤ 0.90.
    public static let outOfQuotaLatestElapsed = 0.90

    /// Advances `record` by one live reading: new-cycle bookkeeping (R3, A4), the tier machine
    /// (R4), then what is owed (R2, R5). Returns the tier machine's decisions.
    ///
    /// Fix round 2 (H2): the coach's cycle is keyed on the window's deadline and refill
    /// evidence, never on the history series it was recorded in (a series recreated by Forget
    /// History is not a new quota cycle). The recorder's refill is honoured; otherwise only a
    /// deadline that moved on by about a window or more begins a cycle.
    @discardableResult
    public static func advance(
        _ record: inout PaceCoachLimitRecord,
        with reading: PaceCoachReading,
        tolerance: PaceTolerance,
        evaluationGap: TimeInterval
    ) -> [PaceCoachDecision] {
        var reading = reading
        // A limit the coach did not evaluate for a while (a merged-away row, a hidden window)
        // gets the same continuity break as a recorder gap: its candidate needs a fresh span.
        if let last = record.tier?.lastObservedAt, reading.observedAt.timeIntervalSince(last) > evaluationGap {
            reading = reading.with(breaksContinuity: true)
        }
        let start = cycleChange(record, deadline: reading.deadline, duration: reading.duration,
                                precision: reading.resetPrecision, recorder: reading.newCycle, deadlineRefills: false)
        reading = reading.with(newCycle: start)
        if let start {
            beginCycle(&record, start: start)
            record.cycleDeadline = reading.deadline
        } else if let deadline = reading.deadline {
            // A correction or jitter stays in the cycle and adopts the new deadline.
            record.cycleDeadline = deadline
        }
        record.duration = reading.duration
        record.lastEvaluatedAt = reading.observedAt

        var tier = record.tier
        let decisions = PaceTierMachine.advance(&tier, with: reading, tolerance: tolerance)
        // M3 (fix round 2): "exhausted at some point this cycle" survives a silent rebaseline.
        if record.exhaustedThisCycle, tier?.exhaustionObserved == false { tier?.exhaustionObserved = true }
        record.tier = tier
        if reading.isLimited || reading.remainingTenths == 0, reading.pace(tolerance) != nil {
            record.exhaustedThisCycle = true
        }
        updateOwed(&record, decisions: decisions, reading: reading, tolerance: tolerance)
        return decisions
    }

    /// H2: whether a reading's deadline begins a new coach cycle, and how. The recorder's
    /// refill (value fell, deadline moved on) always does. Otherwise a deadline within the
    /// cycle tolerance, or one that moved by less than a window (a correction), stays in the
    /// cycle; one that moved on by about a window counts as a refill only when
    /// `deadlineRefills` (a hidden row's history, reconciled), else as an unknown cycle, as
    /// does a skip of several windows.
    static func cycleChange(
        _ record: PaceCoachLimitRecord, deadline: Date?, duration: TimeInterval, precision: ResetPrecision,
        recorder: HistoryCycleStart?, deadlineRefills: Bool
    ) -> HistoryCycleStart? {
        if recorder == .refill { return .refill }
        guard let old = record.cycleDeadline, let new = deadline, duration > 0 else { return nil }
        let delta = new.timeIntervalSince(old)
        let sameCycle = UseItUpLedger.cycleTolerance + precision.slack
        let refill = TimeInterval(HistoryLimits.refillTolerance(duration: Int64(duration), precision: precision))
        guard delta > sameCycle, !(delta < duration - refill) else { return nil }
        if deadlineRefills, !(abs(delta - duration) > refill) { return .refill }
        return .unknown
    }

    /// Fix round 3 (H2, M3): one recorded observation of a row that is not evaluated (merged
    /// away). The recorder's own transition decides: its refill begins a cycle and lifts the
    /// mute exactly once; a correction stays in the cycle; a deadline that moved on by a window
    /// or more without a refill is an unknown cycle (mute kept). Exhaustion seen while hidden is
    /// kept for the cycle. No tier machine runs and nothing becomes owed.
    public static func observeHidden(_ record: inout PaceCoachLimitRecord, reading: PaceCoachReading) {
        if let start = cycleChange(record, deadline: reading.deadline, duration: reading.duration,
                                   precision: reading.resetPrecision, recorder: reading.newCycle, deadlineRefills: false) {
            beginCycle(&record, start: start)
            record.cycleDeadline = reading.deadline
        } else if let deadline = reading.deadline {
            record.cycleDeadline = deadline
        }
        if reading.isLimited || reading.remainingTenths == 0 { record.exhaustedThisCycle = true }
        record.duration = reading.duration
        record.tier = nil
        record.owed = []
    }

    /// A4: a row that comes back from a merge starts from a silent baseline. Its cycle facts are
    /// already current (`observeHidden`); a deadline that moved on by a window or more without a
    /// recorded refill is an unknown cycle, never a refill (H2).
    public static func reconcile(
        _ record: inout PaceCoachLimitRecord, deadline: Date?, duration: TimeInterval, precision: ResetPrecision,
        sawExhaustion: Bool
    ) {
        if let start = cycleChange(record, deadline: deadline, duration: duration, precision: precision,
                                   recorder: nil, deadlineRefills: false) {
            beginCycle(&record, start: start)
        }
        if let deadline { record.cycleDeadline = deadline }
        if sawExhaustion { record.exhaustedThisCycle = true }
        record.tier = nil
        record.owed = []
    }

    /// R3: a new cycle resets the per-cycle state. Fix round 1 (M2): a mute lifts only on
    /// confirmed refill evidence; a correction or a skipped cycle carries it forward. Fix round 2
    /// (P1): the previous cycle's end is cleared too; the tier machine records it again only
    /// when it had state to end.
    static func beginCycle(_ record: inout PaceCoachLimitRecord, start: HistoryCycleStart) {
        if let mute = record.mute, mute.cycleIndex == record.cycleIndex {
            record.mute = start == .refill
                ? nil
                : PaceCoachMute(cycleIndex: record.cycleIndex + 1, deadline: mute.deadline, mutedAt: mute.mutedAt)
        } else {
            record.mute = nil
        }
        record.cycleIndex += 1
        record.cycleDeliveries = [:]
        record.unknownDeliveries = [:]
        record.deliveredInStint = [:]
        record.owed = []
        record.exhaustionArmed = false
        record.exhaustedThisCycle = false
        record.previousCycle = nil
    }

    /// R2: owed moments whose evidence the current reading no longer supports expire; new
    /// evidence adds owed moments. A baseline (first reading, new cycle, tolerance change) is
    /// adopted silently (R9): it clears what was owed before and nothing it shows becomes owed.
    static func updateOwed(
        _ record: inout PaceCoachLimitRecord, decisions: [PaceCoachDecision], reading: PaceCoachReading,
        tolerance: PaceTolerance
    ) {
        // N3: a cycle end is recorded before any early return.
        for case .cycleEnded(let start, let lastTier, let exhausted) in decisions {
            record.previousCycle = PaceCoachCycleEnd(start: start, lastTier: lastTier, exhaustionObserved: exhausted)
        }
        let ineligible = decisions.contains(.ineligible)
        let baseline = decisions.contains { decision in
            switch decision {
            case .baselined, .rebaselined: true
            default: false
            }
        }
        let exhausted = reading.isLimited || reading.remainingTenths == 0
        let elapsed = reading.elapsed ?? 1
        let confirmed = record.tier?.confirmed
        let stint = record.tier?.stint
        let deviation = reading.pace(tolerance)?.deviationTenths

        if baseline {
            // M1: an exhaustion that already existed at the baseline stays silent; quota seen
            // left since then re-arms W3.
            record.owed = []
            record.exhaustionArmed = !exhausted
            return
        }
        let quotaDelivered = record.outOfQuotaDelivered
        let underPaceDelivered = record.underPaceDelivered
        record.owed.removeAll { owed in
            if ineligible { return true }
            switch owed.moment {
            case .usingVeryFast:
                return reading.breaksContinuity || confirmed != .red(.fast) || stint?.startedAt != owed.stintStartedAt
                    || exhausted || quotaDelivered
            case .outOfQuotaEarly:
                return !exhausted || elapsed > outOfQuotaLatestElapsed || quotaDelivered
            case .backOnPace:
                return confirmed != .green || exhausted
                    || !(reading.observedAt < owed.evidenceAt.addingTimeInterval(praiseLifetime))
            case .usingVerySlowly:
                return reading.breaksContinuity || confirmed != .red(.slow) || exhausted || underPaceDelivered
            }
        }
        guard !ineligible else { return }
        if !exhausted { record.exhaustionArmed = true }

        // M1: W3 follows the current reading, so a rejected W3 followed by 100 → 99 → 100
        // is owed again on the fresh exhaustion.
        if exhausted, record.exhaustionArmed, !(elapsed > outOfQuotaLatestElapsed), !record.outOfQuotaDelivered,
           !record.owes(.outOfQuotaEarly, stint: nil) {
            // W3 outranks W1: an exhausted limit is past "using very fast".
            record.owed.removeAll { $0.moment == .usingVeryFast }
            record.owed.append(PaceCoachOwed(moment: .outOfQuotaEarly, stintStartedAt: nil, evidenceAt: reading.observedAt))
        }

        for decision in decisions {
            switch decision {
            case .gateOpened(.usingVeryFast, _):
                guard let started = stint?.startedAt, record.deliveredInStint[.usingVeryFast] != started,
                      !exhausted, !record.outOfQuotaDelivered, !record.owes(.usingVeryFast, stint: started)
                else { continue }
                record.owed.append(PaceCoachOwed(moment: .usingVeryFast, stintStartedAt: started, evidenceAt: reading.observedAt))
            case .stintClosed(let closed):
                // R5 / M3: only a red stint earns praise, only on recovery into the green band
                // from the stint's own side (zero allowed), and never while exhausted.
                let sameSide = deviation.map { closed.direction == .fast ? !($0 > 0) : !($0 < 0) } ?? false
                guard closed.reachedRed, confirmed == .green, sameSide, !exhausted,
                      record.deliveredInStint[.backOnPace] != closed.startedAt,
                      !record.owes(.backOnPace, stint: closed.startedAt)
                else { continue }
                record.owed.append(PaceCoachOwed(moment: .backOnPace, stintStartedAt: closed.startedAt,
                                                 evidenceAt: reading.observedAt, direction: closed.direction))
            default:
                continue
            }
        }
        // A previous build may already have opened the slow gate without delivering it.
        if confirmed == .red(.slow), stint?.openedGates.contains(.usingVerySlowly) == true,
           !exhausted, !underPaceDelivered, !record.owes(.usingVerySlowly, stint: nil),
           !reading.breaksContinuity || decisions.contains(.gateOpened(.usingVerySlowly, elapsed: elapsed)) {
            record.owed.append(PaceCoachOwed(moment: .usingVerySlowly, stintStartedAt: nil, evidenceAt: reading.observedAt))
        }
    }

    /// Whether an owed moment may be proposed now: §3.2 limits (W1 cooldown D/7 and two per
    /// cycle, W3 once per cycle, P2 once per stint and within its 6-hour life) and the mute.
    /// `reservedVeryFast` are W1 banners for this limit still in flight (A6): they count against
    /// the cooldown and the per-cycle allowance until they are accepted or rejected.
    /// The switches and scope are the caller's (`PaceCoachSettings.allows`).
    public static func isProposable(
        _ owed: PaceCoachOwed, in record: PaceCoachLimitRecord, now: Date, reservedVeryFast: [Date] = []
    ) -> Bool {
        guard !record.isMuted, record.owes(owed.moment, stint: owed.stintStartedAt) else { return false }
        switch owed.moment {
        case .usingVeryFast:
            let deliveries = (record.veryFastDeliveries + reservedVeryFast).sorted { $0 < $1 }
            guard deliveries.count < veryFastPerCycle, !record.outOfQuotaDelivered else { return false }
            let cooldown = record.duration * veryFastCooldownShare
            return !(deliveries.last.map { now < $0.addingTimeInterval(cooldown) } ?? false)
        case .outOfQuotaEarly:
            return !record.outOfQuotaDelivered
        case .backOnPace:
            return now < owed.evidenceAt.addingTimeInterval(praiseLifetime)
        case .usingVerySlowly:
            return !record.underPaceDelivered
        }
    }

    /// Fix round 2 (H1): whether `moment` is still true of the CURRENT reading at `now`, the
    /// flush's clock: W3 needs the window still empty, at most 90% through and before its
    /// reset; W1 needs it still very fast (with the confirmed side's hysteresis) and not empty;
    /// P2 needs it on pace and not empty. Never after the reset.
    public static func holds(_ moment: PaceCoachMoment, current: PaceCoachReading, at now: Date, tolerance: PaceTolerance) -> Bool {
        let reading = current.at(now)
        guard let deadline = reading.deadline, deadline > now, let elapsed = reading.elapsed else { return false }
        let exhausted = reading.isLimited || reading.remainingTenths == 0
        switch moment {
        case .outOfQuotaEarly:
            return exhausted && !(elapsed > outOfQuotaLatestElapsed)
        case .usingVeryFast:
            guard !exhausted, !(elapsed < 0.10), let deviation = reading.pace(tolerance)?.deviationTenths else { return false }
            return PaceTierMachine.effectiveTier(deviationTenths: deviation, tolerance: tolerance, confirmed: .red(.fast)) == .red(.fast)
        case .backOnPace:
            guard !exhausted, let deviation = reading.pace(tolerance)?.deviationTenths else { return false }
            return PaceTierMachine.effectiveTier(deviationTenths: deviation, tolerance: tolerance, confirmed: .green) == .green
        case .usingVerySlowly:
            guard !exhausted, !(elapsed < PaceTierMachine.underPaceEarliestElapsed),
                  let deviation = reading.pace(tolerance)?.deviationTenths
            else { return false }
            return PaceTierMachine.effectiveTier(deviationTenths: deviation, tolerance: tolerance, confirmed: .red(.slow)) == .red(.slow)
        }
    }

    /// §3.2 precedence: the one moment a limit may propose in this evaluation.
    public static func strongest(_ owed: [PaceCoachOwed]) -> PaceCoachOwed? {
        owed.min { $0.moment.precedence < $1.moment.precedence }
    }

    /// KTD6/R2: what an accepted banner commits for one of its members.
    static func commitDelivery(_ record: inout PaceCoachLimitRecord, moment: PaceCoachMoment, stint: Date?, at date: Date) {
        record.owed.removeAll { $0.moment == moment && $0.stintStartedAt == stint }
        record.cycleDeliveries[moment, default: []].append(date)
        switch moment {
        case .usingVeryFast, .backOnPace:
            if let stint { record.deliveredInStint[moment] = stint }
        case .outOfQuotaEarly:
            record.owed.removeAll { $0.moment == .usingVeryFast }
        case .usingVerySlowly:
            break
        }
    }
}

extension PaceCoachReading {
    func with(breaksContinuity: Bool) -> PaceCoachReading {
        PaceCoachReading(
            observedAt: observedAt, remainingTenths: remainingTenths, deadline: deadline, duration: duration,
            behavior: behavior, resetPrecision: resetPrecision, isLimited: isLimited, breaksContinuity: breaksContinuity,
            newCycle: newCycle
        )
    }

    /// The same values, observed at `date` (H1: the flush's clock decides elapsed and pace).
    func at(_ date: Date) -> PaceCoachReading {
        PaceCoachReading(
            observedAt: date, remainingTenths: remainingTenths, deadline: deadline, duration: duration,
            behavior: behavior, resetPrecision: resetPrecision, isLimited: isLimited, breaksContinuity: breaksContinuity,
            newCycle: newCycle
        )
    }

    func with(newCycle: HistoryCycleStart?) -> PaceCoachReading {
        PaceCoachReading(
            observedAt: observedAt, remainingTenths: remainingTenths, deadline: deadline, duration: duration,
            behavior: behavior, resetPrecision: resetPrecision, isLimited: isLimited, breaksContinuity: breaksContinuity,
            newCycle: newCycle
        )
    }
}
