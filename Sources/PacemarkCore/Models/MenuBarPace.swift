import Foundation

/// The remaining quota and its pace against a known reset interval.
public struct MenuBarPace: Sendable, Equatable {
    public enum Direction: Sendable, Equatable {
        case fast, slow
    }

    public enum Tier: Sendable, Equatable {
        case onPace
        case offPace(Direction)
        case farOffPace(Direction)

        public var severity: UsageSeverity {
            switch self {
            case .onPace: .healthy
            case .offPace: .low
            case .farOffPace: .critical
            }
        }

        public var direction: Direction? {
            switch self {
            case .onPace: nil
            case .offPace(let direction), .farOffPace(let direction): direction
            }
        }

        public var label: String {
            switch self {
            case .onPace: "On pace"
            case .offPace(.fast): "Using fast"
            case .offPace(.slow): "Using slowly"
            case .farOffPace(.fast): "Using very fast"
            case .farOffPace(.slow): "Using very slowly"
            }
        }

        public var isOffPace: Bool { direction != nil }
    }

    public let remaining: Double
    public let expectedRemaining: Double?
    /// Displayed remaining minus expected remaining, in tenths of a percentage point.
    public let deviationTenths: Int?

    public var direction: Direction? {
        guard let deviationTenths, deviationTenths != 0 else { return nil }
        return deviationTenths < 0 ? .fast : .slow
    }

    public var isOffPace: Bool { tier?.isOffPace == true }

    /// An exact match uses the below-side color, while the pace tier stays directionless.
    public var colorBand: PaceColors.Band? {
        switch tier {
        case .onPace: direction == .slow ? .onPaceAbove : .onPaceBelow
        case .offPace(.fast): .below
        case .farOffPace(.fast): .farBelow
        case .offPace(.slow): .above
        case .farOffPace(.slow): .farAbove
        case nil: nil
        }
    }

    /// Unknown reset evidence leaves the tier unset so the meter can show remaining quota alone.
    public let tier: Tier?

    public init?(
        usedFraction: Double, duration: TimeInterval?, reset: Date?, now: Date, paceTolerance: PaceTolerance = .default
    ) {
        guard usedFraction.isFinite else { return nil }
        let used = min(1, max(0, usedFraction))
        guard let displayed = UsageDisplayValue(usedFraction: used) else { return nil }
        self.init(usedFraction: used, displayed: displayed, duration: duration, reset: reset, now: now,
                  paceTolerance: paceTolerance)
    }

    private init(
        usedFraction: Double, displayed: UsageDisplayValue, duration: TimeInterval?, reset: Date?, now: Date,
        paceTolerance: PaceTolerance
    ) {
        remaining = 1 - usedFraction
        let expected: UsageDisplayValue?
        if let duration, duration.isFinite, duration > 0,
           let timeToReset = reset?.timeIntervalSince(now), timeToReset.isFinite {
            let timeLeft = min(duration, max(0, timeToReset))
            let fraction = timeLeft / duration
            expectedRemaining = fraction
            // Scale before dividing so 1,899 seconds of 18,000 yields exactly 10.55%.
            let scaledTime = timeLeft * 100
            expected = UsageDisplayValue(
                percentRemaining: scaledTime.isFinite ? scaledTime / duration : fraction * 100
            )
        } else {
            expectedRemaining = nil
            expected = nil
        }

        guard let expected else {
            deviationTenths = nil
            tier = nil
            return
        }

        let delta = Int((displayed.percentRemaining * 10).rounded())
            - Int((expected.percentRemaining * 10).rounded())
        deviationTenths = delta
        tier = paceTolerance.tier(for: delta)
    }

    public init?(window: UsageWindow, now: Date, paceTolerance: PaceTolerance = .default) {
        guard let displayed = UsageDisplayValue(window: window) else { return nil }
        self.init(usedFraction: min(1, max(0, window.utilization / 100)), displayed: displayed,
                  duration: Self.duration(for: window), reset: window.resetSchedule.deadline, now: now,
                  paceTolerance: paceTolerance)
    }

    /// The meter's pace from a displayed remaining value in tenths (the history's unit), so
    /// the pace coach classifies exactly what the meter shows (fix round 1, M4).
    init?(remainingTenths: Int, duration: TimeInterval?, reset: Date?, now: Date, paceTolerance: PaceTolerance) {
        guard let displayed = UsageDisplayValue(percentRemaining: Double(min(1_000, max(0, remainingTenths))) / 10) else {
            return nil
        }
        self.init(usedFraction: 1 - displayed.percentRemaining / 100, displayed: displayed, duration: duration,
                  reset: reset, now: now, paceTolerance: paceTolerance)
    }

    /// D2: a source-declared length wins; otherwise the kind's own.
    public static func duration(for window: UsageWindow) -> TimeInterval? {
        window.declaredDuration ?? duration(for: window.kind)
    }

    public static func duration(for kind: WindowKind) -> TimeInterval? {
        switch kind {
        case .fiveHour: 18_000
        case .weekly: 604_800
        case .billingPeriod(_, let duration): duration
        case .other(let label):
            if WindowKind.weeklyModelName(in: label) != nil {
                duration(for: .weekly)
            } else {
                // Codex model counters and Antigravity pools carry their period as a suffix.
                WindowKind.modelAndPeriod(in: label).flatMap { duration(for: $0.period) }
            }
        }
    }
}
