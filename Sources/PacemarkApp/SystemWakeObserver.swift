import AppKit
import PacemarkCore

/// P3/P4 SystemWake seam (§1, R4, R8): NSWorkspace's sleep and wake notifications, kept in
/// the app target. The notification center is injected so tests post to their own center and
/// never depend on the Mac actually sleeping. The store flushes its history before sleep and
/// breaks every series' continuity at wake.
@MainActor
final class SystemWakeObserver {
    private let center: NotificationCenter
    private var tokens: [NSObjectProtocol] = []

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.center = center
    }

    func start(willSleep: @escaping @MainActor () -> Void, didWake: @escaping @MainActor () -> Void) {
        stop()
        tokens = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { willSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { didWake() }
            },
        ]
    }

    /// Connects `store` when it keeps a history; demos, harnesses and the test host keep none.
    func attach(to store: UsageStore) {
        guard store.keepsUsageHistory else { return }
        start(willSleep: { [weak store] in store?.systemWillSleep() },
              didWake: { [weak store] in store?.systemDidWake() })
    }

    func stop() {
        tokens.forEach(center.removeObserver)
        tokens = []
    }
}
