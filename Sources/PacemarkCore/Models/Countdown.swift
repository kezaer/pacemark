import Foundation

public struct MeterResetLine: Sendable, Equatable {
    public let countdown: String
    /// The coarsest single-unit form of `countdown` ("22h 54m" → "22h"). A Micro row shows
    /// this instead of the full countdown when the full precision would push the meter off the
    /// row; the full countdown and reset time still live in the tooltip. Defaults to
    /// `countdown` so callers that never shorten stay unchanged.
    public let shortCountdown: String
    public let tooltip: String

    public init(countdown: String, shortCountdown: String? = nil, tooltip: String) {
        self.countdown = countdown
        self.shortCountdown = shortCountdown ?? countdown
        self.tooltip = tooltip
    }
}

/// Pure reset-countdown formatting. Kept out of views so every surface uses the same
/// approved precision and reset-evidence semantics.
public enum Countdown {
    /// Compact countdown from `now` to a scheduled deadline, e.g. "4h 59m" or "2m".
    public static func string(to resetsAt: Date, now: Date) -> String {
        let seconds = resetsAt.timeIntervalSince(now)
        if seconds <= 0 { return "resets now" }

        let totalMinutes = Int(seconds / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        if minutes > 0 { return "\(minutes)m" }
        return "<1m"
    }

    /// Expand a compact countdown for VoiceOver.
    public static func spokenReset(_ countdown: String) -> String {
        switch countdown {
        case "resets now", "Available": return countdown.lowercased()
        case "<1m": return "resets in less than a minute"
        default:
            let units: [Character: String] = ["d": "day", "h": "hour", "m": "minute"]
            let parts = countdown.split(separator: " ").compactMap { part -> String? in
                guard let suffix = part.last, let unit = units[suffix],
                      let count = Int(part.dropLast()) else { return nil }
                return "\(count) \(unit)\(count == 1 ? "" : "s")"
            }
            guard !parts.isEmpty else { return countdown }
            return "resets in \(parts.joined(separator: " and "))"
        }
    }

    /// The coarsest single-unit countdown — "22h 54m" → "22h", "1d 23h" → "1d". A tight Micro
    /// row shows this so the label, meter, and percentage stay on one line; the full precision
    /// remains in the tooltip.
    public static func shortString(to resetsAt: Date, now: Date) -> String {
        let seconds = resetsAt.timeIntervalSince(now)
        if seconds <= 0 { return "resets now" }

        let totalMinutes = Int(seconds / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        if days > 0 { return "\(days)d" }
        if hours > 0 { return "\(hours)h" }
        if minutes > 0 { return "\(minutes)m" }
        return "<1m"
    }

    /// Complete provider-independent reset sentence for subscription presentation.
    /// Deliberately derives from scheduled evidence instead of `resetLabel`, so Claude and Codex
    /// use the same compact relative grammar while source labels remain available to
    /// diagnostics and snapshot consumers.
    public static func resetText(resetsAt: Date, now: Date) -> String {
        resetLine(resetsAt: resetsAt, now: now)?.tooltip ?? "Reset info unavailable"
    }

    public static func resetLine(resetsAt: Date, now: Date) -> MeterResetLine? {
        let interval = resetsAt.timeIntervalSince(now)
        guard interval > 60 else {
            return MeterResetLine(countdown: "now", tooltip: "Resets now")
        }
        let countdown = string(to: resetsAt, now: now)
        return MeterResetLine(
            countdown: countdown,
            shortCountdown: shortString(to: resetsAt, now: now),
            tooltip: "Resets in \(countdown)"
        )
    }

    public static func resetText(for window: UsageWindow, now: Date) -> String {
        resetText(
            schedule: window.resetSchedule,
            utilization: window.utilization,
            isLive: window.freshness.isLive,
            now: now
        )
    }

    public static func resetText(
        schedule: ResetSchedule,
        utilization: Double?,
        isLive: Bool,
        now: Date
    ) -> String {
        switch schedule {
        case .scheduled(let deadline):
            return resetText(resetsAt: deadline, now: now)
        case .unresolved(let reason):
            if isLive,
               utilization == 0,
               reason == .absent || reason == .elapsed {
                return "Available"
            }
            return "Reset info unavailable"
        }
    }

    /// The clock time behind a reset countdown, using the user's time zone and locale.
    public static func resetClockText(
        deadline: Date?, windowName: String, now: Date,
        timeZone: TimeZone = .current, locale: Locale = .current
    ) -> String? {
        guard let deadline, deadline.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let when = ResetClockFormatter.phrase(
            for: deadline, now: now, timeZone: timeZone, locale: locale, includesTimeOnDistantDates: true
        )
        let verb = deadline < now ? "reset" : "resets"
        return "\(windowName) \(verb) \(when)"
    }

    /// Relative "updated" label for a captured snapshot, e.g. "just now",
    /// "3 min ago". Returns nil when there is no capture time (`.pending`).
    public static func updatedLabel(capturedAt: Date?, now: Date) -> String? {
        guard let capturedAt else { return nil }
        let seconds = max(0, now.timeIntervalSince(capturedAt))
        let minutes = Int(seconds / 60)
        if minutes <= 0 { return "just now" }
        if minutes == 1 { return "1 min ago" }
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return hours == 1 ? "1 hr ago" : "\(hours) hr ago" }
        // A remembered account can go unread for days (default-login plan, R7).
        let days = hours / 24
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    /// The Ledger reset column's age for a stale reading, short enough for the column:
    /// "just now", "4 min ago", "2 h ago", "3 d ago".
    public static func readAgeLabel(capturedAt: Date?, now: Date) -> String? {
        guard let capturedAt else { return nil }
        let minutes = Int(max(0, now.timeIntervalSince(capturedAt)) / 60)
        if minutes <= 0 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        if minutes < 24 * 60 { return "\(minutes / 60) h ago" }
        return "\(minutes / (24 * 60)) d ago"
    }

    public static func lastReadLabel(capturedAt: Date?, now: Date) -> String? {
        updatedLabel(capturedAt: capturedAt, now: now).map { "Last read \($0)" }
    }

    /// The line a remembered account shows for a window whose reset has passed (R8): when
    /// it reset, and that Pacemark has not read it since. It never states a value.
    public static func resetNotReadLine(
        resetAt: Date,
        now: Date,
        timeZone: TimeZone = .current,
        locale: Locale = .current,
        compact: Bool = false
    ) -> String {
        // `compact` is what a row draws, since the sentence does not fit one:
        // "Reset Wed 10:00 AM · not read since". Tooltips and VoiceOver keep the sentence.
        let when = ResetClockFormatter.pastPhrase(
            for: resetAt, now: now, timeZone: timeZone, locale: locale, compact: compact)
        return "Reset \(when) · not read since"
    }
}
