import Foundation
import Testing
@testable import PacemarkCore

struct MenuBarPaceTests {
    private let now = Date(timeIntervalSinceReferenceDate: 0)
    private let duration: TimeInterval = 18_000

    @Test func displayedDeviationBandsAreSymmetricAndInclusive() {
        checkBoundaries(.default, [69, 70, 71, 149, 150, 151])
        checkBoundaries(PaceTolerance(greenLimit: 3, yellowLimit: 8), [29, 30, 31, 79, 80, 81])
    }

    private func checkBoundaries(_ tolerance: PaceTolerance, _ boundaries: [Int]) {
        let severities: [UsageSeverity] = [.healthy, .healthy, .low, .low, .low, .critical]
        for (direction, sign) in [(MenuBarPace.Direction.fast, -1), (.slow, 1)] {
            for (magnitude, severity) in zip(boundaries, severities) {
                let delta = magnitude * sign
                let pace = makePace(used: 50 - Double(delta) / 10, elapsed: 0.5, tolerance: tolerance)
                #expect(pace?.deviationTenths == delta)
                #expect(pace?.direction == direction)
                #expect(pace?.tier?.severity == severity)
                #expect(pace?.tier?.direction == (severity == .healthy ? nil : direction))
                #expect(pace?.isOffPace == (severity != .healthy))
            }
        }
    }

    @Test func clampsAndKeepsTheEditedLimit() {
        typealias Limits = PaceTolerance.Limits
        #expect(Limits(greenLimit: .min, yellowLimit: .min) == Limits(greenLimit: 1, yellowLimit: 2))
        #expect(Limits(greenLimit: .max, yellowLimit: .max) == Limits(greenLimit: 30, yellowLimit: 50))
        #expect(Limits(greenLimit: 30, yellowLimit: 2) == Limits(greenLimit: 30, yellowLimit: 30))
        #expect(Limits.default.settingGreenLimit(20) == Limits(greenLimit: 20, yellowLimit: 20))
        #expect(Limits.default.settingGreenLimit(.max) == Limits(greenLimit: 30, yellowLimit: 30))
        #expect(Limits.default.settingYellowLimit(7) == Limits(greenLimit: 7, yellowLimit: 7))
        #expect(Limits.default.settingYellowLimit(.min) == Limits(greenLimit: 2, yellowLimit: 2))
    }

    @Test(arguments: zip([-181, -180, -61, -60, 0, 120, 121, 250, 251],
                         [PaceColors.Band.farBelow, .below, .below, .onPaceBelow, .onPaceBelow, .onPaceAbove, .above, .above, .farAbove]))
    func displayedDeviationUsesTheLimitsOnItsSide(delta: Int, band: PaceColors.Band) {
        let tolerance = DemoFixture.asymmetricPaceSettings.tolerance
        let pace = makePace(used: 50 - Double(delta) / 10, elapsed: 0.5, tolerance: tolerance)
        #expect(pace?.colorBand == band)
    }

    @Test func equalLimitsLeaveNoWarningBandOnThatSide() {
        let tolerance = PaceTolerance(below: .init(greenLimit: 10, yellowLimit: 10), above: .default)
        #expect(tolerance.tier(for: -100) == .onPace)
        #expect(tolerance.tier(for: -101) == .farOffPace(.fast))
        #expect(tolerance.tier(for: 101) == .offPace(.slow))
    }

    @Test func paceAppliesFromTheStartAndExhaustionUsesTheSameBands() {
        for (used, elapsed, tier) in [
            (0.0, 0.0, MenuBarPace.Tier.onPace), (7, 0, .onPace),
            (7.1, 0, .offPace(.fast)), (15.1, 0, .farOffPace(.fast)),
            (0, 0.12, .offPace(.slow)), (100, 0, .farOffPace(.fast)),
            (100, 0.5, .farOffPace(.fast)), (100, 0.85, .offPace(.fast)),
            (100, 0.97, .onPace), (100, 1, .onPace),
            (85, 0.99, .offPace(.slow)), (75, 0.99, .farOffPace(.slow))
        ] {
            #expect(makePace(used: used, elapsed: elapsed)?.tier == tier)
        }
    }

    private let tenPointTolerance = PaceTolerance(greenLimit: 10, yellowLimit: 20)

    @Test func decimalTiesUseTheOriginalUtilizationBeforeSubtracting() {
        // 89.95% used displays as 10.1% left, exactly ten points below 20.1%.
        let fast = makePace(used: 89.95, elapsed: 0.799, tolerance: tenPointTolerance)
        #expect(fast?.deviationTenths == -100)
        #expect(fast?.tier == .onPace)
        // 29.95% used displays as 70.1% left, just beyond the 20-point band.
        let slow = makePace(used: 29.95, elapsed: 0.5, tolerance: tenPointTolerance)
        #expect(slow?.deviationTenths == 201)
        #expect(slow?.tier == .farOffPace(.slow))
    }

