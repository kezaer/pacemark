import Foundation

enum AgentPaceMath {
    static func rounded(_ pace: Double) -> Double {
        (pace * 100).rounded() / 100
    }

    /// Report selection uses full precision, even for windows that display the same pace.
    static func pace(usedPercent: Double, duration: TimeInterval?, reset: Date?, at observedAt: Date) -> Double? {
        guard usedPercent.isFinite, (0..<100).contains(usedPercent),
              let cycle = cycle(duration: duration, reset: reset, at: observedAt)
        else { return nil }
        let ratio = (usedPercent / (100 - usedPercent)) * (cycle.remaining / cycle.elapsed)
        return ratio.isFinite ? ratio : nil
    }

    static func mainPace(window: UsageWindow, at observedAt: Date?, now: Date) -> Double? {
        guard let observedAt, let reset = window.resetSchedule.deadline, reset > now,
              !window.isLimited, PaceEligibility.allowsTier(window.behavior),
              !PaceEligibility.isUnusedPool(window, now: observedAt)
        else { return nil }
        return pace(usedPercent: window.percentUsed, duration: MenuBarPace.duration(for: window),
                    reset: reset, at: observedAt)
    }

    static func exhausted(_ window: UsageWindow) -> Bool {
        window.isLimited || window.percentUsed >= 100
    }

    static func fiveHour(
        window: UsageWindow, capturedAt: Date? = nil, now: Date, allowsForecast: Bool = true
    ) -> AgentFiveHour? {
        guard let reset = window.resetSchedule.deadline, reset > now else { return nil }
        if exhausted(window) { return .exhausted(until: reset) }
        guard allowsForecast, PaceEligibility.allowsTier(window.behavior),
              let observedAt = window.observedAt ?? capturedAt,
              window.percentUsed > 0,
              let cycle = cycle(duration: MenuBarPace.duration(for: window), reset: reset, at: observedAt)
        else { return nil }

        let used = window.percentUsed
        guard used * cycle.remaining > (100 - used) * cycle.elapsed else { return nil }
        let timeToRunOut = (100 - used) / (used / cycle.elapsed)
        let minutes = max(0, ceil((timeToRunOut - now.timeIntervalSince(observedAt)) / 60))
        return Int(exactly: minutes).map { .runsOut(minutes: $0) }
    }

    private static func cycle(
        duration: TimeInterval?, reset: Date?, at observedAt: Date
    ) -> (elapsed: TimeInterval, remaining: TimeInterval)? {
        guard let duration, duration.isFinite, duration > 0, let reset else { return nil }
        let remaining = reset.timeIntervalSince(observedAt)
        let elapsed = duration - remaining
        guard remaining > 0, elapsed >= duration * 0.10 else { return nil }
        return (elapsed, remaining)
    }
}
