import Foundation

public enum AgentAppID: String, CaseIterable, Sendable {
    case claudeCode, codex, grokBuild, antigravity, geminiCLI, copilotCLI

    var registrationVerified: Bool {
        switch self {
        case .claudeCode, .codex, .grokBuild, .antigravity: true
        // Enable each client once its registration lifecycle passes in a scratch home.
        case .geminiCLI, .copilotCLI: false
        }
    }

    func resolveExecutable() -> String? {
        switch self {
        case .claudeCode:
            CLIExecutableResolver.resolve(named: "claude", fallbackPaths: [
                "\(NSHomeDirectory())/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
            ])
        case .codex: CodexCLI.resolveExecutable()
        case .grokBuild: GrokCLI.resolveExecutable() ?? GrokCLIUsageSource.resolveAgentPath()
        case .antigravity: AntigravityCLI.resolveExecutable()
        case .geminiCLI: CLIExecutableResolver.resolve(named: "gemini", fallbackPaths: [])
        case .copilotCLI: CLIExecutableResolver.resolve(named: "copilot", fallbackPaths: [])
        }
    }
}

public enum AgentAppCatalog {
    public static func installed() async -> [AgentAppID] {
        await installed(resolve: { $0.resolveExecutable() })
    }

    static func installed(resolve: @escaping @Sendable (AgentAppID) -> String?) async -> [AgentAppID] {
        await CLIProcessThread.run {
            AgentAppID.allCases.filter { $0.registrationVerified && resolve($0) != nil }
        }
    }
}

public struct AgentTrackedHomeRef: Sendable {
    public let provider: ProviderID
    public let homeURL: URL
    public let isBuiltIn: Bool

    public init(provider: ProviderID, homeURL: URL, isBuiltIn: Bool) {
        self.provider = provider
        self.homeURL = homeURL
        self.isBuiltIn = isBuiltIn
    }
}

public struct AgentRegistrationTarget: Equatable, Sendable {
    public let app: AgentAppID
    public let configFile: URL
    public private(set) var accountCount = 1
    let environment: [String: String]

    /// Resolves config-file symlinks. Call off the main actor with the current tracked homes.
    public static func make(app: AgentAppID, homes: [AgentTrackedHomeRef]) -> [Self] {
        make(app: app, homes: homes, userHome: FileManager.default.homeDirectoryForCurrentUser)
    }

    static func make(app: AgentAppID, homes: [AgentTrackedHomeRef], userHome: URL) -> [Self] {
        var targets: [Self] = []
        var targetIndices: [String: Int] = [:]
        for home in homes {
            guard let target = target(app: app, home: home, userHome: userHome) else { continue }
            let path = target.configFile.resolvingSymlinksInPath().path
            if let index = targetIndices[path] {
                targets[index].accountCount += 1
            } else {
                targetIndices[path] = targets.count
                targets.append(target)
            }
        }
        return targets
    }

    private static func target(app: AgentAppID, home: AgentTrackedHomeRef, userHome: URL) -> Self? {
        guard home.homeURL.isFileURL, home.homeURL.path.hasPrefix("/") else { return nil }
        let path = home.homeURL.path
        var environment = ["HOME": userHome.path]
        let configFile: URL
        switch app {
        case .claudeCode:
            guard home.provider == .claude, !home.isBuiltIn || matches(home, ".claude", in: userHome) else { return nil }
            if !home.isBuiltIn { environment["CLAUDE_CONFIG_DIR"] = path }
            configFile = (home.isBuiltIn ? userHome : home.homeURL).appendingPathComponent(claudeMetadataFileName)
        case .codex:
            guard home.provider == .codex else { return nil }
            environment[CodexCLI.homeVariable] = path
            configFile = CodexCLI.configFile(in: home.homeURL)
        case .grokBuild:
            // The Agent CLI shares the default Grok home. Legacy cursor-agent has its own home.
            guard home.provider == .grok || (home.provider == .cursor && matches(home, ".grok", in: userHome)) else {
                return nil
            }
            environment["GROK_HOME"] = path
            configFile = home.homeURL.appendingPathComponent("config.toml")
        case .antigravity:
            guard home.provider == .antigravity, matches(home, ".gemini", in: userHome) else { return nil }
            configFile = userHome.appendingPathComponent(".gemini/config/mcp_config.json")
        case .geminiCLI:
            guard home.provider == ProviderID("gemini"), matches(home, ".gemini", in: userHome) else { return nil }
            configFile = userHome.appendingPathComponent(".gemini/settings.json")
        case .copilotCLI:
            guard home.provider == .copilot, matches(home, ".copilot", in: userHome) else { return nil }
            environment["COPILOT_HOME"] = path
            configFile = home.homeURL.appendingPathComponent("mcp-config.json")
        }
        return Self(app: app, configFile: configFile, environment: environment)
    }

    private static func matches(_ home: AgentTrackedHomeRef, _ directory: String, in userHome: URL) -> Bool {
        home.isBuiltIn && home.homeURL.resolvingSymlinksInPath().path
            == userHome.appendingPathComponent(directory).resolvingSymlinksInPath().path
    }
}

public enum AgentAppStatus: Equatable, Sendable {
    /// A positive count below total is a partial connection.
    case connected(connected: Int, total: Int)
    case notConnected
    case needsUpdate
    case conflict
    case failed(message: String)
}