    @Test func expectedBalanceRoundsBeforeTheDeviationIsClassified() {
        let kind = WindowKind.billingPeriod(label: "Fixture", duration: 20_000)
        let window = UsageWindow(kind: kind, utilization: 90,
                                 resetsAt: now.addingTimeInterval(4_010))
        let pace = MenuBarPace(window: window, now: now, paceTolerance: tenPointTolerance)
        // The pace line is 20.05% left, displayed as 20.1%. Against 10.0% left this is yellow.
        #expect(pace?.deviationTenths == -101)
        #expect(pace?.tier == .offPace(.fast))
    }

    @Test func scalesTimeBeforeDivisionAtTheTenPointBoundary() {
        let reset = now.addingTimeInterval(1_899)
        let fast = MenuBarPace(window: UsageWindow(kind: .fiveHour, utilization: 99.5, resetsAt: reset), now: now,
                               paceTolerance: tenPointTolerance)
        #expect(fast?.expectedRemaining == 1_899.0 / duration)
        #expect(fast?.deviationTenths == -101)
        #expect(fast?.tier == .offPace(.fast))

        let calm = MenuBarPace(window: UsageWindow(kind: .fiveHour, utilization: 79.4, resetsAt: reset), now: now,
                               paceTolerance: tenPointTolerance)
        #expect(calm?.deviationTenths == 100)
        #expect(calm?.tier == .onPace)
    }

    @Test func fractionInitializerPreservesUtilizationDecimalTies() {
        let pace = MenuBarPace(usedFraction: 0.1005, duration: duration,
                               reset: now.addingTimeInterval(duration), now: now, paceTolerance: tenPointTolerance)
        #expect(pace?.remaining == 1 - 0.1005)
        #expect(pace?.deviationTenths == -100)
        #expect(pace?.tier == .onPace)
    }

    private func makePace(used: Double, elapsed: Double, tolerance: PaceTolerance = .default) -> MenuBarPace? {
        MenuBarPace(window: UsageWindow(kind: .fiveHour, utilization: used,
                                       resetsAt: now.addingTimeInterval(duration * (1 - elapsed))), now: now,
                    paceTolerance: tolerance)
    }

    @Test func fillAndTickShareTheOpenClockwiseArc() throws {
        let layout = MenuBarRingLayout(requestedDiameter: 24, heightLimit: 39, ringWidth: 1,
                                       showsTick: true, labelWidth: 0, labelHeight: 0, logoScale: 0.70)
        let reset = now.addingTimeInterval(duration * 0.75)
        let pace = try #require(MenuBarPace(usedFraction: 0.25, duration: duration, reset: reset, now: now))
        let expected = try #require(pace.expectedRemaining)
        #expect(abs(layout.angle(at: 0) + 2 * .pi / 3) < 0.000_001)
        #expect(layout.angle(at: 0.5) == 0)
        #expect(abs(layout.angle(at: 1) - 2 * .pi / 3) < 0.000_001)
        #expect(abs(layout.angle(at: expected) - .pi / 3) < 0.000_001)
        #expect(layout.angle(at: -1) == layout.angle(at: 0))
        #expect(layout.angle(at: 2) == layout.angle(at: 1))
    }

    @Test func logoInkBoxKeepsClearOfTheArcAtEveryMenuBarScale() {
        let radii = [4.0, 5.5, 7.25, 9.25]
        let logoScales = [0.60, 0.70, 0.75, 0.80, 0.85]
        let providers: [ProviderID] = [.claude, .codex, .antigravity, .grok, .cursor, .copilot, .opencode]
        for provider in providers {
            for radius in radii {
                for scale in logoScales {
                    for offset in [0, radius / 2] {
                        let size = MenuBarGlyph.ringLogoSize(
                            of: .providerMark(provider), preferredSize: 2 * radius * scale,
                            innerRadius: radius, verticalOffset: offset)
                        let corner = hypot(size.width / 2, size.height / 2 + offset)
                        #expect(corner <= radius - 1.5 + 0.000_001)
                        #expect(size.width > 0)
                    }
                }
            }
        }

        let claude = MenuBarGlyph.ringLogoSize(of: .providerMark(.claude), preferredSize: 8, innerRadius: 9)
        let antigravity = MenuBarGlyph.ringLogoSize(of: .providerMark(.antigravity), preferredSize: 8, innerRadius: 9)
        #expect(claude.width == 8)
        #expect(abs(antigravity.width - 8 * 0.78) < 0.000_001)
        #expect(abs(antigravity.width / antigravity.height - PacemarkBrandMark.inkAspect(for: ProviderID.antigravity.raw)) < 0.000_001)

        let clamped = MenuBarGlyph.ringLogoSize(of: .providerMark(.claude), preferredSize: 20, innerRadius: 8)
        #expect(abs(hypot(clamped.width / 2, clamped.height / 2) - 6.5) < 0.000_001)
    }

