import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 §3.1 as replaced by R4: the pure per-limit tier machine.
struct PaceTierMachineTests {
    static let start = Date(timeIntervalSince1970: 1_798_934_400)
    static let week: TimeInterval = 7 * 86_400

    /// A weekly reading at `minutes` with deviation `d` points (negative: fast).
    func reading(
        _ minutes: Double, d: Double, duration: TimeInterval = week, breaks: Bool = false,
        newCycle: HistoryCycleStart? = nil, deadline: TimeInterval? = nil, used: Double? = nil
    ) -> PaceCoachReading {
        let observedAt = Self.start.addingTimeInterval(minutes * 60)
        let resetAt = Self.start.addingTimeInterval(deadline ?? duration)
        let elapsed = 1 - min(duration, max(0, resetAt.timeIntervalSince(observedAt))) / duration
        return PaceCoachReading(
            observedAt: observedAt, usedPercent: used ?? (elapsed * 100 - d), deadline: resetAt, duration: duration,
            breaksContinuity: breaks, newCycle: newCycle
        )
    }

    func run(_ readings: [PaceCoachReading], tolerance: PaceTolerance = .default) -> (PaceTierState?, [[PaceCoachDecision]]) {
        var state: PaceTierState?
        let decisions = readings.map { PaceTierMachine.advance(&state, with: $0, tolerance: tolerance) }
        return (state, decisions)
    }

    @Test func hIsTheSmallestOfTwoHalfTheGreenAndHalfTheYellowBand() {
        #expect(PaceTierMachine.hysteresisTenths(.default) == 20)
        #expect(PaceTierMachine.hysteresisTenths(PaceTolerance(greenLimit: 3, yellowLimit: 20)) == 15)
        #expect(PaceTierMachine.hysteresisTenths(PaceTolerance(greenLimit: 10, yellowLimit: 13)) == 15)
        // R4: the legal minimum tolerance, 1/2, gives h = 0.5.
        #expect(PaceTierMachine.hysteresisTenths(PaceTolerance(greenLimit: 1, yellowLimit: 2)) == 5)
    }

    @Test func theConfirmationSpanScalesWithTheWindow() {
        #expect(PaceTierMachine.confirmationSpan(duration: 18_000) == 240)
        #expect(PaceTierMachine.confirmationSpan(duration: 86_400) == 864)
        #expect(PaceTierMachine.confirmationSpan(duration: Self.week) == 1_800)
        #expect(PaceTierMachine.confirmationSpan(duration: 30 * 86_400) == 1_800)
    }

