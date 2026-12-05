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

public extension UsageWindow {
    var resetWithoutCadence: Date? {
        guard kind == .unspecifiedBillingPeriod, resetPrecision == .exact else { return nil }
        return resetSchedule.deadline
    }

    func meterResetLine(now: Date) -> MeterResetLine? {
        guard let resetWithoutCadence else { return resetSchedule.meterResetLine(now: now) }
        let reset = ResetClockFormatter.dateAndTime(for: resetWithoutCadence)
        return MeterResetLine(countdown: "\(reset.day) \(reset.time)", tooltip: "Resets \(reset.day) at \(reset.time)")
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
            guard let parts = spokenUnits(countdown) else { return countdown }
            return "resets in \(parts.joined(separator: " and "))"
        }
    }

    private static let spokenUnitNames: [Character: String] = ["d": "day", "h": "hour", "m": "minute", "s": "second"]

    /// "2d 5h" → ["2 days", "5 hours"]; nil unless every part is a compact unit. Parts may be
    /// separated by a space or a no-break space; `space` joins each number to its unit.
    private static func spokenUnits(_ compact: some StringProtocol, space: String = " ") -> [String]? {
        let pieces = compact.split(whereSeparator: { $0 == " " || $0 == "\u{00A0}" })
        let parts = pieces.compactMap { part -> String? in
            guard let suffix = part.last, let unit = spokenUnitNames[suffix],
                  let count = Int(part.dropLast()) else { return nil }
            return "\(count)\(space)\(unit)\(count == 1 ? "" : "s")"
        }
        return parts.isEmpty || parts.count != pieces.count ? nil : parts
    }

    /// A compact duration spelled out for a full sentence, never breaking across lines:
    /// "1d 22h" → "1 day 22 hours" with no-break spaces, "<1m" → "less than a minute".
    public static func spelledDuration(_ compact: String) -> String {
        if compact == "<1m" { return "less than a minute" }
        return spokenUnits(compact, space: "\u{00A0}")?.joined(separator: "\u{00A0}") ?? compact
    }

    /// A compact duration in words for VoiceOver: "1h 5m" → "1 hour 5 minutes".
    public static func spokenDuration(_ compact: String) -> String {
        spokenUnits(compact)?.joined(separator: " ") ?? compact
    }

    /// Expand every compact age in a line for VoiceOver, so "Last read 2m ago" is spoken
    /// "Last read 2 minutes ago" and "Updated 1h ago · Grok stale" keeps its other words.
    public static func spokenAge(_ text: String) -> String {
        guard let pattern = try? NSRegularExpression(pattern: #"\b(\d+[dhm](?: \d+[dhm])*) ago\b"#) else { return text }
        var result = text
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(match.range, in: text), let age = Range(match.range(at: 1), in: text),
                  let words = spokenUnits(text[age]) else { continue }
            result.replaceSubrange(whole, with: words.joined(separator: " ") + " ago")
        }
        return result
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

    /// Relative "updated" label for a captured snapshot, e.g. "just now", "3m ago",
    /// "2h ago", "4d ago". Ages use the countdowns' compact units ("4h 59m") so a reset
    /// column, the footer and Settings speak one unit style. Returns nil when there is no
    /// capture time (`.pending`).
    public static func updatedLabel(capturedAt: Date?, now: Date) -> String? {
        guard let capturedAt else { return nil }
        let minutes = Int(max(0, now.timeIntervalSince(capturedAt)) / 60)
        if minutes <= 0 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        // A remembered account can go unread for days (default-login plan, R7).
        return "\(hours / 24)d ago"
    }

    /// The Ledger reset column's age for a stale reading: the same compact age as
    /// `updatedLabel`, which fits the column without scaling ("11m ago", "2h ago").
    public static func readAgeLabel(capturedAt: Date?, now: Date) -> String? {
        updatedLabel(capturedAt: capturedAt, now: now)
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
        // "Not read since reset Wed 10:00 AM". Tooltips and VoiceOver keep the sentence.
        let when = ResetClockFormatter.pastPhrase(
            for: resetAt, now: now, timeZone: timeZone, locale: locale, compact: compact)
        return "Not read since reset \(when)"
    }
}
