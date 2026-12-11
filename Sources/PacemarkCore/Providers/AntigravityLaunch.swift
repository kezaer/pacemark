import Darwin
import Foundation

extension T3AntigravityInstall {
    var hasSignInFile: Bool {
        let file = dataDirectory.appendingPathComponent("antigravity-oauth-token")
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }
}

public enum AntigravitySignInTarget: Sendable, Equatable {
    case system
    case t3Managed
    /// SHA-256 of the selected T3 instance ID. No account identity or home path in the record.
    case t3Instance(String)

    public var isT3Managed: Bool { self != .system }

    var recordValue: String {
        switch self {
        case .system: "system"
        case .t3Managed: "t3"
        case .t3Instance(let hash): "t3-\(hash)"
        }
    }

    init?(recordValue: String) {
        switch recordValue {
        case "system": self = .system
        case "t3": self = .t3Managed
        default:
            guard recordValue.hasPrefix("t3-") else { return nil }
            let hash = recordValue.dropFirst(3)
            guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { return nil }
            self = .t3Instance(String(hash))
        }
    }
}

enum AntigravityProbeSelection: Sendable, Equatable {
    case configured
    /// A legacy handoff can lack a recorded target. Do not verify it against either home.
    case setup(AntigravitySignInTarget?)
}

public enum AntigravitySignInHome: Sendable, Equatable {
    case system
    case t3Managed(instanceID: String, probeHome: URL)

    public var memoryKey: String {
        switch self {
        case .system: "system"
        case .t3Managed(let id, _): "t3:\(id)"
        }
    }

    /// T3 runs ACP with file storage and its instance profile. Print mode in agy 1.5.13
    /// uses `$HOME/.gemini/antigravity-cli`, so the private home links that directory to
    /// the T3 profile. Keep SSH_CONNECTION for clients that select file storage through SSH.
    public var environmentOverrides: [String: String] {
        guard case .t3Managed(_, let home) = self else { return [:] }
        return [
            "HOME": home.path,
            "GEMINI_HOME": home.appendingPathComponent(".gemini").path,
            "AGY_ACP_FORCE_FILE_STORAGE": "1",
            "SSH_CONNECTION": Self.fileStorageSSHConnection,
        ]
    }

    static let fileStorageSSHConnection = "127.0.0.1 0 127.0.0.1 0"

    public var signInTarget: AntigravitySignInTarget {
        switch self {
        case .system: .system
        case .t3Managed(let id, _): .t3Instance(T3Installation.instanceHash(id))
        }
    }
}

public struct AntigravityLaunchPlan: Sendable, Equatable {
    public let executable: String
    public let signInHome: AntigravitySignInHome
}

struct ProbeHomeLinker: Sendable {
    func ensureSignInLink(probeHome: URL, target: URL) -> Bool {
        let root = probeHome.deletingLastPathComponent()
        let gemini = probeHome.appendingPathComponent(".gemini", isDirectory: true)
        // Inspect each Pacemark-owned component without following symlinks.
        guard ensureDirectory(root.deletingLastPathComponent()),
              ensureDirectory(root), ensureDirectory(probeHome), ensureDirectory(gemini)
        else { return false }
        let destination = gemini.appendingPathComponent("antigravity-cli")
        let existing = fileType(at: destination)
        func alreadyLinked() -> Bool {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == target.path
        }
        if existing == S_IFLNK, alreadyLinked() { return true }
        guard existing == nil || existing == S_IFLNK else { return false }
        let temporary = gemini.appendingPathComponent(".antigravity-\(UUID().uuidString)")
        guard symlink(target.path, temporary.path) == 0 else { return false }
        defer { _ = unlink(temporary.path) }
        // Exclusive rename protects an absent destination. Existing non-symlinks fail closed.
        if existing == nil {
            return renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 || alreadyLinked()
        }
        guard fileType(at: destination) == S_IFLNK else { return false }
        return rename(temporary.path, destination.path) == 0
    }

