import Foundation

public enum CodexTransport: Sendable, Equatable {
    case authFile(URL)
    case appServer(BorrowedHome)
}

/// Inspectable production routing for one provider/account pair. The composition root
/// consumes this value to build concrete providers; tests can verify identity and exact
/// paths without spawning a CLI, touching Keychain, or making a network request.
public struct ProviderAccountConfiguration: Sendable, Equatable {
    public let accountKey: AccountKey
    public let claudeConfigDirectory: URL?
    public let claudeWorkspaceDirectory: URL?
    public private(set) var codexHome: CodexHome? = nil

    public var codexHomeDirectory: URL? { codexHome?.directory }
    public var codexAuthFile: URL? { codexHome?.authFile }

    public var codexTransport: CodexTransport? {
        if let home = codexHome?.borrowedHome { return .appServer(home) }
        return codexAuthFile.map(CodexTransport.authFile)
    }

    public let grokHomeDirectory: URL?
    public let grokAuthFile: URL?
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
        if account.providerID == .codex || account.borrowedHome != nil {
            let home = CodexHome.resolve(
                for: account, defaultHome: CodexCLI.defaultHome(userHome: userHome, configuredHome: configuredCodexHome),
                ownedHome: { AccountStorage.accountDirectoryURL(for: $0.account, baseDirectoryURL: accountsBase) }
            )
            return .init(
                accountKey: account.key, claudeConfigDirectory: nil, claudeWorkspaceDirectory: nil,
                codexHome: home,
                grokHomeDirectory: nil, grokAuthFile: nil
            )
        }
        switch account.providerID {
        case .claude:
            if account.isBuiltIn {
                return .init(
                    accountKey: account.key,
                    claudeConfigDirectory: nil,
                    claudeWorkspaceDirectory: builtInClaudeWorkspace,
                    grokHomeDirectory: nil,
                    grokAuthFile: nil
                )
            }
            let root = AccountStorage.accountDirectoryURL(for: account, baseDirectoryURL: accountsBase)
            return .init(
                accountKey: account.key,
                claudeConfigDirectory: root.appendingPathComponent("config", isDirectory: true),
                claudeWorkspaceDirectory: root.appendingPathComponent("workspace", isDirectory: true),
                grokHomeDirectory: nil,
                grokAuthFile: nil
            )
        case .grok:
            if account.isBuiltIn {
                return .init(
                    accountKey: account.key,
                    claudeConfigDirectory: nil,
                    claudeWorkspaceDirectory: nil,
                    grokHomeDirectory: nil,
                    grokAuthFile: userHome.appendingPathComponent(".grok/auth.json")
                )
            }
            let root = AccountStorage.accountDirectoryURL(for: account, baseDirectoryURL: accountsBase)
            return .init(
                accountKey: account.key,
                claudeConfigDirectory: nil,
                claudeWorkspaceDirectory: nil,
                grokHomeDirectory: root,
                grokAuthFile: root.appendingPathComponent("auth.json")
            )
        case .opencode:
            return .init(
                accountKey: account.key,
                claudeConfigDirectory: nil,
                claudeWorkspaceDirectory: nil,
                grokHomeDirectory: nil,
                grokAuthFile: nil,
                opencodeHome: AccountStorage.opencodeAccountHome(for: account, baseDirectoryURL: accountsBase)
            )
        default:
            return .init(
                accountKey: account.key,
                claudeConfigDirectory: nil,
                claudeWorkspaceDirectory: nil,
                grokHomeDirectory: nil,
                grokAuthFile: nil
            )
        }
    }
}
