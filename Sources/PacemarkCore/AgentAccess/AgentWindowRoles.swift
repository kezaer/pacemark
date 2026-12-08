import Foundation

struct AgentWindowRoles {
    struct LongWindow {
        let window: UsageWindow
        let period: AgentPacePeriod?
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
        switch snapshot.providerID {
        case .antigravity:
            return AntigravityRowLabels.Pool.allCases.map { pool in
                let poolWindows = windows.filter { AntigravityRowLabels.parse($0.kind)?.pool == pool }
                let weekly = poolWindows.first { AntigravityRowLabels.parse($0.kind)?.window == .weekly }
                let fiveHour = poolWindows.first { AntigravityRowLabels.parse($0.kind)?.window == .fiveHour }
                return Self(main: weekly.map { LongWindow(window: $0, period: .weekly) },
                            fiveHour: fiveHour, pool: pool == .gemini ? .gemini : .claudeGPT)
            }
        case .cursor where windows.contains(where: isCursorPanelWindow):
            let pool = windows.filter(isCursorPanelWindow).max { $0.percentUsed < $1.percentUsed }
            let main = pool.map {
                LongWindow(window: $0, period: (MenuBarPace.duration(for: $0) ?? 0) > 0 ? .monthly : nil)
            }
            return [Self(main: main)]
        default:
            let candidates = windows.compactMap { window -> LongWindow? in
                switch window.kind {
                case .weekly:
                    return LongWindow(window: window, period: .weekly)
                case .billingPeriod(let label, _):
                    let period = knownPeriod(label)
                    if period != nil || (MenuBarPace.duration(for: window) ?? 0) >= week {
                        return LongWindow(window: window, period: period)
                    }
                    return nil
                case .other where snapshot.providerID.subscriptionCardID == .grok
                    && (window.kind == .unspecifiedBillingPeriod || (window.declaredDuration ?? 0) >= week):
                    return LongWindow(window: window, period: nil)
                case .other(let label) where snapshot.providerID == .codex:
                    guard let duration = window.declaredDuration, duration >= week, duration < Double(Int.max),
                          label == CodexWindowClassifier.durationLabel(seconds: duration) else { return nil }
                    return LongWindow(window: window, period: nil)
                default:
                    return nil
                }
            }
            let main = tightest(candidates, capturedAt: snapshot.capturedAt, now: now)
            let fiveHour = windows.first { $0.kind == .fiveHour }
            let fable = snapshot.providerID == .claude ? windows.first(where: isFable) : nil
            return [Self(main: main, fiveHour: fiveHour,
                         fable: fable.map { LongWindow(window: $0, period: .weekly) })]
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

    private static func tightest(_ windows: [LongWindow], capturedAt: Date?, now: Date) -> LongWindow? {
        let paced = windows.compactMap { candidate -> (window: LongWindow, pace: Double)? in
            guard candidate.period != nil,
                  let pace = AgentPaceMath.mainPace(window: candidate.window,
                                                   at: candidate.window.observedAt ?? capturedAt, now: now)
            else { return nil }
            return (candidate, pace)
        }
        if let highestPace = paced.max(by: { $0.pace < $1.pace }) { return highestPace.window }

        return windows.max { lhs, rhs in
            let lhsExhausted = isStillExhausted(lhs.window, now: now)
            let rhsExhausted = isStillExhausted(rhs.window, now: now)
            if lhsExhausted != rhsExhausted { return rhsExhausted }
            return (MenuBarPace.duration(for: lhs.window) ?? 0) < (MenuBarPace.duration(for: rhs.window) ?? 0)
        }
    }

    private static func isStillExhausted(_ window: UsageWindow, now: Date) -> Bool {
        AgentPaceMath.exhausted(window) && window.resetSchedule.unresolvedReason != .elapsed
            && (window.resetSchedule.deadline.map { $0 > now } ?? true)
    }
}
