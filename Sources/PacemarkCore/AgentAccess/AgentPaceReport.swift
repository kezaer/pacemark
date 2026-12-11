import Foundation

public protocol AgentPaceSource: AnyObject {
    @MainActor func agentPaceInput(now: Date) -> AgentPaceInput
}

public struct AgentTrackedHome: Sendable, Equatable {
    public let provider: ProviderID
    public let homeURL: URL?
    public let isBuiltIn: Bool

    public init(provider: ProviderID, homeURL: URL?, isBuiltIn: Bool) {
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
    /// Read when the report is built, so it runs off the main actor and only for a report that has accounts.
    let readT3Instances: @Sendable () -> T3InstanceIndex?

    public init(
        accounts: [AgentPaceAccountInput], now: Date, trackedHomes: [AgentTrackedHome] = [],
        readT3Instances: @escaping @Sendable () -> T3InstanceIndex? = { nil }
    ) {
        self.accounts = accounts
        self.now = now
        self.trackedHomes = trackedHomes
        self.readT3Instances = readT3Instances
    }
}

public struct AgentPaceAccountInput: Sendable {
    let account: String
    let home: String
    let homeURL: URL?
    let snapshot: UsageSnapshot
    let health: AccountHealth
    let capability: ProviderCapabilityState?
    let lastAttemptAt: Date?
    let lastObservation: UsageObservation
    var latestObservation: Date {
        snapshot.capturedAt ?? snapshot.windows.compactMap(\.observedAt).max() ?? .distantPast
    }

    public init(
        account: ProviderAccount, userLabel: String, ordinal: Int, homeURL: URL?, userHome: URL,
        snapshot: UsageSnapshot, health: AccountHealth? = nil,
        capability: ProviderCapabilityState? = nil, lastAttemptAt: Date? = nil,
        lastObservation: UsageObservation? = nil
    ) {
        self.account = AgentAccountLabel.resolve(userLabel, for: account, ordinal: ordinal)
        self.home = homeURL.map { AgentAccountHome.exportedPath($0, userHome: userHome) } ?? "unavailable"
        self.homeURL = homeURL
        self.snapshot = snapshot
        self.health = health ?? snapshot.accountHealth
        self.capability = capability
        self.lastAttemptAt = lastAttemptAt
        self.lastObservation = lastObservation ?? UsageObservation(snapshot)
    }
}

public enum AgentPaceReport {
    public static func entries(_ input: AgentPaceInput, provider: ProviderID?) -> [AgentPaceEntry] {
        let accounts = input.accounts.filter { provider == nil || $0.snapshot.providerID.subscriptionCardID == provider }
        let groups = Dictionary(grouping: accounts, by: HomeKey.init)
        let t3 = accounts.isEmpty ? nil : input.readT3Instances()
        return accounts.map(HomeKey.init).uniqued().flatMap { key in
            let group = groups[key, default: []]
            let instances = group.lazy.compactMap(\.homeURL).first.flatMap { home in
                t3?.instanceIDs(provider: key.provider, home: home)
            } ?? []
            return entries(for: group, provider: key.provider, now: input.now, t3Instances: instances)
        }
    }

    private struct HomeKey: Hashable {
        let provider: ProviderID
        let home: String

        init(_ account: AgentPaceAccountInput) {
            provider = account.snapshot.providerID.subscriptionCardID
            home = account.home
        }
    }

    public static func encodeAccounts(
        _ entries: [AgentPaceEntry], bundleInfo: [String: Any] = Bundle.main.infoDictionary ?? [:]
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Report(accounts: entries, pacemark: .init(
            version: bundleInfo["CFBundleShortVersionString"] as? String ?? "unknown",
            build: bundleInfo["CFBundleVersion"] as? String ?? "unknown"
        )))
    }

    private struct Report: Encodable {
        struct Version: Encodable {
            let version: String
            let build: String
        }

        let accounts: [AgentPaceEntry]
        let pacemark: Version
    }

