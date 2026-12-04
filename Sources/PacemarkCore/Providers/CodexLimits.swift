import Foundation

struct CodexLimitWindow: Sendable, Equatable {
    let usedPercent: Double
    let windowSeconds: Double?
    let resetsAt: Date?

    init(usedPercent: Double, windowSeconds: Double?, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.windowSeconds = windowSeconds
        self.resetsAt = resetsAt
    }
}

struct CodexLimitBucket: Sendable, Equatable {
    let label: String?
    let primary: CodexLimitWindow?
    let secondary: CodexLimitWindow?
}

enum CodexWindowMapping {
    static func windows(_ buckets: [CodexLimitBucket]) -> [UsageWindow] {
        buckets.flatMap { bucket in
            [(bucket.primary, WindowKind.fiveHour), (bucket.secondary, .weekly)].compactMap { entry in
                let (window, positionalDefault) = entry
                guard let window, let reset = window.resetsAt,
                      reset.timeIntervalSince1970.isFinite, window.usedPercent.isFinite else { return nil }
                let duration = window.windowSeconds.flatMap { $0.isFinite && $0 < Double(Int.max) ? $0 : nil }
                let kind = CodexWindowClassifier.kind(limitWindowSeconds: duration, positionalDefault: positionalDefault)
                // N1: Codex sends `used_percent` as it is; D2: a declared length that is not
                // 5 h or a week is kept, so its pace and history do not depend on the label.
                return UsageWindow(
                    kind: bucket.label.map { .other("\($0) \(kind.shortLabel)") } ?? kind,
                    utilization: window.usedPercent, resetSchedule: .scheduled(reset),
                    utilizationQuantumTenths: UtilizationQuantum.asDelivered(window.usedPercent),
                    declaredDuration: duration
                )
            }
        }
    }
}

/// Classifies Codex windows by the reported duration, with slot order as a fallback.
enum CodexWindowClassifier {
    static func kind(limitWindowSeconds seconds: Double?, positionalDefault: WindowKind) -> WindowKind {
        guard let seconds, seconds > 0 else { return positionalDefault }
        switch seconds {
        case 18_000:  return .fiveHour
        case 604_800: return .weekly
        default:      return .other(durationLabel(seconds: seconds))
        }
    }

    /// Human label for an unrecognized window duration, so a new Codex window (e.g. a daily
    /// or monthly limit) still renders honestly instead of being forced into 5h/weekly.
    static func durationLabel(seconds: Double) -> String {
        let hours = (seconds / 3600).rounded()
        if hours < 48 { return "\(Int(hours))h" }
        return "\(Int((seconds / 86_400).rounded()))d"
    }
}
