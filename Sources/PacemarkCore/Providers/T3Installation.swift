import CryptoKit
import Foundation
import OSLog

/// Read-only discovery. Sign-in files are checked using filesystem metadata alone.
public struct T3Installation: Sendable {
    public enum Architecture: String, Sendable {
        case arm64, x64

        public static var current: Self {
            #if arch(arm64)
            .arm64
            #else
            .x64
            #endif
        }
    }

    let userHome: URL
    let accountsBase: URL
    let architecture: Architecture

    public init(
        userHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        architecture: Architecture = .current, accountsBase: URL = AccountStorage.baseDirectoryURL
    ) {
        self.userHome = userHome
        self.architecture = architecture
        self.accountsBase = accountsBase
    }

    private var root: URL { userHome.appendingPathComponent(".t3", isDirectory: true) }
    private var settingsFile: URL { root.appendingPathComponent("userdata/settings.json") }

    public func scanCodexHomes(codexDefaultHome: URL? = nil) -> T3HomeScan {
        scanHomes(provider: .codex, defaultHome: codexDefaultHome)
    }

    public func scanClaudeHomes() -> T3HomeScan {
        scanHomes(provider: .claude, defaultHome: userHome.appendingPathComponent(".claude"))
    }

    private func scanHomes(provider: ProviderID, defaultHome: URL?) -> T3HomeScan {
        let claude = provider == .claude
        do {
            guard let instances = T3SettingsParser.parse(try Data(contentsOf: settingsFile)) else {
                return .unreadable
            }
            let homes: [T3Home] = instances.compactMap { instance in
                guard instance.driver == (claude ? "claudeAgent" : "codex"),
                      let rawPath = claude ? instance.homePath : (instance.shadowHomePath ?? instance.homePath)
                else { return nil }
                let directory: URL
                if rawPath.hasPrefix("/") {
                    directory = URL(fileURLWithPath: rawPath)
                } else if rawPath.hasPrefix("~/") {
                    directory = userHome.appendingPathComponent(String(rawPath.dropFirst(2)))
                } else {
                    return nil
                }
                guard case .success(let path) = BorrowedHomePaths.canonicalize(
                    directory, userHome: userHome, accountsBase: accountsBase, codexDefaultHome: defaultHome
                ) else { return nil }
                return T3Home(
                    instanceID: instance.id, displayName: instance.displayName, path: path,
                    binaryPath: claude ? nil : instance.binaryPath, isEnabledInT3: instance.enabled,
                    // Only the official Claude usage report establishes sign-in.
                    hasSignInFile: claude ? nil : CodexCLI.codexSignInFileStatus(in: path.url)
                )
            }
            return .found(BorrowedHomeRoster.preferredT3Homes(homes))
        } catch CocoaError.fileReadNoSuchFile {
            return .notInstalled
        } catch {
            return .unreadable
        }
    }

    /// Which enabled T3 instances sign in with which home. Nil when T3 is absent or its settings are unreadable.
    /// Reads the same settings file as discovery. It starts no process and makes no network call.
    public func instanceIndex(codexDefaultHome: URL? = nil) -> T3InstanceIndex? {
        guard let data = try? Data(contentsOf: settingsFile), let instances = T3SettingsParser.parse(data) else {
            return nil
        }
        return T3InstanceIndex(
            instances: instances, userHome: userHome,
            codexDefaultHome: codexDefaultHome ?? CodexCLI.defaultHome(userHome: userHome, configuredHome: nil)
        )
    }

    /// T3 Claude uses the default Claude CLI login, shared with Terminal.
    public func claudeInstanceName() -> String? {
        guard let settings = try? Data(contentsOf: settingsFile) else { return nil }
        return Self.claudeInstanceName(in: settings, userHome: userHome.path)
    }

    static func claudeInstanceName(in settings: Data, userHome: String) -> String? {
        let defaultHomes = ["", "~/.claude", userHome + "/.claude"]
        let shared = T3SettingsParser.parse(settings)?.filter {
            $0.driver == "claudeAgent" && defaultHomes.contains($0.homePath ?? "")
                && defaultHomes.contains($0.shadowHomePath ?? "")
        } ?? []
        let instance = shared.first(where: \.enabled) ?? shared.first
        return instance.map { $0.displayName ?? "Claude (T3)" }
    }

    /// A configured install exists independently of the CLI's sign-in file.
    public func antigravity() -> T3AntigravityInstall? { antigravity(instanceHash: nil) }