    private static func entries(
        for accounts: [AgentPaceAccountInput], provider: ProviderID, now: Date, t3Instances: [String]
    ) -> [AgentPaceEntry] {
        let ordered = accounts.sorted { $0.latestObservation > $1.latestObservation }
        guard let account = ordered.first else { return [] }
        if account.health.confirmsSignOut {
            return [unreadable(account, provider: provider, reason: .signedOut, t3Instances: t3Instances)]
        }
        let identities = Set(ordered.compactMap { source -> AccountIdentity? in
            guard let identity = source.snapshot.identity?.identity, identity.strength == .strong,
                  identity.digestVersion == AccountIdentity.currentDigestVersion else { return nil }
            return identity.displayMatchKey
        })
        // A verified account change makes the previous login's windows irrelevant to this home.
        let candidates = identities.count > 1 ? [account] : ordered
        let readings = candidates.filter {
            !$0.health.confirmsSignOut && $0.snapshot.windows.contains(where: AgentWindowRoles.isUsable)
        }.flatMap { account in
            AgentWindowRoles.resolve(account.snapshot, now: now).map { (roles: $0, capturedAt: account.snapshot.capturedAt) }
        }
        guard !readings.isEmpty else {
            return [unreadable(account, provider: provider, reason: .unavailable, t3Instances: t3Instances)]
        }

        return readings.map(\.roles.pool).uniqued().map { pool in
            let matching = readings.filter { $0.roles.pool == pool }
            let mainRole = AgentWindowRoles.tightest(matching.compactMap(\.roles.main), now: now)
            let fiveHourReading = matching.first { $0.roles.fiveHour != nil }
            let fableRole = matching.compactMap(\.roles.fable).first
            if pool != nil, mainRole == nil, fiveHourReading == nil {
                return unreadable(account, provider: provider, reason: .unavailable, pool: pool, t3Instances: t3Instances)
            }

            let main = mainRole.flatMap { longWindow($0, now: now) }
            let fiveHourWindow = fiveHourReading?.roles.fiveHour
            let fiveHour = fiveHourWindow.flatMap {
                // Continuity restores OpenCode’s kind but does not persist its rolling flag.
                AgentPaceMath.fiveHour(window: $0, capturedAt: fiveHourReading?.capturedAt, now: now,
                                       allowsForecast: provider != .opencode)
            }
            let fable = fableRole.flatMap { longWindow($0, now: now) }
            let fiveHourObservedAt = fiveHourWindow?.observedAt ?? fiveHourReading?.capturedAt
            let observations = [
                main == nil ? nil : mainRole?.observedAt,
                fiveHour == nil ? nil : fiveHourObservedAt,
                fable == nil ? nil : fableRole?.observedAt
            ].compactMap { $0 }
            let observedAt = observations.min() ?? mainRole?.observedAt ?? fiveHourObservedAt ?? matching.first?.capturedAt
            return AgentPaceEntry(provider: provider.raw, account: account.account, home: account.home,
                                  observedAt: observedAt, main: main, fiveHour: fiveHour, fable: fable,
                                  pool: pool, unreadable: nil, t3Instances: t3Instances)
        }
    }

    private static func unreadable(
        _ account: AgentPaceAccountInput, provider: ProviderID, reason: AgentUnreadableReason,
        pool: AgentPool? = nil, t3Instances: [String]
    ) -> AgentPaceEntry {
        AgentPaceEntry(
            provider: provider.raw, account: account.account, home: account.home,
            observedAt: nil, main: nil, fiveHour: nil, fable: nil, pool: pool,
            unreadable: (reason, AgentPaceDetail(account: account, pool: pool)), t3Instances: t3Instances
        )
    }

    private static func longWindow(
        _ role: AgentWindowRoles.LongWindow, now: Date
    ) -> AgentPaceMain? {
        let window = role.window
        let observedAt = role.observedAt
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
