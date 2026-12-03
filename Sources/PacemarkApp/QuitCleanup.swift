import AppKit

@MainActor
final class QuitCleanup {
    private static let replyModes: [RunLoop.Mode] = [.common, .modalPanel, .eventTracking]
    private var reply: (@MainActor () -> Void)?
    private var timer: Timer?
    private var task: Task<Void, Never>?

    /// Leave SwiftUI actions and AppKit menu tracking before entering AppKit's
    /// terminate-later event loop.
    static func requestQuit() {
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    func start(
        timeout: TimeInterval = 3,
        cleanup: @escaping @MainActor () async -> Void,
        reply: @escaping @MainActor () -> Void
    ) {
        guard self.reply == nil else { return }
        self.reply = reply

        // AppKit can enter a nested modal loop before the main executor can run.
        // The deadline is a run-loop timer so it still fires when that job can't yield.
        let timer = Timer(timeInterval: timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        self.timer = timer
        for mode in Self.replyModes { RunLoop.main.add(timer, forMode: mode) }
        task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await cleanup()
            RunLoop.main.perform(inModes: Self.replyModes) { [weak self] in
                MainActor.assumeIsolated { self?.finish() }
            }
        }
    }

    private func finish() {
        guard let reply else { return }
        self.reply = nil
        timer?.invalidate()
        timer = nil
        task?.cancel()
        task = nil
        reply()
    }
}
