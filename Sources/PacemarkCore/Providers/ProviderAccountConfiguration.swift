import Foundation

/// Inspectable production routing for one provider/account pair. The composition root
/// consumes this value to build concrete providers; tests can verify identity and exact
/// paths without spawning a CLI, touching Keychain, or making a network request.
public struct ProviderAccountConfiguration: Sendable, Equatable {
    public let accountKey: AccountKey
    public let claudeConfigDirectory: URL?
    public let claudeWorkspaceDirectory: URL?
    public private(set) var codexHome: CodexHome? = nil

    public var codexHomeDirectory: URL? { codexHome?.directory }
    public let grokHomeDirectory: URL?
    /// KTD10: `.builtIn` for the built-in OpenCode account (its four XDG variables are unset,
    /// so it reads the default home a plain Terminal `opencode` uses), `.isolated` for an
    /// extra, nil for every other provider.
    public private(set) var opencodeHome: OpenCodeAccountHome? = nil

    /// The four XDG folders an extra OpenCode account exports; nil for the built-in account.
    public var opencodeDataHome: URL? { opencodeXDGDirectory("XDG_DATA_HOME") }
    public var opencodeConfigHome: URL? { opencodeXDGDirectory("XDG_CONFIG_HOME") }
    public var opencodeCacheHome: URL? { opencodeXDGDirectory("XDG_CACHE_HOME") }
    public var opencodeStateHome: URL? { opencodeXDGDirectory("XDG_STATE_HOME") }

    private func opencodeXDGDirectory(_ variable: String) -> URL? {
        opencodeHome?.xdgValues[variable].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    public static func make(
        for account: ProviderAccount,
        userHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        accountsBase: URL = AccountStorage.baseDirectoryURL,
        builtInClaudeWorkspace: URL = ClaudeUsageWorkspace.defaultDirectoryURL,
        configuredCodexHome: String? = CodexCLI.configuredHome
    ) -> ProviderAccountConfiguration {
        if account.providerID == .codex {
            let home = CodexHome.resolve(
                for: account, defaultHome: CodexCLI.defaultHome(userHome: userHome, configuredHome: configuredCodexHome),
                ownedHome: { AccountStorage.accountDirectoryURL(for: $0.account, baseDirectoryURL: accountsBase) }
            )
            return .init(
                accountKey: account.key, claudeConfigDirectory: nil, claudeWorkspaceDirectory: nil,
                codexHome: home,
                grokHomeDirectory: nil
            )
        }
        switch account.providerID {
        case .claude:
            if account.isBuiltIn {
                return .init(
                    accountKey: account.key,
                    claudeConfigDirectory: nil,
                    claudeWorkspaceDirectory: builtInClaudeWorkspace,
                    grokHomeDirectory: nil
                )
            }
            let root = AccountStorage.accountDirectoryURL(for: account, baseDirectoryURL: accountsBase)
            return .init(
                accountKey: account.key,
                claudeConfigDirectory: account.borrowedHome?.path.url ?? root.appendingPathComponent("config", isDirectory: true),
                claudeWorkspaceDirectory: root.appendingPathComponent("workspace", isDirectory: true),
                grokHomeDirectory: nil
            )
        case .grok:
            if account.isBuiltIn {
                return .init(
                    accountKey: account.key,
                    claudeConfigDirectory: nil,
                    claudeWorkspaceDirectory: nil,
                    grokHomeDirectory: nil
                )
            }
            let root = AccountStorage.accountDirectoryURL(for: account, baseDirectoryURL: accountsBase)
            return .init(
                accountKey: account.key,
                claudeConfigDirectory: nil,
                claudeWorkspaceDirectory: nil,
                grokHomeDirectory: root
            )
        case .opencode:
            return .init(
                accountKey: account.key,
                claudeConfigDirectory: nil,
                claudeWorkspaceDirectory: nil,
                grokHomeDirectory: nil,
                opencodeHome: AccountStorage.opencodeAccountHome(for: account, baseDirectoryURL: accountsBase)
            )
        default:
            return .init(
                accountKey: account.key,
                claudeConfigDirectory: nil,
                claudeWorkspaceDirectory: nil,
                grokHomeDirectory: nil
            )
        }
    }
}
