import Foundation

struct AgentWindowRoles {
    struct LongWindow {
        let window: UsageWindow
        let period: AgentPacePeriod?
        let observedAt: Date?

        init(window: UsageWindow, period: AgentPacePeriod?, capturedAt: Date?) {
            self.window = window
            self.period = period
            self.observedAt = window.observedAt ?? capturedAt
        }
    }

    var main: LongWindow?
    var fiveHour: UsageWindow?
    var fable: LongWindow?
    var pool: AgentPool?

    static func isUsable(_ window: UsageWindow) -> Bool {
        !window.freshness.isUnavailable && window.utilization.isFinite
    }

    static func resolve(_ snapshot: UsageSnapshot, now: Date) -> [AgentWindowRoles] {
        let windows = snapshot.windows.filter(isUsable)
        func long(_ window: UsageWindow, _ period: AgentPacePeriod?) -> LongWindow {
            LongWindow(window: window, period: period, capturedAt: snapshot.capturedAt)
        }
        switch snapshot.providerID {
        case .claude:
            let weekly = windows.first { $0.kind == .weekly }
            let fiveHour = windows.first { $0.kind == .fiveHour }
            let fable = windows.first(where: isFable)
            return [Self(main: weekly.map { long($0, .weekly) }, fiveHour: fiveHour,
                         fable: fable.map { long($0, .weekly) })]
        case .antigravity:
            return AntigravityRowLabels.Pool.allCases.map { pool in
                let poolWindows = windows.filter { AntigravityRowLabels.parse($0.kind)?.pool == pool }
                let weekly = poolWindows.first { AntigravityRowLabels.parse($0.kind)?.window == .weekly }
                let fiveHour = poolWindows.first { AntigravityRowLabels.parse($0.kind)?.window == .fiveHour }
                return Self(main: weekly.map { long($0, .weekly) },
                            fiveHour: fiveHour, pool: pool == .gemini ? .gemini : .claudeGPT)
            }
        case .cursor where windows.contains(where: isCursorPanelWindow):
            let pool = windows.filter(isCursorPanelWindow).max { $0.percentUsed < $1.percentUsed }
            let main = pool.map {
                long($0, (MenuBarPace.duration(for: $0) ?? 0) > 0 ? .monthly : nil)
            }
            return [Self(main: main)]
        default:
            let candidates = windows.compactMap { window -> LongWindow? in
                switch window.kind {
                case .weekly:
                    return long(window, .weekly)
                case .billingPeriod(let label, _):
                    let period = knownPeriod(label)
                    if period != nil || (MenuBarPace.duration(for: window) ?? 0) >= week {
                        return long(window, period)
                    }
                    return nil
                case .other where snapshot.providerID.subscriptionCardID == .grok
                    && (window.kind == .unspecifiedBillingPeriod || (window.declaredDuration ?? 0) >= week):
                    return long(window, nil)
                case .other(let label) where snapshot.providerID == .codex:
                    guard let duration = window.declaredDuration, duration >= week, duration < Double(Int.max),
                          label == CodexWindowClassifier.durationLabel(seconds: duration) else { return nil }
                    return long(window, nil)
                default:
                    return nil
                }
            }
            let main = tightest(candidates, now: now)
            let fiveHour = windows.first { $0.kind == .fiveHour }
            return [Self(main: main, fiveHour: fiveHour)]
        }
    }

    static func isCursorPanelWindow(_ window: UsageWindow) -> Bool {
        guard case .billingPeriod(let label, _) = window.kind else { return false }
        return label == "Cursor Models" || label == "Other Models" || label == "Included"
    }

    private static let week = MenuBarPace.duration(for: .weekly) ?? 604_800

    private static func knownPeriod(_ label: String) -> AgentPacePeriod? {
        AgentPacePeriod(rawValue: label.lowercased())
    }

    private static func isFable(_ window: UsageWindow) -> Bool {
        guard case .other(let label) = window.kind else { return false }
        return WindowKind.weeklyModelName(in: label)?.lowercased() == "fable"
    }

    static func tightest(_ windows: [LongWindow], now: Date) -> LongWindow? {
        let exhausted = windows.filter {
            AgentPaceMath.exhausted($0.window) && $0.window.resetSchedule.unresolvedReason != .elapsed
                && ($0.window.resetSchedule.deadline.map { $0 > now } ?? true)
        }
        if let active = exhausted.filter({ $0.window.resetSchedule.deadline != nil }).max(by: shorter) {
            return active
        }
        let paced = windows.compactMap { candidate -> (window: LongWindow, pace: Double)? in
            guard candidate.period != nil,
                  let pace = AgentPaceMath.mainPace(window: candidate.window,
                                                   at: candidate.observedAt, now: now)
            else { return nil }
            return (candidate, pace)
        }
        if let highestPace = paced.max(by: { $0.pace < $1.pace }) { return highestPace.window }

        return exhausted.max(by: shorter) ?? windows.max(by: shorter)
    }

    private static func shorter(_ lhs: LongWindow, _ rhs: LongWindow) -> Bool {
        (MenuBarPace.duration(for: lhs.window) ?? 0) < (MenuBarPace.duration(for: rhs.window) ?? 0)
    }
}
