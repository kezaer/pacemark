import Foundation

extension UsageStore: AgentPaceSource {
    public func agentPaceInput(now: Date) -> AgentPaceInput {
        let userHome = borrowedHomes?.userHome ?? FileManager.default.homeDirectoryForCurrentUser
        let sourceIDs = providers.map(\.id).uniqued()
        var homesByAccount: [AccountKey: URL] = [:]
        var trackedHomes: [AgentTrackedHome] = []

        for source in sourceIDs {
            for account in accounts(for: source) {
                let homeURL = agentHome(for: account, userHome: userHome)
                homesByAccount[account.key] = homeURL
                // Registration can write config. Borrowed Claude homes only supply pace.
                if source == .claude, account.borrowedHome != nil { continue }
                trackedHomes.append(.init(provider: source, homeURL: homeURL, isBuiltIn: account.isBuiltIn))
            }
        }

        let rows = providerOrder.flatMap { provider in
            var nextExtraOrdinal = 2
            var displayed = displayProjection(for: provider).rows.filter { !$0.isRemembered }
            // Routing is per home even when two Claude logins share one desktop row.
            if provider == .claude {
                let engine = accounts(for: provider)
                for account in engine where isMergedAway(account.key) {
                    if account.borrowedHome != nil || engine.contains(where: {
                        $0.key == displayKey(for: account.key) && $0.borrowedHome != nil
                    }) {
                        displayed.append(DisplayAccount(account: account, kind: .engine))
                    }
                }
            }
            return displayed.map { row in
                let account = accounts(for: row.key.providerID).first { $0.key == row.key } ?? row.account
                let snapshot = snapshot(for: row.key)
                let ordinal = nextExtraOrdinal
                if !account.isBuiltIn { nextExtraOrdinal += 1 }
                return AgentPaceAccountInput(
                    account: account, userLabel: accountNameForEditing(account), ordinal: ordinal,
                    homeURL: homesByAccount[row.key], userHome: userHome,
                    snapshot: snapshot,
                    capability: isReplayingDemoCapture ? providerCapabilities[row.key.providerID]?.state
                        : scheduler.lastProbeCapability(for: row.key),
                    lastAttemptAt: scheduler.lastAttemptAt(for: row.key)
                )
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

    private func agentHome(for account: ProviderAccount, userHome: URL) -> URL? {
        if account.providerID == .antigravity {
            let reading = snapshot(for: account.key)
            // Unattributed cached readings can predate a source change. A current selection
            // only supplies a home before a reading has been captured.
            let source = reading.antigravitySource ?? (reading.capturedAt == nil ? antigravitySignInTarget : nil)
            switch source {
            case .system: return userHome.appendingPathComponent(".gemini", isDirectory: true)
            case .t3Instance(let hash):
                return T3Installation.antigravityDataDirectory(userHome: userHome, instanceHash: hash)
            case .t3Managed, nil: return nil
            }
        }
        if account.providerID == .codex {
            if account.isBuiltIn, let home = accountRegistry?.codexDefaultHome { return home }
            if let owned = PacemarkOwnedHome(account), let home = accountStorage.codexHome(for: owned) { return home }
        }
        let configuration = ProviderAccountConfiguration.make(for: account, userHome: userHome)
        return AgentAccountHome.url(
            for: account, configuration: configuration, userHome: userHome,
            usesLegacyCursor: account.providerID == .cursor && agentUsesLegacyCursor(for: account.key)
        )
    }

    private func agentUsesLegacyCursor(for key: AccountKey) -> Bool {
        let reading = snapshot(for: key)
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
