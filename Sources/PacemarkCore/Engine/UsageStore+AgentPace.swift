import Foundation

extension UsageStore: AgentPaceSource {
    public func agentPaceInput(now: Date) -> AgentPaceInput {
        let userHome = borrowedHomes?.userHome ?? FileManager.default.homeDirectoryForCurrentUser
        let sourceIDs = providers.map(\.id).uniqued()
        let antigravityInstall = sourceIDs.contains(.antigravity) ? agentAntigravityInstall() : nil
        var homesByAccount: [AccountKey: URL] = [:]
        var trackedHomes: [AgentTrackedHome] = []

        for source in sourceIDs {
            for account in accounts(for: source) {
                guard let homeURL = agentHome(for: account, userHome: userHome, antigravityInstall: antigravityInstall)
                else { continue }
                homesByAccount[account.key] = homeURL
                trackedHomes.append(.init(provider: source, homeURL: homeURL, isBuiltIn: account.isBuiltIn))
            }
        }

        let rows = providerOrder.flatMap { provider in
            var nextExtraOrdinal = 2
            return displayProjection(for: provider).rows.filter { !$0.isRemembered }.map { row in
                let account = accounts(for: row.key.providerID).first { $0.key == row.key } ?? row.account
                let snapshot = snapshot(for: row.key)
                let ordinal = nextExtraOrdinal
                if !account.isBuiltIn { nextExtraOrdinal += 1 }
                return AgentPaceAccountInput(
                    account: account, userLabel: accountNameForEditing(account), ordinal: ordinal,
                    homeURL: homesByAccount[row.key], userHome: userHome,
                    snapshot: snapshot
                )
            }
        }
        return AgentPaceInput(accounts: rows, now: now, trackedHomes: trackedHomes)
    }

    private func agentHome(
        for account: ProviderAccount, userHome: URL, antigravityInstall: T3AntigravityInstall?
    ) -> URL? {
        if account.providerID == .antigravity, antigravitySignInTarget?.isT3Managed == true,
           antigravityInstall == nil { return nil }
        if account.providerID == .codex {
            if account.isBuiltIn, let home = accountRegistry?.codexDefaultHome { return home }
            if let owned = PacemarkOwnedHome(account), let home = accountStorage.codexHome(for: owned) { return home }
        }
        let configuration = ProviderAccountConfiguration.make(for: account, userHome: userHome)
        return AgentAccountHome.url(
            for: account, configuration: configuration, userHome: userHome,
            usesLegacyCursor: account.providerID == .cursor && agentUsesLegacyCursor(for: account.key),
            antigravityInstall: antigravityInstall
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

    private func agentAntigravityInstall() -> T3AntigravityInstall? {
        // T3 discovery here uses only install metadata. Never resolve a launch plan, which
        // can create or link a probe home. Isolated stores have no live home environment.
        guard let home = borrowedHomes?.userHome else { return nil }
        let installation = T3Installation(userHome: home)
        switch antigravitySignInTarget {
        case .system: return nil
        case .t3Instance(let hash): return installation.antigravity(instanceHash: hash)
        case .t3Managed, nil: return installation.antigravity()
        }
    }
}
