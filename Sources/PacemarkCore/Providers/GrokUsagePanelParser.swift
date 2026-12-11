import Foundation

public struct GrokUsagePanelReading: Sendable, Equatable {
    let window: UsageWindow
    let plan: String
    let observedAt: Date
}

enum GrokUsagePanelParser {
    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let kind = GrokPeriodType.kind("weekly", duration: 7 * 24 * 60 * 60)

    static func isOpen(_ text: String) -> Bool {
        let tabs = /Context\s+usage\s*[|│]?\s*Usage\s+limit\s*[|│]?\s*Session\s+info/
        return text.contains(tabs) && text.contains(/\bEsc(?:\s*:\s*|\s+)close\b/)
    }

    static func parse(_ text: String, observedAt: Date, timeZone: TimeZone = .current) -> GrokUsagePanelReading? {
        let header = /Weekly\s+limit\s*\(([^()\r\n│]{1,80})\)/
        guard isOpen(text), let title = text.matches(of: header).last else { return nil }
        let bar = /[█░▓▒▏▎▍▌▋▊▉▐][█░▓▒▏▎▍▌▋▊▉▐\s]*\s+(\d{1,3}(?:\.\d+)?)%/
        let section = text[title.range.upperBound...]
        let plan = title.1.trimmingCharacters(in: .whitespaces)
        guard !plan.isEmpty, let usage = section.firstMatch(of: bar),
              let used = Double(usage.1), (0...100).contains(used) else { return nil }

        let schedule = resetSchedule(in: section[usage.range.upperBound...], at: observedAt, timeZone: timeZone)
        return GrokUsagePanelReading(
            window: UsageWindow(kind: kind, utilization: used, resetSchedule: schedule,
                                utilizationQuantumTenths: UtilizationQuantum.asDelivered(used)),
            plan: plan,
            observedAt: observedAt
        )
    }

    private static func resetSchedule(in text: Substring, at now: Date, timeZone: TimeZone) -> ResetSchedule {
        let reset = /Resets:\s*([A-Za-z]+)\s+(\d{1,2}),\s*(\d{1,2}):(\d{2})(?!\d)/
        guard let match = text.firstMatch(of: reset) else {
            return .unresolved(text.contains("Resets:") ? .unparseable : .absent)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        guard let month = calendar.monthSymbols.firstIndex(where: { $0.caseInsensitiveCompare(String(match.1)) == .orderedSame }),
              let day = Int(match.2), (1...31).contains(day),
              let hour = Int(match.3), (0...23).contains(hour),
              let minute = Int(match.4), (0...59).contains(minute),
              let next = calendar.nextDate(
                after: now,
                matching: DateComponents(month: month + 1, day: day, hour: hour, minute: minute),
                matchingPolicy: .strict
              ) else { return .unresolved(.unparseable) }
        return next.timeIntervalSince(now) <= ResetSchedulePolicy.fallbackLifetime(for: kind)
            ? .scheduled(next) : .unresolved(.implausible)
    }
}