    @Test func missingResetEvidenceLeavesSeverityFallback() {
        for unknownDuration in [nil, 0, .infinity] as [TimeInterval?] {
            let pace = MenuBarPace(usedFraction: 0.75, duration: unknownDuration, reset: now, now: now)
            #expect(pace?.tier == nil)
            #expect(pace?.expectedRemaining == nil)
            #expect(pace?.remaining == 0.25)
        }
        let missingReset = MenuBarPace(usedFraction: 0.75, duration: duration, reset: nil, now: now)
        #expect(missingReset?.tier == nil)
    }

    @Test func lowBalanceJustBeforeResetCanBeOnPace() {
        let window = UsageWindow(kind: .weekly, utilization: 95, resetsAt: now.addingTimeInterval(3600))
        #expect(MenuBarPace(window: window, now: now)?.tier == .onPace)
    }

    @Test func exhaustedBalanceWithoutPaceEvidenceUsesTheFixedBand() {
        let window = UsageWindow(kind: .weekly, utilization: 100, resetSchedule: .unresolved(.absent))
        let pace = MenuBarPace(window: window, now: now)
        #expect(pace?.tier == nil)
        #expect(pace?.deviationTenths == nil)
        #expect(pace?.direction == nil)
        #expect(UsageMeterReading(window: window).severity == .critical)
    }

    @Test func elapsedIsClampedAtBothEnds() {
        for (offset, expected) in [(-1.0, 0.0), (2 * duration, 1.0)] {
            let pace = MenuBarPace(usedFraction: 0.3, duration: duration,
                                   reset: now.addingTimeInterval(offset), now: now)
            #expect(pace?.expectedRemaining == expected)
        }
    }

    @Test func antigravityPoolsHavePaceForBothPeriods() {
        for (label, duration) in [
            ("Gemini 5h", 18_000.0), ("Other 5h", 18_000.0),
            ("Gemini weekly", 604_800.0), ("Other weekly", 604_800.0)
        ] {
            let window = UsageWindow(kind: .other(label), utilization: 55, resetsAt: now.addingTimeInterval(duration / 2))
            let pace = MenuBarPace(window: window, now: now)
            #expect(pace?.expectedRemaining == 0.5)
            #expect(pace?.tier == .onPace)
            #expect(pace?.expectedRemaining == 0.5)
        }
    }

    @Test(arguments: ["Current week (Fable)", "Weekly (Fable)", "Weekly (Sonnet)"])
    func claudeModelRowsUseTheirWeeklyDuration(label: String) throws {
        let reading = try #require(ClaudeUsageParser.parse("\(label): 55% used · resets Dec 2 at 10am").first)
        let reset = now.addingTimeInterval(302_400)
        for kind in [reading.kind, .other(label)] {
            #expect(MenuBarPace.duration(for: kind) == 604_800)
            let window = UsageWindow(kind: kind, utilization: reading.percentUsed, resetsAt: reset)
            let pace = try #require(MenuBarPace(window: window, now: now))
            #expect(pace.expectedRemaining == 0.5)
            #expect(pace.tier == .onPace)
            #expect(pace.expectedRemaining == 0.5)
        }
    }

    @Test func codexModelRowsUseTheirDeclaredPeriods() {
        let buckets = [CodexLimitBucket(
            label: "Codex Spark",
            primary: CodexLimitWindow(usedPercent: 55, windowSeconds: 604_800, resetsAt: now.addingTimeInterval(302_400)),
            secondary: CodexLimitWindow(usedPercent: 80, windowSeconds: 18_000, resetsAt: now.addingTimeInterval(9_000))
        )]
        let windows = CodexWindowMapping.windows(buckets)
        #expect(windows.map(\.kind) == [.other("Codex Spark Weekly"), .other("Codex Spark 5h")])
        #expect(windows.map { MenuBarPace(window: $0, now: now)?.expectedRemaining } == [0.5, 0.5])
        #expect(windows.map { MenuBarPace(window: $0, now: now)?.tier } == [.onPace, .farOffPace(.fast)])
    }

    @Test func usesTheShownWindowKindAndDeclaredBillingDuration() {
        let kinds: [(WindowKind, TimeInterval)] = [
            (.fiveHour, 18_000), (.weekly, 604_800), (.billingPeriod(label: "Billing", duration: 864_000), 864_000)
        ]
        for (kind, duration) in kinds {
            let window = UsageWindow(kind: kind, utilization: 65, resetsAt: now.addingTimeInterval(duration / 2))
            let pace = MenuBarPace(window: window, now: now)
            #expect(pace?.expectedRemaining == 0.5)
            #expect(pace?.tier == .offPace(.fast))
        }
        let unknown = UsageWindow(kind: .other("Pool"), utilization: 65, resetsAt: now)
        #expect(MenuBarPace(window: unknown, now: now)?.tier == nil)
        #expect(MenuBarPace.duration(for: .other("Codex Spark 6h")) == nil)
        #expect(MenuBarPace.duration(for: .other("10d")) == nil)
    }
}
