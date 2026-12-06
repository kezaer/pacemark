import Testing
import Foundation
@testable import PacemarkCore

/// U2 test scenarios: percent-remaining math and reset-countdown formatting (the
/// pure core-correctness surface), plus the `.pending` first-run distinction.
struct UsageMathTests {
    private func approx(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.0001 }

    @Test func percentRemainingCoversRange() {
        #expect(approx(UsageWindow(kind: .fiveHour, utilization: 0, resetsAt: .now).percentRemaining, 100))
        #expect(approx(UsageWindow(kind: .fiveHour, utilization: 100, resetsAt: .now).percentRemaining, 0))
        #expect(approx(UsageWindow(kind: .fiveHour, utilization: 73.4, resetsAt: .now).percentRemaining, 26.6))
    }

    @Test func percentRemainingClampsOverLimit() {
        // utilization > 100 (over-limit) clamps to 0, never negative.
        #expect(UsageWindow(kind: .weekly, utilization: 130, resetsAt: .now).percentRemaining == 0)
    }

    @Test func percentageModeFlipsValueTermAndFraction() {
        let window = UsageWindow(kind: .weekly, utilization: 73.4, resetsAt: .now)

        #expect(approx(UsagePercentageMode.remaining.percentage(for: window), 26.6))
        #expect(UsagePercentageMode.remaining.roundedPercentage(for: window) == 27)
        #expect(UsagePercentageMode.remaining.fraction(for: window) == window.percentRemaining / 100)
        #expect(UsagePercentageMode.remaining.term == "left")

        #expect(UsagePercentageMode.used.percentage(for: window) == 73.4)
        #expect(UsagePercentageMode.used.roundedPercentage(for: window) == 73)
        #expect(approx(UsagePercentageMode.used.fraction(for: window), 0.734))
        #expect(UsagePercentageMode.used.term == "used")
    }

    @Test func percentageModeClampsProviderValuesToDisplayBounds() {
        let under = UsageWindow(kind: .weekly, utilization: -20, resetsAt: .now)
        let over = UsageWindow(kind: .weekly, utilization: 130, resetsAt: .now)

        #expect(UsagePercentageMode.used.percentage(for: under) == 0)
        #expect(UsagePercentageMode.used.fraction(for: over) == 1)
        #expect(UsagePercentageMode.remaining.percentage(for: over) == 0)
        #expect(UsagePercentageMode.remaining.fraction(for: under) == 1)
    }

