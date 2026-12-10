import AppKit
import Foundation

/// The live harness drives the native scene and samples its existing state. It can only
/// run under the dedicated bundle, with a single runner-owned directory for its I/O.
@MainActor
enum LiveSmoke {
    nonisolated static let bundleID = "org.pacemark.qa.live-smoke"
    nonisolated static let flag = "--qa-live-smoke"
    private static var started = false

    nonisolated static var requested: Bool {
        requested(arguments: CommandLine.arguments, bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    nonisolated static func requested(arguments: [String], bundleIdentifier: String?) -> Bool {
        bundleIdentifier == bundleID || arguments.contains(flag)
    }

    nonisolated static var directory: URL? {
        directory(arguments: CommandLine.arguments, bundleIdentifier: Bundle.main.bundleIdentifier,
                  bundleURL: Bundle.main.bundleURL, temporaryDirectory: FileManager.default.temporaryDirectory)
    }

    nonisolated static func directory(
        arguments: [String], bundleIdentifier: String?, bundleURL: URL, temporaryDirectory: URL
    ) -> URL? {
        let args = Array(arguments.dropFirst())
        guard bundleIdentifier == bundleID, bundleURL.pathExtension == "app",
              args.count == 4, Array(args.prefix(3)) == ["--demo", "menubar", flag],
              args[3].hasPrefix("/") else { return nil }
        let directory = URL(fileURLWithPath: args[3], isDirectory: true).standardizedFileURL
        let root = temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let resolved = directory.resolvingSymlinksInPath()
        guard directory.lastPathComponent.hasPrefix("pacemark-live-smoke."),
              directory.deletingLastPathComponent().resolvingSymlinksInPath().path == root.path,
              resolved.path == root.appendingPathComponent(directory.lastPathComponent).path,
              (try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
                .map({ $0.isDirectory == true && $0.isSymbolicLink != true }) == true else { return nil }
        return resolved
    }

    static func run(
        in directory: URL, launched: () -> Bool, popoverWindow: () -> NSWindow?
    ) async throws {
        guard !started else { return }
        started = true

        func shown() -> Bool {
            guard let window = popoverWindow() else { return false }
            return window.isVisible && window.alphaValue > 0
        }

        guard await wait(seconds: 12, until: launched), !shown() else { return }
        try write(true, "ready.json", in: directory)
        guard await wait(seconds: 45, until: shown) else { return }
        try write(true, "opened.json", in: directory)
        if await wait(seconds: 15, until: { !shown() }) {
            try write(true, "closed.json", in: directory)
        }
    }

    private static func wait(seconds: Int, until predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        repeat {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline && !Task.isCancelled
        return false
    }

    private static func write(_ value: some Encodable, _ name: String, in directory: URL) throws {
        try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
