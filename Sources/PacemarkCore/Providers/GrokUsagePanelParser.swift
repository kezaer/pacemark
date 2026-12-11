import Foundation

public struct GrokUsagePanelReading: Sendable, Equatable {
    let window: UsageWindow
    let plan: String
    let observedAt: Date
}

enum GrokUsagePanelParser {
    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let kind = GrokPeriodType.kind("weekly", duration: 7 * 24 * 60 * 60)

    nonisolated(unsafe) private static let tabs = /Context\s+usage\s*[|│]?\s*Usage\s+limit\s*[|│]?\s*Session\s+info/
    nonisolated(unsafe) private static let footer = /(?:Tab switch\s*[│|]\s*)?(?:↑\/↓ scroll\s*[│|]\s*)?(?:c copy session ID\s*[│|]\s*)?Esc(?:\s*:\s*|\s+)close/
    nonisolated(unsafe) private static let header = /Weekly\s+limit\s*\(([^()\r\n│]{1,80})\)/
    nonisolated(unsafe) private static let bar = /[█░▓▒▏▎▍▌▋▊▉▐]+\s+(\d{1,3}(?:\.\d+)?)%/
    nonisolated(unsafe) private static let reset = /Resets:\s*([A-Za-z]+)\s+(\d{1,2}),\s*(\d{1,2}):(\d{2})(?:\s+(?i:(AM|PM)))?/

    static func isOpen(_ text: String) -> Bool {
        let rows = panelRows(text)
        return rows.contains { $0.wholeMatch(of: tabs) != nil }
            && rows.contains { $0.wholeMatch(of: footer) != nil }
    }

    static func isPanelRow(_ row: String) -> Bool {
        row.wholeMatch(of: tabs) != nil || row.wholeMatch(of: footer) != nil
            || row.wholeMatch(of: header) != nil || row.wholeMatch(of: bar) != nil
            || row.wholeMatch(of: reset) != nil || row == "Loading session usage…"
            || row == "Session usage: no model calls yet in this session."
    }

    static func parse(_ text: String, observedAt: Date, timeZone: TimeZone = .current) -> GrokUsagePanelReading? {
        let rows = panelRows(text)
        guard let first = rows.firstIndex(where: { $0.wholeMatch(of: tabs) != nil }),
              let last = rows[(first + 1)...].firstIndex(where: { $0.wholeMatch(of: footer) != nil })
        else { return nil }
        let headers = rows[(first + 1)..<last].indices.filter { rows[$0].wholeMatch(of: header) != nil }
        guard headers.count == 1, let index = headers.first, index + 1 < last,
              let title = rows[index].wholeMatch(of: header),
              let usage = rows[index + 1].wholeMatch(of: bar),
              let used = Double(usage.1), (0...100).contains(used)
        else { return nil }
        // The bar and optional reset are adjacent weekly details. The first
        // other row ends the section, even if its label is new to Pacemark.
        let plan = title.1.trimmingCharacters(in: .whitespaces)
        guard !plan.isEmpty else { return nil }
        let schedule: ResetSchedule
        if index + 2 < last, rows[index + 2].hasPrefix("Resets:") {
            guard let parsed = resetSchedule(in: rows[index + 2], at: observedAt, timeZone: timeZone)
            else { return nil }
            schedule = parsed
        } else {
            schedule = .unresolved(.absent)
        }
        return GrokUsagePanelReading(
            window: UsageWindow(kind: kind, utilization: used, resetSchedule: schedule,
                                utilizationQuantumTenths: UtilizationQuantum.asDelivered(used)),
            plan: plan,
            observedAt: observedAt
        )
    }

    private static func panelRows(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap {
            let row = $0.trimmingCharacters(in: CharacterSet(charactersIn: "│ \t"))
            return row.isEmpty ? nil : row
        }
    }

    private static func resetSchedule(in text: String, at now: Date, timeZone: TimeZone) -> ResetSchedule? {
        guard let match = text.wholeMatch(of: reset), let clockHour = Int(match.3),
              let minute = Int(match.4), (0...59).contains(minute) else { return nil }
        let hour: Int
        if let period = match.5 {
            guard (1...12).contains(clockHour) else { return nil }
            hour = clockHour % 12 + (period.uppercased() == "PM" ? 12 : 0)
        } else {
            guard (0...23).contains(clockHour) else { return nil }
            hour = clockHour
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        guard let month = calendar.monthSymbols.firstIndex(where: { $0.caseInsensitiveCompare(String(match.1)) == .orderedSame }),
              let day = Int(match.2), (1...31).contains(day),
              let next = calendar.nextDate(
                after: now,
                matching: DateComponents(month: month + 1, day: day, hour: hour, minute: minute),
                matchingPolicy: .strict
              ) else { return nil }
        return next.timeIntervalSince(now) <= ResetSchedulePolicy.fallbackLifetime(for: kind)
            ? .scheduled(next) : .unresolved(.implausible)
    }
}
