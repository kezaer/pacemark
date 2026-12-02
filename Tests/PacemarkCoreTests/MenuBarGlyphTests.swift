import Foundation
import Testing
@testable import PacemarkCore

struct MenuBarGlyphTests {
    @Test func badgesAreShortAndKeepTrailingSubscriptionNumbers() {
        #expect(MenuBarAccountBadge.defaultBadge(for: "Pro100", index: 0) == "100")
        #expect(MenuBarAccountBadge.defaultBadge(for: "Pro200", index: 1) == "200")
        #expect(MenuBarAccountBadge.defaultBadge(for: "Work", index: 0) == "W")
        #expect(MenuBarAccountBadge.defaultBadge(for: "  🟩 ", index: 1) == "2")
        #expect(MenuBarAccountBadge.sanitize("  x+2000 ") == "X200")
        #expect(MenuBarAccountBadge.sanitize("  ") == nil)
    }

    @Test(arguments: UsagePercentageMode.allCases)
    func tickAndSpokenPaceFollowTheReadingInEitherPercentageMode(mode: UsagePercentageMode) throws {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let pace = try #require(MenuBarPace(usedFraction: 0.15, duration: 100, reset: now.addingTimeInterval(75), now: now))
        let summary = MenuBarSummary(text: mode == .used ? "15%" : "85%", providerID: .codex,
                                     detail: "Codex Weekly", isNeutral: false, percentageMode: mode)
        let meter = MenuBarMeter(summary: summary, fill: nil, isLiveReading: true, pace: pace, countdown: "3d")
        #expect(meter.expectedFill == (mode == .used ? 0.25 : 0.75))
        #expect(meter.accessibilityReading == (mode == .used
            ? "Codex Weekly, 15 percent used, on pace, resets in 3 days"
            : "Codex Weekly, 85 percent left, on pace, resets in 3 days"))

        let unknown = MenuBarMeter(summary: summary, fill: nil, isLiveReading: true)
        #expect(unknown.expectedFill == nil)
        #expect(unknown.accessibilityReading == (mode == .used
            ? "Codex Weekly, 15 percent used" : "Codex Weekly, 85 percent left"))

        let retained = MenuBarMeter(summary: summary, fill: 0.85, health: .signedOut(.notLoggedIn("Sign in")))
        #expect(retained.accessibilityReading == (mode == .used
            ? "Codex Weekly, signed out, last reading, 15 percent used" : "Codex Weekly, signed out, last reading, 85 percent left"))
    }
}