    /// Displayed-tenths boundaries are inclusive (PR #8): exactly G is still green.
    @Test func worseningUsesTheMetersInclusiveBoundary() {
        let tolerance = PaceTolerance.default
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -100, tolerance: tolerance, confirmed: .green) == .green)
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -101, tolerance: tolerance, confirmed: .green) == .yellow(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: 200, tolerance: tolerance, confirmed: .yellow(.slow)) == .yellow(.slow))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: 201, tolerance: tolerance, confirmed: .green) == .red(.slow))
    }

    /// R4: hysteresis applies to recovery only.
    @Test func recoveryNeedsHPastTheBoundary() {
        let tolerance = PaceTolerance.default
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -81, tolerance: tolerance, confirmed: .yellow(.fast)) == .yellow(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -80, tolerance: tolerance, confirmed: .yellow(.fast)) == .green)
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -181, tolerance: tolerance, confirmed: .red(.fast)) == .red(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -180, tolerance: tolerance, confirmed: .red(.fast)) == .yellow(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -50, tolerance: tolerance, confirmed: .red(.fast)) == .green)
    }

    @Test func theLegalOneTwoToleranceUsesHalfAPoint() {
        let tolerance = PaceTolerance(greenLimit: 1, yellowLimit: 2)
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -11, tolerance: tolerance, confirmed: .green) == .yellow(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -21, tolerance: tolerance, confirmed: .yellow(.fast)) == .red(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -16, tolerance: tolerance, confirmed: .red(.fast)) == .red(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -15, tolerance: tolerance, confirmed: .red(.fast)) == .yellow(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -6, tolerance: tolerance, confirmed: .yellow(.fast)) == .yellow(.fast))
        #expect(PaceTierMachine.effectiveTier(deviationTenths: -5, tolerance: tolerance, confirmed: .yellow(.fast)) == .green)

        let (state, decisions) = run([reading(1440, d: -1.5), reading(1500, d: -2.2), reading(1560, d: -2.3),
                                      reading(1620, d: -1.6), reading(1680, d: -1.4), reading(1740, d: -1.5)],
                                     tolerance: tolerance)
        #expect(decisions[2].contains(.confirmed(from: .yellow(.fast), to: .red(.fast))))
        #expect(decisions[3].contains(.heldByHysteresis(raw: .yellow(.fast), confirmed: .red(.fast))))
        #expect(decisions[5].contains(.confirmed(from: .red(.fast), to: .yellow(.fast))))
        #expect(state?.confirmed == .yellow(.fast))
    }

    @Test func theFirstReadingBaselinesSilently() {
        let (state, decisions) = run([reading(2880, d: -25)])
        #expect(decisions == [[.baselined(.red(.fast))]])
        #expect(state?.stint?.isBaseline == true)
    }

    /// R4: two distinct live observations spanning min(30 min, max(4 min, 1% of D)).
    @Test func aCandidateNeedsTwoObservationsAcrossTheSpan() {
        // Weekly: 30 minutes. 5-minute polls hold the candidate until the span is reached.
        let polls = stride(from: 0.0, through: 30, by: 5).map { reading(1440 + $0, d: -12) }
        let (state, decisions) = run([reading(1435, d: -5)] + polls)
        #expect(decisions[1] == [.candidateStarted(.yellow(.fast))])
        #expect(decisions[2] == [.candidateHeld(.yellow(.fast), observations: 2)])
        #expect(decisions[6] == [.candidateHeld(.yellow(.fast), observations: 6)])
        #expect(decisions[7] == [.confirmed(from: .green, to: .yellow(.fast))])
        #expect(state?.confirmed == .yellow(.fast))

        // 5-hour: 4 minutes, so two polls 5 minutes apart confirm.
        let (fiveHour, short) = run([reading(60, d: -5, duration: 18_000), reading(65, d: -12, duration: 18_000),
                                     reading(70, d: -12, duration: 18_000)])
        #expect(short[2] == [.confirmed(from: .green, to: .yellow(.fast))])
        #expect(fiveHour?.confirmed == .yellow(.fast))
    }

    @Test func oneObservationNeverConfirmsHoweverLongAgoTheCandidateStarted() {
        let (state, decisions) = run([reading(1440, d: -5), reading(1500, d: -12)])
        #expect(decisions[1] == [.candidateStarted(.yellow(.fast))])
        #expect(state?.confirmed == .green)
    }

    @Test func returningToTheConfirmedTierDropsTheCandidate() {
        let (state, decisions) = run([reading(1440, d: -5), reading(1445, d: -12), reading(1450, d: -9)])
        #expect(decisions[2] == [.candidateDropped(.yellow(.fast), reason: .superseded)])
        #expect(state?.candidate == nil)
    }

    /// R4: a wake or a gap breaks the candidate; the reading after it starts a new one.
    @Test func aContinuityBreakDropsTheCandidate() {
        let (state, decisions) = run([reading(1440, d: -5), reading(1445, d: -12),
                                      reading(1500, d: -12, breaks: true), reading(1505, d: -12)])
        #expect(decisions[2] == [.candidateDropped(.yellow(.fast), reason: .continuity), .candidateStarted(.yellow(.fast))])
        #expect(decisions[3] == [.candidateHeld(.yellow(.fast), observations: 2)])
        #expect(state?.confirmed == .green)
    }

    @Test func aToleranceChangeRebaselinesSilently() {
        let (state, decisions) = run([reading(1440, d: -5), reading(1445, d: -12)])
        var current = state
        let next = PaceTierMachine.advance(&current, with: reading(1450, d: -12),
                                           tolerance: PaceTolerance(greenLimit: 15, yellowLimit: 25))
        #expect(decisions[1] == [.candidateStarted(.yellow(.fast))])
        #expect(next == [.rebaselined(.green)])
        #expect(current?.candidate == nil)
        #expect(current?.tolerance == PaceTolerance(greenLimit: 15, yellowLimit: 25))
    }

    @Test func aNewCycleEndsTheOldStateAndBaselines() {
        let (state, decisions) = run([
            reading(1440, d: -25), reading(1500, d: -25),
            reading(7 * 1440 + 5, d: 0, newCycle: .refill, deadline: 2 * Self.week),
        ])
        #expect(decisions[2] == [.cycleEnded(start: .refill, lastTier: .red(.fast)), .baselined(.green)])
        #expect(state?.stint == nil)
    }

    /// R4: W2 entered at e = 0.25 opens when e first reaches 0.50, if still red.
    @Test func timeGatesAreReevaluatedOnEveryReading() {
        var readings = [reading(0.24 * Self.week / 60, d: 15), reading(0.25 * Self.week / 60, d: 21),
                        reading(0.25 * Self.week / 60 + 60, d: 22)]
        readings += [0.40, 0.49, 0.50, 0.60].map { reading($0 * Self.week / 60, d: 25) }
        let (state, decisions) = run(readings)
        #expect(decisions[2].contains(.confirmed(from: .yellow(.slow), to: .red(.slow))) || decisions[2].contains(.confirmed(from: .green, to: .red(.slow))))
        #expect(!decisions[3].contains { if case .gateOpened = $0 { true } else { false } })
        #expect(!decisions[4].contains { if case .gateOpened = $0 { true } else { false } })
        #expect(decisions[5] == [.gateOpened(.usingVerySlowly, elapsed: 0.5)])
        #expect(decisions[6].isEmpty)
        #expect(state?.stint?.openedGates == ["W2"])
    }

    @Test func w1OpensFromTenPercentElapsed() {
        let early = 0.05 * Self.week / 60
        let (_, decisions) = run([reading(early - 60, d: -25), reading(early, d: -25)] + [0.06, 0.09, 0.10].map {
            reading($0 * Self.week / 60, d: -25)
        })
        // The first reading baselines red: a state that already existed opens no gate.
        #expect(decisions.joined().filter { if case .gateOpened = $0 { true } else { false } }.isEmpty)

        let (_, entered) = run([reading(0.05 * Self.week / 60, d: -5)] + [0.06, 0.07, 0.09, 0.10].map {
            reading($0 * Self.week / 60, d: -25)
        })
        #expect(entered[2].contains(.confirmed(from: .green, to: .red(.fast))))
        #expect(entered[4] == [.gateOpened(.usingVeryFast, elapsed: 0.1)])
    }

    /// §3.2: idle accounts are never W2.
    @Test func anIdleAccountNeverOpensW2() {
        let readings = [0.10, 0.30, 0.31, 0.50, 0.60, 0.80].map { reading($0 * Self.week / 60, d: 0, used: 0) }
        let (state, decisions) = run(readings)
        #expect(state?.confirmed == .red(.slow))
        #expect(decisions.joined().filter { if case .gateOpened = $0 { true } else { false } }.isEmpty)
    }

    @Test func exhaustionIsObservedOnce() {
        let (state, decisions) = run([reading(1440, d: 0, used: 100), reading(1445, d: 0, used: 100)])
        #expect(decisions[0].contains(.exhaustionObserved))
        #expect(!decisions[1].contains(.exhaustionObserved))
        #expect(state?.exhaustionObserved == true)
    }

    @Test func rollingAndDeadlineLessReadingsAreIneligible() {
        var state: PaceTierState?
        let rolling = PaceCoachReading(observedAt: Self.start, usedPercent: 10, deadline: Self.start.addingTimeInterval(18_000),
                                       duration: 18_000, behavior: .rolling)
        #expect(PaceTierMachine.advance(&state, with: rolling, tolerance: .default) == [.ineligible])
        let unknown = PaceCoachReading(observedAt: Self.start, usedPercent: 10, deadline: nil, duration: 18_000)
        #expect(PaceTierMachine.advance(&state, with: unknown, tolerance: .default) == [.ineligible])
        #expect(state == nil)
    }
}
