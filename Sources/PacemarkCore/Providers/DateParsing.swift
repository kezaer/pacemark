import Foundation

/// ISO 8601 parsing tolerant of fractional seconds.
public enum DateParsing {
    public static func iso8601(_ string: String?) -> Date? {
        guard let string else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: string) { return d }
        return ISO8601DateFormatter().date(from: string)
    }
}
