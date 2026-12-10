import AppKit
import Network
import PacemarkCore

/// Turns macOS sleep/wake and network path changes into store events. The inputs can be
/// injected so tests never wait for the Mac to sleep or for the network to change.
@MainActor
final class SystemWakeObserver {
    private let center: NotificationCenter
    private let clockCenter: NotificationCenter
    private var tokens: [NSObjectProtocol] = []
    private var clockToken: NSObjectProtocol?
    private var networkTask: Task<Void, Never>?

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter, clockCenter: NotificationCenter = .default) {
        self.center = center
        self.clockCenter = clockCenter
    }

    func start(
        willSleep: @escaping @MainActor () -> Void, didWake: @escaping @MainActor () -> Void,
        clockDidChange: @escaping @MainActor () -> Void = {}
    ) {
        stop()
        tokens = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { willSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { didWake() }
            },
        ]
        clockToken = clockCenter.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { clockDidChange() }
        }
    }

    @discardableResult
    func attach(
        to store: UsageStore,
        networkStatuses: () -> AsyncStream<NWPath.Status> = SystemWakeObserver.networkStatuses
    ) -> Task<Void, Never> {
        start(willSleep: { [weak store] in store?.systemWillSleep() },
              didWake: { [weak store] in store?.systemDidWake() },
              clockDidChange: { [weak store] in store?.systemClockDidChange() })
        let statuses = networkStatuses()
        let task = Task { [weak store] in
            var wasOnline: Bool?
            for await status in statuses {
                let online = status == .satisfied
                if online && wasOnline == false { store?.networkDidRestore() }
                wasOnline = online
            }
        }
        networkTask = task
        return task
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
        if let clockToken { clockCenter.removeObserver(clockToken) }
        clockToken = nil
        networkTask?.cancel()
        networkTask = nil
    }
}
