import Foundation

public enum AgentPacePeriod: String, Encodable, Sendable {
    case weekly, monthly
}

public enum AgentPool: String, Encodable, Sendable {
    case gemini
    case claudeGPT = "claude_gpt"
}

public enum AgentUnreadableReason: String, Encodable, Sendable {
    case signedOut = "signed_out"
    case unavailable
}

public struct AgentPaceMain: Encodable, Equatable, Sendable {
    public let period: AgentPacePeriod?
    public let pace: Double?
    public let usedPercent: Int?
    public let resetsInHours: Int?
    public let exhaustedUntil: Date?

    private enum CodingKeys: String, CodingKey {
        case period, pace
        case usedPercent = "used_pct"
        case resetsInHours = "resets_in_hours"
        case exhaustedUntil = "exhausted_until"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(period, forKey: .period)
        if let pace, let decimal = Decimal(string: String(format: "%.2f", pace),
                                           locale: Locale(identifier: "en_US_POSIX")) {
            try container.encode(decimal, forKey: .pace)
        }
        try container.encodeIfPresent(usedPercent, forKey: .usedPercent)
        try container.encodeIfPresent(resetsInHours, forKey: .resetsInHours)
        try container.encodeIfPresent(exhaustedUntil, forKey: .exhaustedUntil)
    }
}

public enum AgentFiveHour: Encodable, Equatable, Sendable {
    case runsOut(minutes: Int)
    case exhausted(until: Date)

    private enum CodingKeys: String, CodingKey {
        case runsOutInMinutes = "runs_out_in_min"
        case exhaustedUntil = "exhausted_until"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .runsOut(let minutes): try container.encode(minutes, forKey: .runsOutInMinutes)
        case .exhausted(let deadline): try container.encode(deadline, forKey: .exhaustedUntil)
        }
    }
}

public struct AgentPaceEntry: Encodable, Equatable, Sendable {
    public let provider: String
    public let account: String
    public let home: String
    public let observedAt: Date?
    public let main: AgentPaceMain?
    public let fiveHour: AgentFiveHour?
    public let fable: AgentPaceMain?
    public let pool: AgentPool?
    public let unreadable: AgentUnreadableReason?

    private enum CodingKeys: String, CodingKey {
        case provider, account, home, main, fable, pool, unreadable
        case observedAt = "observed_at"
        case fiveHour = "five_hour"
    }
}
