import AppKit
import CoreGraphics
import Foundation
import PacemarkCore
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif

/// The live harness drives the native scene and samples its existing state. It can only
/// run under the dedicated bundle, with a single runner-owned directory for its I/O.
@MainActor
enum LiveSmoke {
    nonisolated static let bundleID = "org.pacemark.qa.live-smoke"
    nonisolated static let flag = "--qa-live-smoke"
    private static var started = false
    private static var expiringResetRows: Set<String>?

    static func expiringResetRowAppeared(_ row: UsageStore.ExpiringResetRow) {
        expiringResetRows?.insert(row.label)
    }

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

    struct Rect: Encodable {
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat

        init(_ frame: CGRect) {
            x = frame.minX
            y = frame.minY
            width = frame.width
            height = frame.height
        }
    }

    struct Presentation: Encodable {
        let identifier: String
        let display: UInt32
        let item: Rect
        let anchor: Rect
        let panel: Rect
        let caretX: CGFloat
        let settingsFrontmost: Bool
    }

    private struct CaptureReady: Encodable {
        let mainDisplay: UInt32
        let screen: Rect
        let item: Rect?
    }

    private struct AccountChecks: Encodable {
        let resetChips: [String: Bool]
        let t3Logins: [String: Bool]
        let cliMergedInto100: Bool
        let localAvailableAndUntracked: Bool
        let expectedExamples: [String]
    }

    /// The menu-bar step: the runner clicks the native item through Enclosure Bar and the
    /// app reports what its own popover window showed. Frames use AppKit's global space;
    /// `primaryScreenHeight` lets the runner convert them to screencapture's top-left space.
    private struct PopoverReady: Encodable {
        let expectedLabels: [String]
    }

    private struct PopoverOpened: Encodable {
        let frame: Rect
        let primaryScreenHeight: CGFloat
        let texts: [String]
    }

