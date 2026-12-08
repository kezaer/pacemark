import Foundation

public protocol AgentPaceSource: AnyObject {
    @MainActor func agentPaceInput(now: Date) -> AgentPaceInput
}

public struct AgentTrackedHome: Sendable, Equatable {
    public let provider: ProviderID
    public let homeURL: URL
    public let isBuiltIn: Bool

    public init(provider: ProviderID, homeURL: URL, isBuiltIn: Bool) {
        self.provider = provider
        self.homeURL = homeURL
        self.isBuiltIn = isBuiltIn
    }
}

public struct AgentPaceInput: Sendable {
    let accounts: [AgentPaceAccountInput]
    let now: Date
    /// Registration uses engine accounts, including switched-off and merged sources.
    public let trackedHomes: [AgentTrackedHome]

    public init(accounts: [AgentPaceAccountInput], now: Date, trackedHomes: [AgentTrackedHome] = []) {
        self.accounts = accounts
        self.now = now
        self.trackedHomes = trackedHomes
    }
}

public struct AgentPaceAccountInput: Sendable {
    let account: String
    let home: String
    let snapshot: UsageSnapshot
    let health: AccountHealth

    public init(
        account: ProviderAccount, userLabel: String, ordinal: Int, homeURL: URL?, userHome: URL,
        snapshot: UsageSnapshot, health: AccountHealth? = nil
    ) {
        self.account = AgentAccountLabel.resolve(userLabel, for: account, ordinal: ordinal)
        self.home = homeURL.map { AgentAccountHome.exportedPath($0, userHome: userHome) } ?? "unavailable"
        self.snapshot = snapshot
        self.health = health ?? snapshot.accountHealth
    }
}

public enum AgentPaceReport {
    public static func entries(_ input: AgentPaceInput, provider: ProviderID?) -> [AgentPaceEntry] {
        input.accounts.flatMap { account -> [AgentPaceEntry] in
            let id = account.snapshot.providerID.subscriptionCardID
            guard provider == nil || provider == id else { return [] }
            return entries(for: account, provider: id, now: input.now)
        }
    }

    public static func encodeAccounts(_ entries: [AgentPaceEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Report(accounts: entries))
    }

    private struct Report: Encodable {
        let accounts: [AgentPaceEntry]
    }

    private static func entries(
        for account: AgentPaceAccountInput, provider: ProviderID, now: Date
    ) -> [AgentPaceEntry] {
        let snapshot = account.snapshot
        guard snapshot.windows.contains(where: AgentWindowRoles.isUsable) else {
            return [AgentPaceEntry(provider: provider.raw, account: account.account, home: account.home,
                                   observedAt: nil, main: nil, fiveHour: nil, fable: nil, pool: nil,
                                   unreadable: AgentUnreadableReason(health: account.health))]
        }
        return AgentWindowRoles.resolve(snapshot, now: now).map { roles in
            let main = roles.main.flatMap { longWindow($0, capturedAt: snapshot.capturedAt, now: now) }
            let fiveHour = roles.fiveHour.flatMap {
                // Continuity restores OpenCode’s kind but does not persist its rolling flag.
                AgentPaceMath.fiveHour(window: $0, capturedAt: snapshot.capturedAt, now: now,
                                       allowsForecast: provider != .opencode)
            }
            let fable = roles.fable.flatMap { longWindow($0, capturedAt: snapshot.capturedAt, now: now) }
            let primaryWindow = roles.main?.window ?? roles.fiveHour ?? roles.fable?.window
            return AgentPaceEntry(provider: provider.raw, account: account.account, home: account.home,
                                  observedAt: primaryWindow?.observedAt ?? snapshot.capturedAt,
                                  main: main, fiveHour: fiveHour, fable: fable, pool: roles.pool, unreadable: nil)
        }
    }

    private static func longWindow(
        _ role: AgentWindowRoles.LongWindow, capturedAt: Date?, now: Date
    ) -> AgentPaceMain? {
        let window = role.window
        let observedAt = window.observedAt ?? capturedAt
        if PaceEligibility.isUnusedPool(window, now: observedAt ?? now) {
            return AgentPaceMain(period: role.period, pace: nil, usedPercent: 0,
                                 resetsInHours: nil, exhaustedUntil: nil)
        }
        let reset = window.resetSchedule.deadline
        if reset.map({ !($0 > now) }) == true || window.resetSchedule.unresolvedReason == .elapsed {
            return role.period.map {
                AgentPaceMain(period: $0, pace: nil, usedPercent: nil, resetsInHours: nil, exhaustedUntil: nil)
            }
        }
        let pace = role.period.flatMap { _ in AgentPaceMath.mainPace(window: window, at: observedAt, now: now) }
        return AgentPaceMain(
            period: role.period,
            pace: pace.map(AgentPaceMath.rounded),
            usedPercent: UsagePercentageMode.used.displayedPercentage(for: window),
            resetsInHours: reset.flatMap { Int(exactly: ($0.timeIntervalSince(now) / 3600).rounded()) },
            exhaustedUntil: AgentPaceMath.exhausted(window) ? reset : nil
        )
    }
}