    func antigravity(instanceHash: String?) -> T3AntigravityInstall? {
        let tools = root.appendingPathComponent("tools/antigravity-acp/darwin-\(architecture.rawValue)")
        guard let settings = try? Data(contentsOf: settingsFile),
              let instances = T3SettingsParser.parse(settings),
              let active = try? Data(contentsOf: tools.appendingPathComponent("active.json")),
              let release = try? JSONDecoder().decode(ActiveRelease.self, from: active),
              !release.releaseId.isEmpty, release.releaseId.utf8.allSatisfy(Self.isReleaseIDByte)
        else { return nil }
        let executable = tools.appendingPathComponent("versions/\(release.releaseId)/antigravity")
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: executable.path, isDirectory: &isDirectory),
              !isDirectory.boolValue, files.isExecutableFile(atPath: executable.path)
        else { return nil }

        let eligible = instances.filter { $0.driver == "antigravity" }
            .sorted {
                ($0.enabled ? 0 : 1, $0.id == "antigravity" ? 0 : 1, $0.id)
                    < ($1.enabled ? 0 : 1, $1.id == "antigravity" ? 0 : 1, $1.id)
            }
        for instance in eligible {
            let hash = Self.instanceHash(instance.id)
            guard instanceHash == nil || hash == instanceHash else { continue }
            let directory = Self.antigravityDataDirectory(userHome: userHome, instanceHash: hash)
            guard files.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue
            else { continue }
            return T3AntigravityInstall(
                instanceID: instance.id, displayName: instance.displayName, executable: executable, dataDirectory: directory
            )
        }
        return nil
    }

    static func antigravityDataDirectory(userHome: URL, instanceHash: String) -> URL {
        userHome.appendingPathComponent(
            ".t3/userdata/providers/antigravity/\(instanceHash)/antigravity-acp",
            isDirectory: true
        )
    }

    static func instanceHash(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func isReleaseIDByte(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            || byte == 45 || byte == 95
    }

    private struct ActiveRelease: Decodable { let releaseId: String }
}

public struct T3AntigravityInstall: Sendable, Equatable {
    public let instanceID: String
    public let displayName: String?
    public let executable: URL
    public let dataDirectory: URL

}

enum T3SettingsParser {
    private static let logger = Logger(subsystem: "com.kezaer.pacemark", category: "T3Discovery")

    struct Instance: Sendable, Equatable {
        let id: String
        let driver: String
        let displayName: String?
        let enabled: Bool
        let shadowHomePath: String?
        let binaryPath: String?
        let homePath: String?
        /// A remote OpenCode server. Its login lives with that server, not in a local home.
        let serverURL: String?
    }

    private struct Settings: Decodable { let providerInstances: [String: InstanceEntry] }

    private struct InstanceEntry: Decodable {
        let value: WireInstance?

        init(from decoder: any Decoder) {
            value = try? WireInstance(from: decoder)
        }
    }

    private struct WireInstance: Decodable {
        private enum Field: String, CodingKey { case driver, displayName, enabled, config }
        private enum PathField: String, CodingKey { case shadowHomePath, binaryPath, homePath, serverUrl }

        let driver: String
        let displayName: String?
        let enabled: Bool?
        let shadowHomePath: String?
        let binaryPath: String?
        let homePath: String?
        let serverURL: String?

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Field.self)
            driver = try fields.decode(String.self, forKey: .driver)
            displayName = try? fields.decode(String.self, forKey: .displayName)
            enabled = try? fields.decode(Bool.self, forKey: .enabled)
            let paths = try? fields.nestedContainer(keyedBy: PathField.self, forKey: .config)
            shadowHomePath = try? paths?.decode(String.self, forKey: .shadowHomePath)
            binaryPath = try? paths?.decode(String.self, forKey: .binaryPath)
            homePath = try? paths?.decode(String.self, forKey: .homePath)
            serverURL = try? paths?.decode(String.self, forKey: .serverUrl)
        }
    }

    static func parse(_ data: Data) -> [Instance]? {
        guard let settings = try? JSONDecoder().decode(Settings.self, from: data) else { return nil }
        return settings.providerInstances.keys.sorted().compactMap { id in
            guard let entry = settings.providerInstances[id]?.value, let driver = nonblank(entry.driver) else {
                logger.debug("Skipped a malformed provider instance in T3 Code settings.")
                return nil
            }
            return Instance(
                id: id, driver: driver, displayName: nonblank(entry.displayName), enabled: entry.enabled ?? true,
                shadowHomePath: nonblank(entry.shadowHomePath), binaryPath: nonblank(entry.binaryPath),
                homePath: nonblank(entry.homePath), serverURL: nonblank(entry.serverURL)
            )
        }
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}