    @Test func countdownFormatsAcrossRanges() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(Countdown.string(to: now.addingTimeInterval(4 * 3600 + 59 * 60), now: now) == "4h 59m")
        #expect(Countdown.string(to: now.addingTimeInterval(90), now: now) == "1m")
        #expect(Countdown.string(to: now, now: now) == "resets now")
    }

    @Test func countdownNeverGoesNegative() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        // A past reset renders "resets now", not a negative value.
        #expect(Countdown.string(to: now.addingTimeInterval(-500), now: now) == "resets now")
    }

    @Test func resetTextNormalizesProviderLabelsToRelativeDuration() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let reset = now.addingTimeInterval(3 * 24 * 3600 + 4 * 3600)
        let claude = UsageWindow(
            kind: .weekly,
            utilization: 20,
            resetsAt: reset,
            resetLabel: "Resets Jul 13 at 10am"
        )
        let codex = UsageWindow(kind: .weekly, utilization: 20, resetsAt: reset)

        #expect(ResetPresentation(window: claude, now: now).countdownSentence == "Resets in 3d 4h")
        #expect(ResetPresentation(window: codex, now: now).countdownSentence == "Resets in 3d 4h")
        #expect(ResetPresentation(window: claude, now: now).countdownSentence == ResetPresentation(window: codex, now: now).countdownSentence)
    }

    @Test func resetTextHandlesShortAndElapsedWindows() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let soon = UsageWindow(kind: .fiveHour, utilization: 20, resetsAt: now.addingTimeInterval(4 * 3600 + 59 * 60))
        let elapsed = UsageWindow(kind: .fiveHour, utilization: 20, resetsAt: now.addingTimeInterval(-1))

        #expect(ResetPresentation(window: soon, now: now).countdownSentence == "Resets in 4h 59m")
        #expect(ResetPresentation(window: elapsed, now: now).countdownSentence == "Resets now")
    }

    @Test func otherWindowKindRoundTripsLabel() {
        let w = UsageWindow(kind: .other("codex-spark"), utilization: 10, resetsAt: .now)
        #expect(w.kind == .other("codex-spark"))
        #expect(w.kind.shortLabel == "codex-spark")
    }

    @Test func windowKindShortLabelCasing() {
        #expect(WindowKind.weekly.shortLabel == "Weekly")
        #expect(WindowKind.fiveHour.shortLabel == "5h")
    }

    @Test func billingPeriodClassificationUsesSourceMetadata() {
        #expect(
            BillingPeriodWindowClassifier.kind(periodType: "weekly", durationSeconds: nil)
                == .billingPeriod(label: "Weekly", duration: 7 * 24 * 60 * 60)
        )
        #expect(
            BillingPeriodWindowClassifier.kind(periodType: "monthly", durationSeconds: 30 * 24 * 60 * 60)
                == .billingPeriod(label: "Monthly", duration: 30 * 24 * 60 * 60)
        )
        #expect(
            BillingPeriodWindowClassifier.kind(periodType: nil, durationSeconds: 10 * 24 * 60 * 60)
                == .other("10d")
        )
    }

    @Test func pendingSnapshotHasNoCaptureTime() {
        let snap = UsageSnapshot.pending(for: .claude)
        // `.pending` is distinguishable from `.stale` and carries no timestamp,
        // so the UI shows a real first-run state, not "updated 0m ago".
        #expect(snap.capturedAt == nil)
        #expect(snap.freshness == .pending)
        #expect(Countdown.updatedLabel(capturedAt: snap.capturedAt, now: .now) == nil)
    }

    @Test func failureReasonPermanenceIsTyped() {
        #expect(FailureReason.scopeDenied("x").isPermanent)
        #expect(FailureReason.needsReauth("x").isPermanent)
        #expect(!FailureReason.transient("x").isPermanent)
    }

    @Test func severityBandsByRemaining() {
        func severity(_ util: Double) -> UsageSeverity {
            UsageWindow(kind: .fiveHour, utilization: util, resetsAt: .now).severity
        }
        #expect(severity(0) == .healthy)      // 100% left
        #expect(severity(49) == .healthy)     // 51% left, just above the low band
        #expect(severity(50) == .low)         // 50% left, top of the low band
        #expect(severity(66) == .low)         // 34% left — amber, not a false all-clear
        #expect(severity(84) == .low)         // 16% left, just above critical
        #expect(severity(85) == .critical)    // 15% left, top of critical
        #expect(severity(100) == .critical)   // fully consumed
        #expect(severity(130) == .critical)   // over-limit clamps to 0 left
    }

    @Test func severityNeedsAttentionAndOrdering() {
        #expect(!UsageSeverity.healthy.needsAttention)
        #expect(UsageSeverity.low.needsAttention)
        #expect(UsageSeverity.critical.needsAttention)
        #expect(UsageSeverity.healthy < UsageSeverity.low)
        #expect(UsageSeverity.low < UsageSeverity.critical)
    }

    @Test func updatedLabelFormatsRelativeTimes() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(Countdown.updatedLabel(capturedAt: nil, now: now) == nil)
        #expect(Countdown.updatedLabel(capturedAt: now, now: now) == "just now")
        #expect(Countdown.updatedLabel(capturedAt: now.addingTimeInterval(-60), now: now) == "1m ago")
        #expect(Countdown.updatedLabel(capturedAt: now.addingTimeInterval(-300), now: now) == "5m ago")
        #expect(Countdown.updatedLabel(capturedAt: now.addingTimeInterval(-3600), now: now) == "1h ago")
    }

    /// VoiceOver hears compact ages in words; every other word in the line is kept.
    @Test func spokenAgeExpandsCompactAges() {
        #expect(Countdown.spokenAge("2m ago") == "2 minutes ago")
        #expect(Countdown.spokenAge("1h ago") == "1 hour ago")
        #expect(Countdown.spokenAge("4d ago") == "4 days ago")
        #expect(Countdown.spokenAge("Last read 1m ago") == "Last read 1 minute ago")
        #expect(Countdown.spokenAge("Updated 2h ago · Grok, Cursor stale") == "Updated 2 hours ago · Grok, Cursor stale")
        #expect(Countdown.spokenAge("Updated just now") == "Updated just now")
        // Only ages expand: a limit name or a countdown without "ago" is left alone.
        #expect(Countdown.spokenAge("Claude 5h · 3h 11m") == "Claude 5h · 3h 11m")
        #expect(Countdown.spokenDuration("1d 6h") == "1 day 6 hours")
        #expect(Countdown.spokenReset("3h 11m") == "resets in 3 hours and 11 minutes")
    }
}
