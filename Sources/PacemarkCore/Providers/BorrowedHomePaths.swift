import Darwin
import Foundation

public enum BorrowedHomePaths {
    /// Resolve filesystem metadata only. An empty folder can be signed into later by its owner.
    public static func canonicalize(
        _ url: URL, userHome: URL, accountsBase: URL, codexDefaultHome: URL? = nil
    ) -> Result<CanonicalHomePath, BorrowedHomeRejection> {
        guard let canonical = existingDirectory(url) else { return .failure(.notADirectory) }
        let path = canonical.rawPath
        let cli = referencePath(codexDefaultHome ?? CodexCLI.defaultHome(userHome: userHome, configuredHome: nil))
        guard path != cli else { return .failure(.isCLIDefault) }
        let owned = referencePath(accountsBase)
        guard path != owned, !path.hasPrefix(owned + "/") else { return .failure(.insidePacemarkStorage) }
        return .success(canonical)
    }

    /// Match realpath even when the comparison directory has not been created yet.
    static func referencePath(_ directory: URL) -> String {
        var url = directory.standardizedFileURL
        var tail: [String] = []
        while url.path != "/" {
            if let resolved = existingDirectory(url) {
                return ([resolved.rawPath] + tail.reversed()).joined(separator: "/")
            }
            tail.append(url.lastPathComponent)
            url.deleteLastPathComponent()
        }
        return "/" + tail.reversed().joined(separator: "/")
    }

    public static func existingDirectory(_ url: URL) -> CanonicalHomePath? {
        guard url.isFileURL, let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        let path = String(cString: resolved)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return nil }
        return CanonicalHomePath(trustedCanonical: path)
    }
}

public struct BorrowedHomeEnvironment: Sendable {
    public let scanClaude: @Sendable () -> T3HomeScan
    public let scanT3: @Sendable () -> T3CodexScan
    public let canonicalize: @Sendable (URL) -> Result<CanonicalHomePath, BorrowedHomeRejection>
    /// Reads T3's settings on demand for the agent pace report. Nil when T3 is absent or unreadable.
    public let readT3Instances: @Sendable () -> T3InstanceIndex?
    let userHome: URL?

    init(
        scanClaude: @escaping @Sendable () -> T3HomeScan = { .unreadable },
        scanT3: @escaping @Sendable () -> T3CodexScan,
        canonicalize: @escaping @Sendable (URL) -> Result<CanonicalHomePath, BorrowedHomeRejection>,
        userHome: URL? = nil,
        readT3Instances: @escaping @Sendable () -> T3InstanceIndex? = { nil }
    ) {
        self.scanClaude = scanClaude
        self.scanT3 = scanT3
        self.canonicalize = canonicalize
        self.userHome = userHome
        self.readT3Instances = readT3Instances
    }

    public static func live(t3: T3Installation, codexDefaultHome: URL? = nil) -> Self {
        Self(scanClaude: { t3.scanClaudeHomes() }, scanT3: { t3.scanCodexHomes(codexDefaultHome: codexDefaultHome) }, canonicalize: {
            BorrowedHomePaths.canonicalize($0, userHome: t3.userHome, accountsBase: t3.accountsBase,
                                          codexDefaultHome: codexDefaultHome)
        }, userHome: BorrowedHomePaths.existingDirectory(t3.userHome)?.url ?? t3.userHome,
        readT3Instances: { t3.instanceIndex(codexDefaultHome: codexDefaultHome) })
    }

    public static let inert = Self(scanT3: { .unreadable }, canonicalize: { _ in .failure(.unsupportedProvider) })
}
