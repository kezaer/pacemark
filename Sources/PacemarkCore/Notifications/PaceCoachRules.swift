import Foundation

// P3/P4 package 2: the pure rules that turn one live reading of one limit into decision state
// (§3.1, §3.2, R3–R5). The tier machine says what happened; these rules say what is owed and
// whether an owed moment may be proposed now. Nothing here posts or stores.

/// The user's switches and scope as one evaluation reads them (§3.7). `revision` bumps on any
/// change of the switches, the scope, the account filter or the tolerance, so a proposal made
/// before a change is dropped at flush (R2).
public struct PaceCoachSettings: Sendable, Equatable {
    public var warningsEnabled: Bool
    public var praiseEnabled: Bool
    public var scope: Set<ReminderScope>
    public var excludedAccounts: Set<AccountKey>
    public var tolerance: PaceTolerance
    public var revision: UInt64

    public init(
        warningsEnabled: Bool, praiseEnabled: Bool, scope: Set<ReminderScope>, excludedAccounts: Set<AccountKey> = [],
        tolerance: PaceTolerance = .default, revision: UInt64 = 0
    ) {
        self.warningsEnabled = warningsEnabled
        self.praiseEnabled = praiseEnabled
        self.scope = scope
        self.excludedAccounts = excludedAccounts
        self.tolerance = tolerance
        self.revision = revision
    }

    public func isEnabled(_ category: PaceCoachCategory) -> Bool {
        switch category {
        case .warning: warningsEnabled
        case .praise: praiseEnabled
        }
    }

