import Foundation

/// Reset text shared by subscription readings. Freshness decides whether the cell shows a
/// countdown, the reset a stale reading last reported, or the reset a remembered account has missed.
public struct ResetPresentation: Sendable, Equatable {
    public let text: String?
    public let shortText: String?
    public let spoken: String
    public let help: String?
    public let minutesRemaining: Double
    public let deadline: Date?
    public let countdownSentence: String?
    public let isRetained: Bool
    public let isMissed: Bool

    /// A banked expiry has a deadline even though it has no quota window.
    static func expiryTime(
        _ date: Date, now: Date, timeZone: TimeZone = .current, locale: Locale = .current
    ) -> (countdown: String, spokenDuration: String, absolute: String, exact: String) {
        let countdown = Countdown.string(to: date, now: now)
        let spoken = countdown == "<1m" ? "less than a minute" : Countdown.spokenDuration(countdown)
        let clock = ResetClockFormatter.expiry(date, now: now, timeZone: timeZone, locale: locale)
        return (countdown, spoken, clock.absolute, clock.exact)
    }

    public init(
        window: UsageWindow, now: Date, health: ReadingHealth? = nil,
        timeZone: TimeZone = .current, locale: Locale = .current
    ) {
        let remembered = health?.isRemembered == true
        // A stale reading keeps the reset it last reported, so the cell still says when the
        // window resets; the reading's age is the footer's to tell.
        let retained = !remembered && (health?.failure != nil || !window.freshness.isLive)
        let tip = health?.status.retainedReadingTip ?? AccountHealth.lastReadingLabel
        let cachedDeadline = PaceEligibility.effectiveDeadline(for: window, now: now)
            .flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
        if remembered, let missed = Self.missedReset(for: window, now: now, timeZone: timeZone, locale: locale) {
            self = missed
        } else if retained, let deadline = cachedDeadline, !(deadline > now) {
            // The cached reset has passed, so the cached amount no longer holds. Checked before
            // the hidden-value case: a failed refresh can keep the deadline of a window whose
            // value it has already hidden, and the cell still says when it reset.
            let short = "Reset \(ResetClockFormatter.pastPhrase(for: deadline, now: now, timeZone: timeZone, locale: locale, compact: true))"
            let sentence = "Reset \(ResetClockFormatter.pastPhrase(for: deadline, now: now, timeZone: timeZone, locale: locale))"
            self.init(text: short, spoken: sentence, help: "\(sentence)\n\(tip)", isRetained: true, isMissed: true)
        } else if UsageMeterReading(window: window).hidesValue {
            self.init(spoken: "reset time unavailable")
        } else if retained {
            if let deadline = cachedDeadline {
                self.init(countdownTo: deadline, now: now, timeZone: timeZone, locale: locale,
                          tip: tip, isRetained: true)
            } else {
                self.init(spoken: "reset time unavailable", help: tip, isRetained: true)
            }
        } else if let deadline = PaceEligibility.effectiveDeadline(for: window, now: now),
                  deadline.timeIntervalSinceReferenceDate.isFinite {
            self.init(countdownTo: deadline, now: now, timeZone: timeZone, locale: locale)
        } else if window.freshness.isLive, window.utilization == 0,
                  window.resetSchedule == .unresolved(.absent) || window.resetSchedule == .unresolved(.elapsed),
                  !PaceEligibility.isUnusedPool(window, now: now) {
            self.init(text: "Available", spoken: "available")
        } else {
            self.init(spoken: "reset time unavailable")
        }
    }

    private static func missedReset(for window: UsageWindow, now: Date, timeZone: TimeZone, locale: Locale) -> Self? {
        guard let deadline = PaceEligibility.effectiveDeadline(for: window, now: now),
              deadline.timeIntervalSinceReferenceDate.isFinite, !(deadline > now) else { return nil }
        let short = Countdown.resetNotReadLine(
            resetAt: deadline, now: now, timeZone: timeZone, locale: locale, compact: true)
        let sentence = Countdown.resetNotReadLine(
            resetAt: deadline, now: now, timeZone: timeZone, locale: locale)
        return Self(text: short, spoken: sentence, help: sentence, isMissed: true)
    }

    private init(
        countdownTo deadline: Date, now: Date, timeZone: TimeZone, locale: Locale,
        tip: String? = nil, isRetained: Bool = false
    ) {
        let countdown = Countdown.string(to: deadline, now: now)
        let clock = ResetClockFormatter.phrase(
            for: deadline, now: now, timeZone: timeZone, locale: locale, includesTimeOnDistantDates: true)
        let when = deadline < now ? "Reset \(clock)" : clock
        let relative = switch countdown {
        case "resets now": "Resets now"
        case "<1m": "Resets in less than a minute"
        default: "Resets in \(countdown)"
        }
        self.init(text: countdown == "resets now" ? "now" : countdown,
                  shortText: Countdown.shortString(to: deadline, now: now),
                  spoken: Countdown.spokenReset(countdown),
                  help: ["\(relative) · \(when)", tip].compactMap { $0 }.joined(separator: "\n"),
                  deadline: deadline, countdownSentence: relative,
                  minutesRemaining: max(0, (deadline.timeIntervalSince(now) / 60).rounded(.down)),
                  isRetained: isRetained)
    }

    private init(
        text: String? = nil, shortText: String? = nil, spoken: String, help: String? = nil,
        deadline: Date? = nil, countdownSentence: String? = nil, minutesRemaining: Double = 0,
        isRetained: Bool = false, isMissed: Bool = false
    ) {
        self.text = text
        self.shortText = shortText == "resets now" ? "now" : shortText ?? text
        self.spoken = spoken
        self.help = help
        self.deadline = deadline
        self.countdownSentence = countdownSentence
        self.minutesRemaining = minutesRemaining
        self.isRetained = isRetained
        self.isMissed = isMissed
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
