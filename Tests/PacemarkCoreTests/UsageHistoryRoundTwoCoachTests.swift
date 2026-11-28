import Foundation
import Testing
@testable import PacemarkCore

// PR #9 fix round 2: the evaluator items (M13/P1, M14) and L1, from Astra's probes. Each fails
// at runtime on d05f9ac.

@MainActor
struct UsageHistoryRoundTwoCoachTests {
    let tiers = PaceTierMachineTests()

    /// M13/P1 (probe `availableRefillClearsOldCoachCycle`): a recorder-confirmed new cycle ends
    /// the old state even when its reading is ineligible; the next prompt baselines.
    @Test func anIneligibleRefillReadingEndsTheOldCycle() {
        let start = UsageHistoryFormatTests.start
        var state: PaceTierState?
        _ = PaceTierMachine.advance(&state, with: .init(observedAt: start, usedPercent: 100,
                                                        deadline: start.addingTimeInterval(18_000), duration: 18_000),
                                    tolerance: .default)
        let available = PaceTierMachine.advance(&state, with: .init(observedAt: start.addingTimeInterval(20_000), usedPercent: 0,
                                                                     deadline: nil, duration: 18_000, newCycle: .refill),
                                                tolerance: .default)
        #expect(available.contains { if case .cycleEnded(.refill, _) = $0 { true } else { false } })
        let decisions = PaceTierMachine.advance(&state, with: .init(observedAt: start.addingTimeInterval(21_000), usedPercent: 1,
                                                                     deadline: start.addingTimeInterval(39_000), duration: 18_000),
                                                tolerance: .default)
        #expect(decisions.contains(.baselined(.green)))
        #expect(state?.exhaustionObserved == false)
    }

    /// M14 (probe `oppositeDeviationDoesNotInflateClosedFastPeak`): a stint's peak counts only
    /// deviations on its own side.
    @Test func anOppositeDeviationDoesNotInflateAStintsPeak() {
        let (_, decisions) = tiers.run([tiers.reading(5_040, d: 0), tiers.reading(5_041, d: -22), tiers.reading(5_075, d: -22),
                                        tiers.reading(5_080, d: 42), tiers.reading(5_115, d: 42)])
        let closed = decisions.joined().compactMap { if case .stintClosed(let stint) = $0 { stint } else { nil } }.first
        #expect(closed?.peakDeviationTenths == 220)
    }

    /// M14 (probe `rollingMeterAndCoachAgreeOnEligibility`): one rolling-window policy, shared.
    /// A rolling window has the meter's pace tier, on the meter and in the coach alike.
    @Test func theMeterAndTheCoachAgreeOnARollingWindow() throws {
        let time = Date(timeIntervalSince1970: 1_790_355_600)
        let window = UsageWindow(kind: .fiveHour, utilization: 80, resetSchedule: .scheduled(time.addingTimeInterval(16_000)),
                                 behavior: .rolling)
        let observation = try #require(HistoryObservation(window: window, capturedAt: time, fallback: time, effectiveInterval: 300))
        let coach = PaceCoachReading(observation: observation, outcome: .ignored)
        let meter = PaceEligibility.pace(for: window, now: time, paceTolerance: .default)?.tier
        #expect(meter != nil)
        #expect(meter == coach.pace(.default)?.tier)
    }

    /// L1 (probe `nonstandardWindowAllowsProjection`): a preserved non-standard Codex length
    /// projects a time to empty.
    @Test func aNonStandardWindowProjects() {
        let time = Date(timeIntervalSince1970: 1_790_355_600)
        let window = CodexWindowMapping.windows([CodexLimitBucket(
            label: nil, primary: .init(usedPercent: 75, windowSeconds: 129_600, resetsAt: time.addingTimeInterval(64_800)),
            secondary: nil
        )])[0]
        let pace = MenuBarPace(window: window, now: time)!
        #expect(PaceProjection(window: window, pace: pace, now: time)?.timeToEmpty == 21_600)
    }
}