    private func ensureDirectory(_ url: URL) -> Bool {
        if fileType(at: url) == S_IFDIR { return true }
        _ = mkdir(url.path, 0o700)
        return fileType(at: url) == S_IFDIR
    }

    private func fileType(at url: URL) -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }
}

public struct AntigravityLaunchResolver: Sendable {
    public static var defaultProbeHomesRoot: URL {
        AntigravityCLI.defaultWorkingDirectory.deletingLastPathComponent()
            .appendingPathComponent("AntigravityHomes", isDirectory: true)
    }

    private let t3: T3Installation
    private let probeHomesRoot: URL
    private let resolveSystemExecutable: @Sendable () -> String?

    public init(
        t3: T3Installation, probeHomesRoot: URL = AntigravityLaunchResolver.defaultProbeHomesRoot,
        resolveSystemExecutable: @escaping @Sendable () -> String? = { AntigravityCLI.resolveExecutable() }
    ) {
        self.t3 = t3
        self.probeHomesRoot = probeHomesRoot
        self.resolveSystemExecutable = resolveSystemExecutable
    }

    public func resolveSignIn(target: AntigravitySignInTarget) -> AntigravityLaunchPlan? {
        guard target == .system else { return nil }
        return resolveSystemExecutable().map { .init(executable: $0, signInHome: .system) }
    }

    public func configuredTarget(for preference: AntigravitySourcePreference) -> AntigravitySignInTarget {
        if let explicit = preference.signInTarget { return explicit }
        guard let install = t3.antigravity() else { return .system }
        return .t3Instance(T3Installation.instanceHash(install.instanceID))
    }

    func resolveProbe(
        selection: AntigravityProbeSelection, preference: AntigravitySourcePreference
    ) -> Result<AntigravityLaunchPlan, AntigravityCaptureFailure> {
        resolveProbeWithTarget(selection: selection, preference: preference).result
    }

    func resolveProbeWithTarget(
        selection: AntigravityProbeSelection, preference: AntigravitySourcePreference
    ) -> (result: Result<AntigravityLaunchPlan, AntigravityCaptureFailure>, target: AntigravitySignInTarget?) {
        let target: AntigravitySignInTarget
        let install: T3AntigravityInstall?
        switch selection {
        case .configured:
            install = preference == .systemCLI ? nil : t3.antigravity()
            target = preference.signInTarget ?? (install == nil ? .system : .t3Managed)
        case .setup(let pinned):
            guard let pinned else { return (.failure(.signInTargetUnknown), nil) }
            target = pinned
            install = managedInstall(for: pinned)
        }
        if target == .system {
            guard let launch = resolveSignIn(target: target) else { return (.failure(.cliMissing), target) }
            return (.success(launch), target)
        }
        let instance = install.map { AntigravitySignInTarget.t3Instance(T3Installation.instanceHash($0.instanceID)) }
        return (managedProbe(install), instance ?? target)
    }

    private func managedProbe(_ install: T3AntigravityInstall?) -> Result<AntigravityLaunchPlan, AntigravityCaptureFailure> {
        guard let install else { return .failure(.managedSourceUnavailable) }
        guard install.hasSignInFile else { return .failure(.t3SignInUnverified) }
        guard let launch = managedLaunch(install) else { return .failure(.managedSourceUnavailable) }
        return .success(launch)
    }

    private func managedInstall(for target: AntigravitySignInTarget) -> T3AntigravityInstall? {
        switch target {
        case .system: nil
        case .t3Managed: t3.antigravity()
        case .t3Instance(let hash): t3.antigravity(instanceHash: hash)
        }
    }

    private func managedLaunch(_ install: T3AntigravityInstall) -> AntigravityLaunchPlan? {
        let probeHome = probeHomesRoot.appendingPathComponent(
            T3Installation.instanceHash(install.instanceID), isDirectory: true
        )
        guard ProbeHomeLinker().ensureSignInLink(probeHome: probeHome, target: install.dataDirectory) else { return nil }
        return .init(
            executable: install.executable.path,
            signInHome: .t3Managed(instanceID: install.instanceID, probeHome: probeHome)
        )
    }
}
