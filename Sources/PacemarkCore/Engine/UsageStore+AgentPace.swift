import Foundation

extension UsageStore: AgentPaceSource {
    private var agentUserHome: URL {
        borrowedHomes?.userHome ?? FileManager.default.homeDirectoryForCurrentUser
    }

    public func agentPaceInput(now: Date) -> AgentPaceInput {
        let userHome = agentUserHome
        let sourceIDs = providers.map(\.id).uniqued()
        var homesByAccount: [AccountKey: URL] = [:]
        var trackedHomes: [AgentTrackedHome] = []

        for source in sourceIDs {
            for account in accounts(for: source) {
                let reading = snapshot(for: account.key)
                let homeURL = agentHome(for: account, reading: reading, userHome: userHome,
                                        antigravitySource: reportAntigravitySource(for: reading))
                homesByAccount[account.key] = homeURL
                trackedHomes.append(.init(provider: source, homeURL: homeURL, isBuiltIn: account.isBuiltIn))
            }
        }

        let rows = providerOrder.flatMap { provider in
            var nextExtraOrdinal = 2
            return displayProjection(for: provider).rows.filter { !$0.isRemembered }.map { row in
                let account = accounts(for: row.key.providerID).first { $0.key == row.key } ?? row.account
                let snapshot = snapshot(for: row.key)
                let homeURL = homesByAccount[row.key]
                let ordinal = nextExtraOrdinal
                if !account.isBuiltIn { nextExtraOrdinal += 1 }
                var input = AgentPaceAccountInput(
                    account: account, userLabel: accountNameForEditing(account), ordinal: ordinal,
                    homeURL: homeURL, userHome: userHome,
                    snapshot: snapshot,
                    capability: isReplayingDemoCapture ? providerCapabilities[row.key.providerID]?.state
                        : scheduler.lastProbeCapability(for: row.key),
                    lastAttemptAt: scheduler.lastAttemptAt(for: row.key),
                    lastSuccessByPool: agentUsageObservations.dates(for: row.key, homeURL: homeURL, at: now)
                )
                if let failure = agentUsageObservations.failedHomes[row.key] {
                    input.failedSource = .init(
                        url: failure.url, userHome: userHome,
                        lastSuccessByPool: agentUsageObservations.dates(for: row.key, homeURL: failure.url, at: now)
                    )
                }
                return input
            }
        }
        let readT3Instances: @Sendable () -> T3InstanceIndex?
        if let borrowedHomes {
            readT3Instances = borrowedHomes.readT3Instances
        } else {
            readT3Instances = { nil }
        }
        return AgentPaceInput(accounts: rows, now: now, trackedHomes: trackedHomes, readT3Instances: readT3Instances)
    }

    func recordAgentProbeOutcome(_ result: UsageProviderFetchResult, for key: AccountKey) {
        if result.snapshot.freshness == .live {
            agentUsageObservations.failedHomes[key] = nil
        } else if let account = accounts(for: key.providerID).first(where: { $0.key == key }) {
            let home = agentFailedHome(for: account, result: result, userHome: agentUserHome)
            agentUsageObservations.failedHomes[key] = .init(url: home)
        }
    }

    func recordAgentUsageObservation(
        _ reading: UsageSnapshot, target: UsageProbeTarget?, for key: AccountKey, at date: Date
    ) {
        guard reading.freshness == .live,
              let account = accounts(for: key.providerID).first(where: { $0.key == key }) else { return }
        let userHome = agentUserHome
        let home: URL?
        if let target {
            home = agentHome(for: target, account: account, userHome: userHome)
        } else {
            home = agentHome(for: account, reading: reading, userHome: userHome,
                             antigravitySource: reading.antigravitySource)
        }
        agentUsageObservations.record(reading, for: key, homeURL: home, at: date)
    }

    private func agentFailedHome(
        for account: ProviderAccount, result: UsageProviderFetchResult, userHome: URL
    ) -> URL? {
        if let target = result.probeTarget {
            return agentHome(for: target, account: account, userHome: userHome)
        }
        let outcome = result.snapshot.readingHealth.failure?.providerSetupOutcome
        switch account.providerID {
        case .antigravity:
            return antigravityHome(for: outcome?.antigravitySignInTarget, userHome: userHome)
        case .cursor:
            switch outcome {
            case .cursorCLIMissing, .cursorAuthAbsent, .cursorTrustRequired, .cursorMCPApprovalRequired,
                 .cursorUnknownUI, .cursorTransientCapture:
                return configuredAgentHome(for: account, userHome: userHome, usesLegacyCursor: true)
            case .grokCLIMissing, .grokUpdateRequired, .grokAuthAbsent, .grokPermissionDenied,
                 .grokUnsafePermissions, .grokMalformedAuth, .grokCredentialIO, .grokRejectedAuth, .grokTransientCapture:
                return configuredAgentHome(for: account, userHome: userHome)
            default:
                return nil
            }
        default:
            // Fixed-source providers bind the attempt to its configured account home.
            return configuredAgentHome(for: account, userHome: userHome)
        }
    }

    private func agentHome(for target: UsageProbeTarget, account: ProviderAccount, userHome: URL) -> URL? {
        switch target {
        case .home(let home): return home
        case .antigravity(let source): return antigravityHome(for: source, userHome: userHome)
        case .cursorLegacy: return configuredAgentHome(for: account, userHome: userHome, usesLegacyCursor: true)
        case .grokAgent: return configuredAgentHome(for: account, userHome: userHome)
        }
    }