    static func run(
        in directory: URL, store: UsageStore, callouts: MenuBarCalloutController,
        openSettings: () -> Void, settingsReady: () -> Bool,
        nativeItems: () async -> [MenuBarCalloutAnchor.Item],
        popoverWindow: () -> NSWindow?
    ) async throws {
        guard !started else { return }
        started = true

        // Wait on the normal fixture readings. A pending row must never pass a chip check.
        let chipLabels = ["owned": RealShapeFixture.ownedLabel, "shadow": RealShapeFixture.shadowLabel,
                          "folder": RealShapeFixture.folderLabel]
        _ = await wait(seconds: 12) {
            let accounts = store.displayAccounts(for: .codex)
            return chipLabels.values.allSatisfy { label in
                accounts.contains { $0.label == label && store.snapshot(for: $0.key).freshness == .live }
            }
        }
        let chips = chipLabels.mapValues { label in
            guard let account = store.displayAccounts(for: .codex).first(where: { $0.label == label }),
                  case .available = store.manualResetStatus(for: account.key) else { return false }
            return true
        }
        let logins = store.discoveredT3CodexAccounts().reduce(into: [String: Bool]()) { logins, account in
            logins[account.label] = store.codexHomesDisabledInT3.contains(account.id)
        }
        let exampleIDs = MenuBarCalloutExample.all.map { $0.content.identifier }
        let projection = store.displayProjection(for: .codex)
        let cli = AccountKey(providerID: .codex, accountID: .primary)
        let shadow = projection.rows.first { $0.label == RealShapeFixture.shadowLabel }
        let local = store.availableCodexLogins().first { $0.label == RealShapeFixture.localLabel }
        let checks = AccountChecks(
            resetChips: chips, t3Logins: logins,
            cliMergedInto100: shadow.map { projection.mergeMap[cli] == $0.key && projection.row(for: cli) == nil } ?? false,
            localAvailableAndUntracked: local.map {
                store.codexHasSignIn(for: $0) == false
                    && !store.accounts(for: .codex).contains($0)
                    && projection.row(for: $0.key) == nil
            } ?? false,
            expectedExamples: exampleIDs
        )
        try write(checks, "accounts.json", in: directory)

        let main = CGMainDisplayID()
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == main
        }) else { throw CocoaError(.featureUnsupported) }
        func baseline(_ name: String) async throws {
            var item: MenuBarCalloutAnchor.Item?
            let deadline = ContinuousClock.now + .seconds(12)
            repeat {
                item = await nativeItems().first { $0.display == main }
                if item != nil { break }
                try await Task.sleep(for: .milliseconds(200))
            } while ContinuousClock.now < deadline
            try write(CaptureReady(mainDisplay: main, screen: Rect(screen.frame), item: item.map { Rect($0.frame) }),
                      "\(name).ready.json", in: directory)
            _ = await wait(seconds: 8) {
                FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(name).captured").path)
            }
        }

        func capture(_ identifier: String, file: String, within seconds: Int = 10) async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var observed: Presentation?
            repeat {
                if callouts.liveSmokePresentation(identifier: identifier, settingsFrontmost: settingsReady()) != nil {
                    // Capture after order-in. A menu-bar placement change can withdraw the panel
                    // during the animation, so keep waiting within this scenario's deadline.
                    try await Task.sleep(for: .seconds(PacemarkMotion.windowInDuration))
                    observed = callouts.liveSmokePresentation(identifier: identifier, settingsFrontmost: settingsReady())
                    if observed != nil { break }
                }
                try await Task.sleep(for: .milliseconds(50))
            } while ContinuousClock.now < deadline
            try write(observed, "\(file).presentation.json", in: directory)
            _ = await wait(seconds: 8) {
                FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(file).captured").path)
            }
            return observed != nil
        }

        func deliver(_ name: String) async throws {
            let content = NotificationContent(
                identifier: name, threadIdentifier: "live-smoke", title: "ChatGPT has banked resets",
                body: "", target: store.displayAccounts(for: .codex).first.map { .init(account: $0.key) }
            )
            _ = await callouts.post(content)
            _ = try await capture(name, file: name)
            callouts.clear()
        }

        store.setNotificationsEnabled(true)
        try await baseline("inactive")
        try await deliver("live-alert")

        callouts.startExamples()
        for (index, identifier) in exampleIDs.enumerated() {
            if try await !capture(identifier, file: "example-\(index)", within: 12) { break }
        }
        callouts.clear()

        expiringResetRows = []
        defer { expiringResetRows = nil }
        // RealShapeFixture uses the in-memory automation without a journal or transport.
        store.setExpiringResetsEnabled(true)
        openSettings()
        let shadowRow = "\(RealShapeFixture.shadowLabel) (T3 Code)"
        _ = await wait(seconds: 8) {
            settingsReady() && expiringResetRows?.contains(shadowRow) == true
        }
        try write(expiringResetRows?.sorted() ?? [], "expiring-resets.json", in: directory)
        try await baseline("settings")
        try await deliver("settings-alert")
        try await popover(in: directory, store: store, window: popoverWindow)
        try write(true, "finished.json", in: directory)
    }

    /// Waits for the runner's click on the native item, reports the popover it opened, then
    /// waits for the second click to close it. `popover.skip` ends the step at any point.
    private static func popover(in directory: URL, store: UsageStore, window: () -> NSWindow?) async throws {
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
        func shown() -> NSWindow? {
            guard let window = window(), window.isVisible, window.alphaValue > 0 else { return nil }
            return window
        }
        let labels = store.displayProjection(for: .codex).rows.map(\.label)
        try write(PopoverReady(expectedLabels: labels), "popover.ready.json", in: directory)
        _ = await wait(seconds: 60) { exists("popover.skip") || shown() != nil }
        if exists("popover.skip") { return }
        // Read after the window's order-in so every row has been laid out.
        try await Task.sleep(for: .seconds(PacemarkMotion.windowInDuration + 0.3))
        let opened = shown().map { window in
            PopoverOpened(frame: Rect(window.frame),
                          primaryScreenHeight: NSScreen.screens.first?.frame.height ?? 0,
                          texts: accessibilityTexts(in: window))
        }
        try write(opened, "popover.open.json", in: directory)
        guard opened != nil else { return }
        _ = await wait(seconds: 15) { exists("popover.captured") || exists("popover.skip") }
        if exists("popover.skip") { return }
        let closed = await wait(seconds: 15) { shown() == nil || exists("popover.skip") }
        try write(closed && shown() == nil, "popover.closed.json", in: directory)
    }

    /// Every label and string value in the window's accessibility tree, as VoiceOver reads
    /// it. In-process, so it needs no Accessibility permission.
    static func accessibilityTexts(in window: NSWindow) -> [String] {
        var texts: [String] = []
        var visited = 0
        func visit(_ element: Any, depth: Int) {
            guard depth < 64, visited < 5_000, let element = element as? NSAccessibilityProtocol else { return }
            visited += 1
            for text in [element.accessibilityLabel?(), element.accessibilityTitle?(),
                         element.accessibilityValue?() as? String] {
                if let text, !text.isEmpty { texts.append(text) }
            }
            // SwiftUI's nodes aren't NSView or NSAccessibilityElement, and the protocol's
            // `accessibilityChildren` doesn't resolve through optional chaining. Send the selector.
            let selector = #selector(NSView.accessibilityChildren)
            guard let object = element as? NSObject, object.responds(to: selector),
                  let children = object.perform(selector)?.takeUnretainedValue() as? [Any] else { return }
            for child in children { visit(child, depth: depth + 1) }
        }
        if let content = window.contentView { visit(content, depth: 0) }
        return texts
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
