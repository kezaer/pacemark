import CryptoKit
import Foundation

enum AgentAccountLabel {
    static func resolve(_ userLabel: String, for account: ProviderAccount, ordinal: Int) -> String {
        if let label = safeLabel(userLabel) { return label }
        if account.isBuiltIn { return "default" }
        if case .t3Instance(_, let displayName) = account.borrowedHome?.source,
           let label = safeLabel(displayName) { return label }
        if account.borrowedHome == nil, account.label.hasPrefix("Account "),
           ProviderAccount.isDefaultLabel(account.label) { return account.label }
        return ProviderAccount.extraDefaultLabel(ordinal: ordinal)
    }

    private static func safeLabel(_ label: String?) -> String? {
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty, !label.contains("@")
        else { return nil }
        return label
    }
}

public enum AgentAccountHome {
    public static func url(
        for account: ProviderAccount, configuration: ProviderAccountConfiguration,
        userHome: URL, usesLegacyCursor: Bool = false,
        antigravityInstall: T3AntigravityInstall? = nil
    ) -> URL? {
        guard account.key == configuration.accountKey else { return nil }
        switch account.providerID {
        case .claude:
            return configuration.claudeConfigDirectory ?? userHome.appendingPathComponent(".claude", isDirectory: true)
        case .codex:
            return configuration.codexHomeDirectory
        case .grok:
            return configuration.grokHomeDirectory ?? userHome.appendingPathComponent(".grok", isDirectory: true)
        case .cursor:
            return userHome.appendingPathComponent(usesLegacyCursor ? ".cursor" : ".grok", isDirectory: true)
        case .copilot:
            return userHome.appendingPathComponent(".copilot", isDirectory: true)
        case .opencode:
            let config = configuration.opencodeConfigHome ?? userHome.appendingPathComponent(".config", isDirectory: true)
            return config.appendingPathComponent("opencode", isDirectory: true)
        case .antigravity:
            return antigravityInstall?.dataDirectory ?? userHome.appendingPathComponent(".gemini", isDirectory: true)
        default:
            return nil
        }
    }

    public static func displayPath(_ url: URL, userHome: URL) -> String {
        let path = url.standardizedFileURL.path
        let root = userHome.standardizedFileURL.path
        if path == root { return "~" }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        if path.hasPrefix(prefix) { return "~/" + path.dropFirst(prefix.count) }
        return path
    }

    static func exportedPath(_ url: URL, userHome: URL) -> String {
        let path = displayPath(url, userHome: userHome)
        guard path.contains("@") else { return path }
        // A user-selected directory can itself contain an email address. Keep its real URL
        // available for local registration while using an opaque identifier in the report.
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return "private:" + digest
    }
}