    /// Switch, Applies to and Accounts together.
    public func allows(_ moment: PaceCoachMoment, kind: WindowKind, slot: AccountKey) -> Bool {
        guard PaceCoachMoment.shipped.contains(moment), isEnabled(moment.category),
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

    /// Advances `record` by one live reading: new-cycle bookkeeping (R3), the tier machine
    /// (R4), then what is owed (R2, R5). Returns the tier machine's decisions.
    @discardableResult
    public static func advance(
        _ record: inout PaceCoachLimitRecord,
        with reading: PaceCoachReading,
        tolerance: PaceTolerance,
        evaluationGap: TimeInterval
    ) -> [PaceCoachDecision] {
        // A limit the coach did not evaluate for a while (a merged-away row, a hidden window)
        // gets the same continuity break as a recorder gap: its candidate needs a fresh span.
        var reading = reading
        if let last = record.tier?.lastObservedAt, reading.observedAt.timeIntervalSince(last) > evaluationGap {
            reading = reading.breakingContinuity()
        }
        if let start = reading.newCycle {
            beginCycle(&record, start: start, at: reading.observedAt)
        }
        record.cycleDeadline = reading.deadline ?? record.cycleDeadline
        record.duration = reading.duration
        record.lastEvaluatedAt = reading.observedAt

        var tier = record.tier
        let decisions = PaceTierMachine.advance(&tier, with: reading, tolerance: tolerance)
        record.tier = tier
        updateOwed(&record, decisions: decisions, reading: reading)
        return decisions
    }

    /// R3: a new cycle resets the per-cycle state. A mute lifts on refill evidence, or once the
    /// muted cycle's deadline has passed; a correction ("unknown" before that deadline) keeps it.
    static func beginCycle(_ record: inout PaceCoachLimitRecord, start: HistoryCycleStart, at date: Date) {
        if let mute = record.mute, mute.cycleIndex == record.cycleIndex {
            let deadlinePassed = mute.deadline.map { date > $0.addingTimeInterval(UseItUpLedger.cycleTolerance) } ?? false
            if start == .refill || deadlinePassed {
                record.mute = nil
            } else {
                record.mute = PaceCoachMute(cycleIndex: record.cycleIndex + 1, deadline: mute.deadline, mutedAt: mute.mutedAt)
            }
        }
        record.cycleIndex += 1
        record.veryFastDeliveries = []
        record.outOfQuotaDelivered = false
        record.deliveredInStint = [:]
        record.owed = []
    }

    /// R2: owed moments whose evidence the current reading no longer supports expire; new
    /// evidence adds owed moments. A baseline (first reading, new cycle, tolerance change) is
    /// adopted silently (R9): nothing it shows becomes owed.
    static func updateOwed(_ record: inout PaceCoachLimitRecord, decisions: [PaceCoachDecision], reading: PaceCoachReading) {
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

        record.owed.removeAll { owed in
            if ineligible { return true }
            switch owed.moment {
            case .usingVeryFast:
                return reading.breaksContinuity || confirmed != .red(.fast) || stint?.startedAt != owed.stintStartedAt
                    || exhausted || record.outOfQuotaDelivered
            case .outOfQuotaEarly:
                return !exhausted || elapsed > outOfQuotaLatestElapsed || record.outOfQuotaDelivered
            case .backOnPace:
                return confirmed != .green || exhausted
                    || !(reading.observedAt < owed.evidenceAt.addingTimeInterval(praiseLifetime))
            case .usingVerySlowly:
                return true
            }
        }
        guard !ineligible, !baseline else { return }

        for decision in decisions {
            switch decision {
            case .gateOpened(.usingVeryFast, _):
                guard let started = stint?.startedAt, record.deliveredInStint[.usingVeryFast] != started,
                      !exhausted, !record.outOfQuotaDelivered, !record.owes(.usingVeryFast, stint: started)
                else { continue }
                record.owed.append(PaceCoachOwed(moment: .usingVeryFast, stintStartedAt: started, evidenceAt: reading.observedAt))
            case .exhaustionObserved:
                guard !(elapsed > outOfQuotaLatestElapsed), !record.outOfQuotaDelivered,
                      !record.owes(.outOfQuotaEarly, stint: nil) else { continue }
                // W3 outranks W1: an exhausted limit is past "using very fast".
                record.owed.removeAll { $0.moment == .usingVeryFast }
                record.owed.append(PaceCoachOwed(moment: .outOfQuotaEarly, stintStartedAt: nil, evidenceAt: reading.observedAt))
            case .stintClosed(let closed):
                // R5: only a red stint earns praise, only on recovery into the green band (a
                // turn to the other side is not "back on pace"), and never while exhausted.
                guard closed.reachedRed, confirmed == .green, !exhausted,
                      record.deliveredInStint[.backOnPace] != closed.startedAt,
                      !record.owes(.backOnPace, stint: closed.startedAt)
                else { continue }
                record.owed.append(PaceCoachOwed(moment: .backOnPace, stintStartedAt: closed.startedAt,
                                                 evidenceAt: reading.observedAt, direction: closed.direction))
            default:
                continue
            }
        }
    }

    /// Whether an owed moment may be proposed now: §3.2 limits (W1 cooldown D/7 and two per
    /// cycle, W3 once per cycle, P2 once per stint and within its 6-hour life) and the mute.
    /// The switches and scope are the caller's (`PaceCoachSettings.allows`).
    public static func isProposable(_ owed: PaceCoachOwed, in record: PaceCoachLimitRecord, now: Date) -> Bool {
        guard !record.isMuted, record.owes(owed.moment, stint: owed.stintStartedAt) else { return false }
        switch owed.moment {
        case .usingVeryFast:
            guard record.veryFastDeliveries.count < veryFastPerCycle, !record.outOfQuotaDelivered else { return false }
            let cooldown = record.duration * veryFastCooldownShare
            return !(record.veryFastDeliveries.last.map { now < $0.addingTimeInterval(cooldown) } ?? false)
        case .outOfQuotaEarly:
            return !record.outOfQuotaDelivered
        case .backOnPace:
            return now < owed.evidenceAt.addingTimeInterval(praiseLifetime)
        case .usingVerySlowly:
            return false
        }
    }

    /// §3.2 precedence: the one moment a limit may propose in this evaluation.
    public static func strongest(_ owed: [PaceCoachOwed]) -> PaceCoachOwed? {
        owed.min { $0.moment.precedence < $1.moment.precedence }
    }

    /// KTD6/R2: what an accepted banner commits for one of its members.
    static func commitDelivery(_ record: inout PaceCoachLimitRecord, moment: PaceCoachMoment, stint: Date?, at date: Date) {
        record.owed.removeAll { $0.moment == moment && $0.stintStartedAt == stint }
        switch moment {
        case .usingVeryFast:
            record.veryFastDeliveries.append(date)
            if let stint { record.deliveredInStint[.usingVeryFast] = stint }
        case .outOfQuotaEarly:
            record.outOfQuotaDelivered = true
            record.owed.removeAll { $0.moment == .usingVeryFast }
        case .backOnPace:
            if let stint { record.deliveredInStint[.backOnPace] = stint }
        case .usingVerySlowly:
            break
        }
    }
}

extension PaceCoachReading {
    func breakingContinuity() -> PaceCoachReading {
        PaceCoachReading(
            observedAt: observedAt, remainingTenths: remainingTenths, deadline: deadline, duration: duration,
            behavior: behavior, resetPrecision: resetPrecision, isLimited: isLimited, breaksContinuity: true,
            newCycle: newCycle
        )
    }
}