    private func antigravityHome(for source: AntigravitySignInTarget?, userHome: URL) -> URL? {
        switch source {
        case .system: return userHome.appendingPathComponent(".gemini", isDirectory: true)
        case .t3Instance(let hash):
            return T3Installation.antigravityDataDirectory(userHome: userHome, instanceHash: hash)
        case .t3Managed, nil: return nil
        }
    }

    private func reportAntigravitySource(for reading: UsageSnapshot) -> AntigravitySignInTarget? {
        guard reading.providerID == .antigravity else { return nil }
        if reading.accountHealth.confirmsSignOut,
           let target = reading.readingHealth.failure?.providerSetupOutcome?.antigravitySignInTarget {
            return target
        }
        // A cached reading with no source can predate a source change. Use the current
        // selection for the row only when there is no captured reading to attribute.
        return reading.antigravitySource ?? (reading.capturedAt == nil ? antigravitySignInTarget : nil)
    }

    private func agentHome(
        for account: ProviderAccount, reading: UsageSnapshot, userHome: URL,
        antigravitySource: AntigravitySignInTarget?
    ) -> URL? {
        if account.providerID == .antigravity { return antigravityHome(for: antigravitySource, userHome: userHome) }
        return configuredAgentHome(
            for: account, userHome: userHome,
            usesLegacyCursor: account.providerID == .cursor && agentUsesLegacyCursor(reading, for: account.key)
        )
    }

    private func configuredAgentHome(
        for account: ProviderAccount, userHome: URL, usesLegacyCursor: Bool = false
    ) -> URL? {
        if account.providerID == .codex {
            if account.isBuiltIn, let home = accountRegistry?.codexDefaultHome { return home }
            if let owned = PacemarkOwnedHome(account), let home = accountStorage.codexHome(for: owned) { return home }
        }
        let configuration = ProviderAccountConfiguration.make(for: account, userHome: userHome)
        return AgentAccountHome.url(
            for: account, configuration: configuration, userHome: userHome,
            usesLegacyCursor: usesLegacyCursor
        )
    }

    private func agentUsesLegacyCursor(_ reading: UsageSnapshot, for key: AccountKey) -> Bool {
        if reading.windows.contains(where: AgentWindowRoles.isCursorPanelWindow) { return true }
        switch reading.readingHealth.failure?.providerSetupOutcome {
        case .cursorCLIMissing, .cursorAuthAbsent, .cursorTrustRequired, .cursorMCPApprovalRequired,
             .cursorUnknownUI, .cursorTransientCapture:
            return true
        default:
            return providers.contains { $0.accountKey == key && $0 is CursorProvider }
        }
    }
}

/// Accepted reads for agent diagnostics live in memory independently of quota continuity.
struct AgentUsageObservations {
    struct FailedHome {
        // A failed attempt can have an unknown home.
        let url: URL?
    }

    private struct Key: Hashable {
        let account: AccountKey
        let homePath: String
        let pool: AgentPool?
    }

    private struct Observation {
        let date: Date
        let identity: AccountIdentity?
    }

    private static let maximumRecords = 256
    private static let maximumAge: TimeInterval = 30 * 86_400
    private var records: [Key: Observation] = [:]
    var failedHomes: [AccountKey: FailedHome] = [:]

    mutating func remove(for account: AccountKey) {
        records = records.filter { $0.key.account != account }
        failedHomes[account] = nil
    }

    mutating func record(_ reading: UsageSnapshot, for account: AccountKey, homeURL: URL?, at now: Date) {
        let cutoff = now.addingTimeInterval(-Self.maximumAge)
        records = records.filter { $0.value.date > cutoff }
        let previousIdentity = records.first { $0.key.account == account && $0.value.identity != nil }?.value.identity
        let identity = reading.identity?.identity
        if let identity, identity != previousIdentity { remove(for: account) }
        guard let homePath = homeURL?.standardizedFileURL.path else { return }

        var dates: [AgentPool?: Date] = [:]
        for window in reading.windows where window.freshness == .live {
            guard let date = window.observedAt ?? reading.capturedAt else { continue }
            dates[nil] = max(dates[nil] ?? date, date)
            if account.providerID == .antigravity, let label = AntigravityRowLabels.parse(window.kind) {
                let pool: AgentPool = label.pool == .gemini ? .gemini : .claudeGPT
                dates[pool] = max(dates[pool] ?? date, date)
            }
        }
        if let capturedAt = reading.capturedAt { dates[nil] = capturedAt }
        for (pool, date) in dates where date > cutoff {
            let key = Key(account: account, homePath: homePath, pool: pool)
            if let prior = records[key], prior.date > date { continue }
            records[key] = Observation(date: date, identity: identity ?? previousIdentity)
        }
        if records.count > Self.maximumRecords {
            let oldest = records.sorted { $0.value.date < $1.value.date }.prefix(records.count - Self.maximumRecords)
            for record in oldest { records.removeValue(forKey: record.key) }
        }
    }

    func dates(for account: AccountKey, homeURL: URL?, at now: Date) -> [AgentPool?: Date] {
        guard let homePath = homeURL?.standardizedFileURL.path else { return [:] }
        let cutoff = now.addingTimeInterval(-Self.maximumAge)
        return records.reduce(into: [:]) { dates, record in
            let (key, observation) = record
            if key.account == account, key.homePath == homePath, observation.date > cutoff {
                dates[key.pool] = observation.date
            }
        }
    }
}
