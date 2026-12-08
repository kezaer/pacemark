import Darwin
import Foundation

public enum PacemarkCommandStatus: Equatable, Sendable {
    case notInstalled
    case installed(path: String, onPATH: Bool)
    case installedByHomebrew
    case conflict
}

public enum PacemarkCommandInstallError: Error, Sendable {
    case installFailed
    case removeFailed
}

public struct PacemarkCommandInstaller: Sendable {
    private let executableURL: URL
    private let binDirectory: URL
    private let loginPath: @Sendable () -> String
    private let lock = NSLock()

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        executableURL: URL,
        loginPath: @escaping @Sendable () -> String = { CLIExecutableResolver.resolveLoginPath(fallback: "") }
    ) {
        self.executableURL = executableURL
        self.binDirectory = home.appendingPathComponent(".local/bin", isDirectory: true)
        self.loginPath = loginPath
    }

    public func status() async -> PacemarkCommandStatus {
        await CLIProcessThread.run { lock.withLock { readStatus() } }
    }

    public func install() async throws(PacemarkCommandInstallError) -> PacemarkCommandStatus {
        let result: Result<PacemarkCommandStatus, PacemarkCommandInstallError> = await CLIProcessThread.run {
            lock.withLock {
                let path = loginPath()
                let current = readStatus(path: path)
                guard current == .notInstalled else { return .success(current) }
                guard isExecutable(executableURL) else {
                    return .failure(.installFailed)
                }
                do {
                    try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)
                    try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: executableURL)
                    return .success(installedStatus(path: path))
                } catch {
                    let state = readStatus(path: path)
                    return state == .notInstalled ? .failure(.installFailed) : .success(state)
                }
            }
        }
        return try result.get()
    }

    public func remove() async throws(PacemarkCommandInstallError) -> PacemarkCommandStatus {
        let result: Result<PacemarkCommandStatus, PacemarkCommandInstallError> = await CLIProcessThread.run {
            lock.withLock {
                let path = loginPath()
                let current = readStatus(path: path)
                guard case .installed = current else { return .success(current) }
                // Unlink a single directory entry, even if its executable no longer exists.
                guard unlink(linkURL.path) == 0 || errno == ENOENT else { return .failure(.removeFailed) }
                return .success(readStatus(path: path))
            }
        }
        return try result.get()
    }

    private var linkURL: URL { binDirectory.appendingPathComponent("pacemark") }

    private func readStatus(path: String? = nil) -> PacemarkCommandStatus {
        var entry = stat()
        if lstat(linkURL.path, &entry) == 0 {
            guard ownsLink() else { return .conflict }
            return installedStatus(path: path ?? loginPath())
        }
        guard errno == ENOENT else { return .conflict }
        guard let executable = pathDirectories(path ?? loginPath())
            .map({ $0.appendingPathComponent("pacemark") })
            .first(where: isExecutable) else { return .notInstalled }
        let components = executable.resolvingSymlinksInPath().pathComponents
        return components.suffix(4) == ["Pacemark.app", "Contents", "MacOS", "Pacemark"]
            ? .installedByHomebrew : .notInstalled
    }

    private func ownsLink() -> Bool {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) else {
            return false
        }
        let target = destination.hasPrefix("/")
            ? URL(fileURLWithPath: destination)
            : binDirectory.appendingPathComponent(destination)
        return target.resolvingSymlinksInPath().path == executableURL.resolvingSymlinksInPath().path
    }

    private func installedStatus(path: String) -> PacemarkCommandStatus {
        let realBinDirectory = binDirectory.resolvingSymlinksInPath().path
        let onPATH = pathDirectories(path).contains { $0.resolvingSymlinksInPath().path == realBinDirectory }
        return .installed(path: linkURL.path, onPATH: onPATH)
    }

    private func pathDirectories(_ path: String) -> [URL] {
        path.split(separator: ":").filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: String($0)) }
    }

    private func isExecutable(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        return FileManager.default.isExecutableFile(atPath: resolved.path)
            && (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
