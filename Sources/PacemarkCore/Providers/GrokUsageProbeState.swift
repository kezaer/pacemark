import CryptoKit
import Darwin
import Foundation
import os

/// Durable reservations live beside the empty workspace. Holding an exclusive lock on
/// a pending session record keeps another running copy from deleting a live session.
final class GrokUsageProbeState: Sendable {
    static let shared = GrokUsageProbeState(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Pacemark/GrokUsageProbeState", isDirectory: true))

    struct Session: Codable, Sendable {
        let executable: String
        let grokHome: String?
    }

    private struct Activity {
        var stopping = false
        var count = 0
    }

    private let directory: URL?
    private let activity = OSAllocatedUnfairLock(initialState: Activity())
    var isStopping: Bool { activity.withLock { $0.stopping } }

    init(directory: URL?) { self.directory = directory }

    func begin() -> Bool {
        activity.withLock {
            guard !$0.stopping else { return false }
            $0.count += 1
            return true
        }
    }

    func end() { activity.withLock { $0.count -= 1 } }

    func stopAndWait() {
        let deadline = ContinuousClock.now + .seconds(2)
        activity.withLock { $0.stopping = true }
        while activity.withLock({ $0.count > 0 }), ContinuousClock.now < deadline {
            usleep(5_000)
        }
    }

    func reserveAttempt(for home: URL, at now: Date, interval: TimeInterval) -> Bool {
        guard !isStopping, let root = prepareDirectory() else { return false }
        let lockFile = root.appendingPathComponent(".lock")
        guard let lock = lockedFile(lockFile, flags: O_RDWR | O_CREAT) else { return false }
        defer { try? lock.close() }
        let ledger = root.appendingPathComponent("attempts.v1.json")
        let digest = SHA256.hash(data: Data(home.path.utf8)).map { String(format: "%02x", $0) }.joined()
        do {
            let previous: [String: Date]
            if FileManager.default.fileExists(atPath: ledger.path) {
                previous = try JSONDecoder().decode([String: Date].self, from: Data(contentsOf: ledger))
            } else {
                previous = [:]
            }
            var recent = previous.filter { now.timeIntervalSince($0.value) < interval }
            guard recent[digest] == nil else { return false }
            recent[digest] = now
            try JSONEncoder().encode(recent).write(to: ledger, options: .atomic)
            return true
        } catch { return false }
    }

    func register(_ id: UUID, session: Session) -> FileHandle? {
        guard !isStopping, let root = prepareDirectory() else { return nil }
        let file = sessionFile(id, in: root)
        guard let handle = lockedFile(file, flags: O_RDWR | O_CREAT | O_EXCL) else { return nil }
        do {
            try handle.write(contentsOf: JSONEncoder().encode(session))
            try handle.synchronize()
            return handle
        } catch {
            try? FileManager.default.removeItem(at: file)
            try? handle.close()
            return nil
        }
    }

    func finish(_ id: UUID, handle: FileHandle, deleted: Bool) {
        if deleted, let directory { try? FileManager.default.removeItem(at: sessionFile(id, in: directory)) }
        try? handle.close()
    }

    func recover(using delete: (UUID, Session) -> Bool) {
        guard begin() else { return }
        defer { end() }
        guard let root = directory,
              let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil),
              prepareDirectory() != nil else { return }
        for file in files {
            if isStopping { break }
            guard file.pathExtension == "pending",
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let handle = lockedFile(file, flags: O_RDONLY) else { continue }
            let deleted: Bool
            if let data = try? handle.read(upToCount: 8192),
               let session = try? JSONDecoder().decode(GrokUsageProbeState.Session.self, from: data),
               session.executable.hasPrefix("/"), session.grokHome?.hasPrefix("/") != false {
                deleted = delete(id, session)
            } else {
                deleted = false
            }
            finish(id, handle: handle, deleted: deleted)
        }
    }

    private func sessionFile(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("\(id.uuidString).pending")
    }

    private func prepareDirectory() -> URL? {
        guard let directory, directory.resolvingSymlinksInPath().path == directory.standardizedFileURL.path else {
            return nil
        }
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch { return nil }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { return nil }
        return directory
    }

    private func lockedFile(_ file: URL, flags: Int32) -> FileHandle? {
        let fd = open(file.path, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
