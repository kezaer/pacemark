import Foundation

/// P3/P4 package 2 (R13 item 2, R6): the one recent-rate hover hint, from a row's own usage
/// history. Neutral facts with a named basis, never a tier word:
/// - recent: "6% used over the last hour" (5-hour), "18% used over the last 24 hours"
///   (weekly), "9% used over the last 7 days" (monthly), when the change over that trailing
///   span is at least 5 quanta of the source's known resolution, at least 6 live polls fall
///   inside it, an observation lies near each end, the cycle is monotone and has run at least
///   the span;
/// - else since reset: "Averaging 14% a day since reset", from the cycle's own start;
/// - else nothing. Rolling windows get nothing (their cycle never starts).
public enum PaceRecentRate {
    public enum Basis: Sendable, Equatable {
        case recent(span: TimeInterval)
        case sinceReset
    }

    public struct Hint: Sendable, Equatable {
        public let basis: Basis
        public let text: String
    }

    public static let minimumQuanta = 5
    public static let minimumPolls = 6

    /// 5-hour: 60 min; weekly: 24 h; monthly: 7 days (§2).
    public static func span(forDuration duration: TimeInterval) -> TimeInterval {
        if duration < 2 * 86_400 { return 3_600 }
        if duration < 20 * 86_400 { return 86_400 }
        return 7 * 86_400
    }

    /// How close an observation must lie to a span's end: a tenth of the span, at least 10 min.
    static func endpointTolerance(span: TimeInterval) -> Int64 {
        Int64(max(600, span / 10))
    }

    public static func hint(for series: HistorySeries, now: Date) -> Hint? {
        let cycle = series.cycle
        guard cycle.behavior == .scheduled, let last = series.tail.last else { return nil }
        let nowSeconds = now.historySeconds
        let duration = TimeInterval(cycle.duration)
        let span = span(forDuration: duration)
        let tolerance = endpointTolerance(span: span)
        // R6: the source's known resolution (N1), never inferred from the first step seen.
        let quantum = Int(max(1, cycle.quantumTenths))
        guard !(last.lastSeen < nowSeconds - tolerance) else { return nil }

        if let recent = recent(series, span: Int64(span), tolerance: tolerance, now: nowSeconds, quantum: quantum) {
            return Hint(basis: .recent(span: span), text: "\(percent(recent, quantum: quantum)) used over \(spanName(span))")
        }
        return sinceReset(series, last: last, now: nowSeconds, quantum: quantum)
    }

    private static func recent(_ series: HistorySeries, span: Int64, tolerance: Int64, now: Int64, quantum: Int) -> Int? {
        let cycle = series.cycle
        let start = now - span
        guard !cycle.nonMonotone, !(now - cycle.anchor < span),
              // M4: polls are counted strictly inside the span; the tolerance only locates its ends.
              series.livePolls(from: start, to: now) >= minimumPolls,
              let end = series.tail.last
        else { return nil }
        // The observation nearest the span's start, within tolerance on either side.
        let near = series.tail.filter { !($0.lastSeen < start - tolerance) && !($0.firstSeen > start + tolerance) }
        guard let first = near.min(by: { distance($0, to: start) < distance($1, to: start) }) else { return nil }
        let delta = Int(end.tenths) - Int(first.tenths)
        guard delta >= minimumQuanta * quantum else { return nil }
        return delta
    }

    private static func sinceReset(_ series: HistorySeries, last: HistoryPlateau, now: Int64, quantum: Int) -> Hint? {
        let cycle = series.cycle
        guard let deadline = cycle.deadline, deadline > now else { return nil }
        let elapsed = now - (deadline - cycle.duration)
        // A tenth of the window first, so one early burst is not called a daily rate.
        guard elapsed > 0, !(Double(elapsed) < Double(cycle.duration) / 10), Int(last.tenths) >= quantum else { return nil }
        let perHour = cycle.duration < 2 * 86_400
        let unit = perHour ? 3_600.0 : 86_400.0
        let rate = Double(last.tenths) / 10 / (Double(elapsed) / unit)
        let figure = rate < 10 ? String(format: "%.1f", rate) : String(Int(rate.rounded()))
        let trimmed = figure.hasSuffix(".0") ? String(figure.dropLast(2)) : figure
        return Hint(basis: .sinceReset, text: "Averaging \(trimmed)% \(perHour ? "an hour" : "a day") since reset")
    }

    private static func distance(_ plateau: HistoryPlateau, to time: Int64) -> Int64 {
        if time < plateau.firstSeen { return plateau.firstSeen - time }
        if time > plateau.lastSeen { return time - plateau.lastSeen }
        return 0
    }

    private static func spanName(_ span: TimeInterval) -> String {
        switch span {
        case ..<(2 * 3_600): "the last hour"
        case ..<(2 * 86_400): "the last 24 hours"
        default: "the last 7 days"
        }
    }

    private static func percent(_ tenths: Int, quantum: Int) -> String {
        quantum >= 10 || tenths % 10 == 0 ? "\(Int((Double(tenths) / 10).rounded()))%" : String(format: "%.1f%%", Double(tenths) / 10)
    }
}
