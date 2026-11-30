import AppKit
import Network
import PacemarkCore

/// Turns macOS sleep/wake and network path changes into store events. The inputs can be
/// injected so tests never wait for the Mac to sleep or for the network to change.
@MainActor
final class SystemWakeObserver {
    private let center: NotificationCenter
    private var tokens: [NSObjectProtocol] = []
    private var networkTask: Task<Void, Never>?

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

    func attach(
        to store: UsageStore,
        networkStatuses: () -> AsyncStream<NWPath.Status> = SystemWakeObserver.networkStatuses
    ) {
        start(willSleep: { [weak store] in store?.systemWillSleep() },
              didWake: { [weak store] in store?.systemDidWake() })
        let statuses = networkStatuses()
        networkTask = Task { [weak store] in
            var wasOnline: Bool?
            for await status in statuses {
                let online = status == .satisfied
                if online && wasOnline == false { store?.networkDidRestore() }
                wasOnline = online
            }
        }
    }

    private nonisolated static func networkStatuses() -> AsyncStream<NWPath.Status> {
        let monitor = NWPathMonitor()
        return AsyncStream { continuation in
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.pathUpdateHandler = { continuation.yield($0.status) }
            monitor.start(queue: DispatchQueue(label: "Pacemark.NetworkPath"))
        }
    }

    func stop() {
        tokens.forEach(center.removeObserver)
        tokens = []
        networkTask?.cancel()
        networkTask = nil
    }
}
