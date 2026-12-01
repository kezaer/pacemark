import Foundation

/// Raw storage for the history envelope (§1). `UsageHistoryCodec` decides whether what was
/// read is usable. Injectable: tests and previews use `InMemoryUsageHistoryPersistence` or a
/// file in a temporary directory, never the real location.
public protocol UsageHistoryPersisting: Sendable {
    /// Nil when nothing is stored yet.
    func read() throws -> Data?
    /// Replaces the stored bytes atomically: a reader sees the old bytes or the new ones.
    func replace(with data: Data) throws
    /// Deletes the stored bytes (Forget History's fallback when a replacement fails, A1).
    /// Succeeds when nothing is stored.
    func remove() throws
}

/// `~/Library/Application Support/Pacemark/usage-history.v1.bin`, mode 0600. A replacement is
/// written to a temporary file in the same folder and renamed over the old one, so an
/// interrupted write leaves the previous file intact and only a stray temporary file behind.
public struct FileUsageHistoryPersistence: UsageHistoryPersisting {
    public static let fileName = "usage-history.v1.bin"
    public let url: URL
    private let temporaryPrefix: String

    public init(url: URL) { self.init(url: url, temporaryPrefix: ".usage-history.v1.") }

    init(url: URL, temporaryPrefix: String) {
        self.url = url
        self.temporaryPrefix = temporaryPrefix
    }

    public static func standard(fileManager: FileManager = .default) -> FileUsageHistoryPersistence? {
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return FileUsageHistoryPersistence(
            url: support.appendingPathComponent("Pacemark", isDirectory: true).appendingPathComponent(fileName)
        )
    }

    /// H1 (fix round 2): only a confirmed missing file is "nothing stored". A folder without
    /// search permission makes `fileExists` false too, so the file is read directly and any
    /// other error (permissions, I/O) is thrown, which blocks the store instead of emptying it.
    public func read() throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    public func replace(with data: Data) throws {
        let fileManager = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        removeStrayTemporaryFiles(in: folder)
        let temporary = folder.appendingPathComponent("\(temporaryPrefix)\(UUID().uuidString).tmp")
        guard fileManager.createFile(atPath: temporary.path, contents: data,
                                     attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temporary.path, url.path) == 0 else {
            try? fileManager.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// H1: removal is attempted directly; only a confirmed missing file counts as removed.
    /// A permission failure is thrown, so Forget history never reports a false success.
    public func remove() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return
        }
    }

    /// A temporary file left by an interrupted replacement is never read; the next write
    /// clears it.
    private func removeStrayTemporaryFiles(in folder: URL) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(temporaryPrefix) && name.hasSuffix(".tmp") {
            try? fileManager.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}

/// In-memory persistence for tests, demos and the replay harness.
public final class InMemoryUsageHistoryPersistence: UsageHistoryPersisting, @unchecked Sendable { // guarded by `lock`
    private let lock = NSLock()
    private var stored: Data?
    private var writes = 0
    /// Makes the next replacements fail, to simulate an interrupted write.
    public var failsWrites: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }
    private var failing = false
    /// Makes removals fail too, so an erase cannot fall back to deleting.
    public var failsRemoval: Bool {
        get { lock.withLock { failingRemoval } }
        set { lock.withLock { failingRemoval = newValue } }
    }
    private var failingRemoval = false

    public init(data: Data? = nil) { stored = data }

    public var data: Data? { lock.withLock { stored } }
    public var writeCount: Int { lock.withLock { writes } }

    public func read() throws -> Data? { lock.withLock { stored } }

    public func replace(with data: Data) throws {
        try lock.withLock {
            if failing { throw CocoaError(.fileWriteUnknown) }
            stored = data
            writes += 1
        }
    }

    public func remove() throws {
        try lock.withLock {
            if failingRemoval { throw CocoaError(.fileWriteUnknown) }
            stored = nil
        }
    }
}
