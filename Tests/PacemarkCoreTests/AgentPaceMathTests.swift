import Foundation
import Testing
@testable import PacemarkCore

struct AgentPaceMathTests {
    private let observed = Date(timeIntervalSince1970: 1_800_000_000)
    private let week: TimeInterval = 604_800

    @Test func exactTenPercentHasPaceAndAnEarlierReadingDoesNot() {
        #expect(AgentPaceMath.pace(usedPercent: 10, duration: week,
                                  reset: observed.addingTimeInterval(0.90 * week), at: observed) == 1)
        #expect(AgentPaceMath.pace(usedPercent: 10, duration: week,
                                  reset: observed.addingTimeInterval(0.901 * week), at: observed) == nil)
    }

    @Test func unknownTimingAndExhaustionHaveNoPace() {
        let reset = observed.addingTimeInterval(week / 2)
        #expect(AgentPaceMath.pace(usedPercent: 10, duration: nil, reset: reset, at: observed) == nil)
        #expect(AgentPaceMath.pace(usedPercent: 10, duration: week, reset: nil, at: observed) == nil)
        #expect(AgentPaceMath.pace(usedPercent: 100, duration: week, reset: reset, at: observed) == nil)
        #expect(AgentPaceMath.pace(usedPercent: 0, duration: week, reset: reset, at: observed) == 0)
        #expect(AgentPaceMath.pace(usedPercent: 40, duration: week, reset: observed, at: observed) == nil)

        let limited = UsageWindow(kind: .weekly, utilization: 72, resetSchedule: .scheduled(reset), isLimited: true)
        #expect(AgentPaceMath.mainPace(window: limited, at: observed, now: observed) == nil)
        #expect(AgentPaceMath.exhausted(limited))
    }

    @Test func declaredDurationTakesPrecedenceOverTheLabel() throws {
        let month: TimeInterval = 30 * 86_400
        let reset = observed.addingTimeInterval(3 * 86_400)
        let weekly = UsageWindow(kind: .weekly, utilization: 40, resetSchedule: .scheduled(reset))
        let monthly = UsageWindow(kind: .billingPeriod(label: "Monthly", duration: month),
                                  utilization: 40, resetSchedule: .scheduled(reset))
        let declared = UsageWindow(kind: .weekly, utilization: 40, resetSchedule: .scheduled(reset),
                                   declaredDuration: month)
        let weeklyPace = try #require(AgentPaceMath.mainPace(window: weekly, at: observed, now: observed))
        let monthlyPace = try #require(AgentPaceMath.mainPace(window: monthly, at: observed, now: observed))
        #expect(AgentPaceMath.rounded(weeklyPace) == 0.50)
        #expect(AgentPaceMath.rounded(monthlyPace) == 0.07)
        #expect(AgentPaceMath.mainPace(window: declared, at: observed, now: observed) == monthlyPace)
        #expect(AgentPaceMath.mainPace(window: declared, at: observed, now: reset) == nil)
    }

    @Test func scheduledFiveHourForecastUsesItsOwnObservationAndRoundsUp() {
        let reset = observed.addingTimeInterval(4 * 3600)
        let window = UsageWindow(kind: .fiveHour, utilization: 60, resetSchedule: .scheduled(reset),
                                 observedAt: observed)
        #expect(AgentPaceMath.fiveHour(window: window, capturedAt: observed.addingTimeInterval(1200),
                                      now: observed.addingTimeInterval(901)) == .runsOut(minutes: 25))
        #expect(AgentPaceMath.fiveHour(window: window, now: observed.addingTimeInterval(3000)) == .runsOut(minutes: 0))
        #expect(AgentPaceMath.fiveHour(window: window, now: reset) == nil)

        let onPace = UsageWindow(kind: .fiveHour, utilization: 20, resetSchedule: .scheduled(reset),
                                 observedAt: observed)
        #expect(AgentPaceMath.fiveHour(window: onPace, now: observed) == nil)
        let early = UsageWindow(kind: .fiveHour, utilization: 99, resetSchedule: .scheduled(reset),
                                observedAt: reset.addingTimeInterval(-17_990))
        #expect(AgentPaceMath.fiveHour(window: early, now: observed) == nil)
    }

    @Test func rollingFiveHourOnlyReportsExhaustionWithAFutureReset() {
        let reset = observed.addingTimeInterval(3600)
        let rolling = UsageWindow(kind: .fiveHour, utilization: 90, resetSchedule: .scheduled(reset),
                                  observedAt: observed, behavior: .rolling)
        let limited = UsageWindow(kind: .fiveHour, utilization: 90, resetSchedule: .scheduled(reset),
                                  isLimited: true, behavior: .rolling)
        #expect(AgentPaceMath.fiveHour(window: rolling, now: observed) == nil)
        #expect(AgentPaceMath.fiveHour(window: limited, now: observed) == .exhausted(until: reset))
        #expect(AgentPaceMath.fiveHour(window: limited, now: reset) == nil)
    }
}
