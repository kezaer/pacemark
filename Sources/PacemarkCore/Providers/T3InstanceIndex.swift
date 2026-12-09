import Foundation

/// Joins T3 Code's enabled provider instances to the config homes they sign in with.
/// The match is by canonical home path. It never uses a label and never starts a probe.
public struct T3InstanceIndex: Sendable, Equatable {
    private struct Key: Hashable {
        let provider: ProviderID
        let home: String
    }

    private let instancesByHome: [Key: [String]]

    init(instances: [T3SettingsParser.Instance], userHome: URL, codexDefaultHome: URL) {
        var grouped: [Key: Set<String>] = [:]
        for instance in instances where instance.enabled && !instance.id.contains("@") {
            for (provider, home) in Self.homes(for: instance, userHome: userHome, codexDefaultHome: codexDefaultHome) {
                grouped[Key(provider: provider, home: BorrowedHomePaths.referencePath(home)), default: []]
                    .insert(instance.id)
            }
        }
        instancesByHome = grouped.mapValues { $0.sorted() }
    }

    /// Sorted T3 instance IDs whose configured login is this home. Empty when none match.
    public func instanceIDs(provider: ProviderID, home: URL) -> [String] {
        instancesByHome[Key(provider: provider.subscriptionCardID, home: BorrowedHomePaths.referencePath(home))] ?? []
    }

    /// A driver with no home setting uses its client's default home.
    private static func homes(
        for instance: T3SettingsParser.Instance, userHome: URL, codexDefaultHome: URL
    ) -> [(ProviderID, URL)] {
        switch instance.driver {
        case "codex":
            // A shadow home holds the instance's own sign-in. Without one, CODEX_HOME does.
            guard let raw = instance.shadowHomePath ?? instance.homePath else { return [(.codex, codexDefaultHome)] }
            return directory(raw, userHome: userHome).map { [(.codex, $0)] } ?? []
        case "claudeAgent":
            guard let raw = instance.homePath else {
                return [(.claude, userHome.appendingPathComponent(".claude", isDirectory: true))]
            }
            return directory(raw, userHome: userHome).map { [(.claude, $0)] } ?? []
        case "antigravity":
            let hash = T3Installation.instanceHash(instance.id)
            return [(.antigravity, T3Installation.antigravityDataDirectory(userHome: userHome, instanceHash: hash))]
        case "cursor":
            // T3 labels this driver Grok Build. It has no home setting, so it uses the Agent CLI's
            // default login. Pacemark's X Subscription default account reads ~/.grok or legacy ~/.cursor.
            return [".grok", ".cursor"].map { (.grok, userHome.appendingPathComponent($0, isDirectory: true)) }
        case "opencode":
            // A remote server keeps its login elsewhere.
            guard instance.serverURL == nil else { return [] }
            let home = userHome.appendingPathComponent(".config/opencode", isDirectory: true)
            return [(.opencode, home)]
        default:
            return []
        }
    }

    private static func directory(_ raw: String, userHome: URL) -> URL? {
        if raw.hasPrefix("/") { return URL(fileURLWithPath: raw, isDirectory: true) }
        if raw.hasPrefix("~/") { return userHome.appendingPathComponent(String(raw.dropFirst(2)), isDirectory: true) }
        return nil
    }
}
