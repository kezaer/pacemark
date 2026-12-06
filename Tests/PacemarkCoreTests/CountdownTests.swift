import Foundation
import Testing
@testable import PacemarkCore

struct CountdownTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func approvedCountdownPrecision() {
        #expect(text(after: 6 * 86_400 + 4 * 3_600 + 37 * 60) == "Resets in 6d 4h")
        #expect(text(after: 6 * 86_400 + 37 * 60) == "Resets in 6d")
        #expect(text(after: 13 * 3_600 + 37 * 60) == "Resets in 13h 37m")
        #expect(text(after: 37 * 60) == "Resets in 37m")
    }

    @Test func spokenResetJoinsUnitsAndPreservesUnknownCopy() {
        #expect(Countdown.spokenReset("1d 2h") == "resets in 1 day and 2 hours")
        #expect(Countdown.spokenReset("2h 1m") == "resets in 2 hours and 1 minute")
        #expect(Countdown.spokenReset("later today") == "later today")
    }

    @Test func subMinuteResetUsesTheSamePrecisionAcrossSurfaces() {
        #expect(text(after: 61) == "Resets in 1m")
        #expect(text(after: 60) == "Resets in 1m")
        #expect(text(after: 59) == "Resets in less than a minute")
        #expect(text(after: 0) == "Resets now")
    }

    @Test func resetClockShowsTimeForBothNearAndDistantDeadlines() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US")
        let now = try #require(DateParsing.iso8601("2025-12-01T08:00:00Z"))
        let tomorrow = now.addingTimeInterval(25 * 3_600)
        let distant = now.addingTimeInterval(7 * 86_400 + 8 * 3_600)
        func help(_ schedule: ResetSchedule) -> String? {
            let window = UsageWindow(kind: .weekly, utilization: 50, resetSchedule: schedule)
            return ResetPresentation(window: window, now: now, timeZone: utc, locale: locale).help?
                .replacingOccurrences(of: "\u{202F}", with: " ")
        }
        #expect(help(.scheduled(tomorrow))?.hasSuffix("· tomorrow at 9:00 AM") == true)
        #expect(help(.scheduled(distant))?.hasSuffix("· Mon, Dec 8 at 4:00 PM") == true)
        #expect(help(.unresolved(.absent)) == nil)
    }

    /// R2M3: past the deadline the countdown holds "now" rather than blanking — the
    /// pre-reset percentage is still on screen until a fresh capture lands, and a missing
    /// label beside a stale number reads as a bug.
    @Test func countdownHoldsNowPastTheDeadline() {
        #expect(text(after: -61) == "Resets now")
        #expect(text(after: -37 * 60) == "Resets now")
        #expect(text(after: -4 * 3_600) == "Resets now")

        let window = UsageWindow(kind: .fiveHour, utilization: 50, resetsAt: now.addingTimeInterval(-3_600))
        let elapsed = ResetPresentation(window: window, now: now)
        #expect(elapsed.text == "now")
        #expect(elapsed.shortText == "now")
        #expect(elapsed.spoken == "resets now")
        #expect(elapsed.minutesRemaining == 0)
    }

    /// A new capture is what ends the hold: a later deadline resumes the countdown.
    @Test func aFreshCaptureResumesTheCountdown() {
        #expect(text(after: 5 * 3_600) == "Resets in 5h")
    }

    @Test func availableRequiresFreshSameCaptureEvidence() {
        let liveZeroAbsent = UsageWindow(
            kind: .fiveHour,
            utilization: 0,
            resetSchedule: .unresolved(.absent)
        )
        let liveZeroElapsed = UsageWindow(
            kind: .fiveHour,
            utilization: 0,
            resetSchedule: .unresolved(.elapsed)
        )
        let liveNonzeroAbsent = UsageWindow(
            kind: .fiveHour,
            utilization: 12,
            resetSchedule: .unresolved(.absent)
        )
        let staleZeroAbsent = UsageWindow(
            kind: .fiveHour,
            utilization: 0,
            resetSchedule: .unresolved(.absent),
            freshness: .stale(observedAt: now.addingTimeInterval(-300))
        )

        #expect(ResetPresentation(window: liveZeroAbsent, now: now).text == "Available")
        #expect(ResetPresentation(window: liveZeroElapsed, now: now).text == "Available")
        #expect(ResetPresentation(window: liveNonzeroAbsent, now: now).text == nil)
        #expect(ResetPresentation(window: staleZeroAbsent, now: now).isRetained)
    }

    private func text(after interval: TimeInterval) -> String? {
        let window = UsageWindow(
            kind: .weekly,
            utilization: 20,
            resetSchedule: .scheduled(now.addingTimeInterval(interval))
        )
        return ResetPresentation(window: window, now: now).countdownSentence
    }
}
