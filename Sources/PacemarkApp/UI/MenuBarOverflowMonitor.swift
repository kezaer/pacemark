import AppKit
import Combine
import PacemarkCore
import SwiftUI

extension EnvironmentValues {
    @Entry var menuBarOverflow: MenuBarOverflowMonitor? = nil
}

@MainActor
@Observable
final class MenuBarOverflowMonitor {
    private(set) var presentation: MenuBarOverflowPolicy.Presentation = .full

    @ObservationIgnored private var policy = MenuBarOverflowPolicy()
    @ObservationIgnored private var fullWidth: CGFloat?
    @ObservationIgnored private var displayedWidth: CGFloat = 0
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var notifications: [AnyCancellable] = []
    @ObservationIgnored private var host: MenuBarPlacement.Host?
    @ObservationIgnored private var sawStatusWindow = false

    func start() {
        guard notifications.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didWakeNotification] {
            notifications.append(workspace.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in self?.layoutChanged() }
            })
        }
        let app = NotificationCenter.default
        notifications.append(app.publisher(for: NSApplication.didChangeScreenParametersNotification).sink { [weak self] _ in
            Task { @MainActor in self?.layoutChanged() }
        })
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            notifications.append(app.publisher(for: name).sink { [weak self] note in
                guard let window = note.object as? NSWindow,
                      MenuBarAppearanceMonitor.isStatusBarWindow(window) else { return }
                Task { @MainActor in self?.scheduleCheck(after: .milliseconds(350)) }
            })
        }
        scheduleCheck(after: .milliseconds(350))
    }

    func updateWidths(full: CGFloat, displayed: CGFloat) {
        if let fullWidth, full < fullWidth { policy.layoutChanged() }
        fullWidth = full
        displayedWidth = displayed
        if !notifications.isEmpty { scheduleCheck(after: .milliseconds(350)) }
    }

    func updatePlacement(_ sample: MenuBarOverflowPolicy.Sample, at now: TimeInterval) {
        guard let fullWidth else { return }
        policy.update(sample, fullWidth: fullWidth, displayedWidth: displayedWidth, at: now)
        if presentation != policy.presentation { presentation = policy.presentation }
    }

    var isSettling: Bool { policy.isSettling }

    private func layoutChanged() {
        policy.layoutChanged()
        scheduleCheck(after: .milliseconds(350))
    }

    private func scheduleCheck(after delay: Duration) {
        check?.cancel()
        check = Task { [weak self] in
            try? await Task.sleep(for: delay, tolerance: .milliseconds(50))
            guard let self, !Task.isCancelled else { return }
            self.readPlacement()
            // A layout resize by another item does not always send notifications to this app.
            let idleDelay: Duration = self.presentation.usesCompactStrip ? .seconds(2) : .seconds(5)
            self.scheduleCheck(after: self.isSettling ? .milliseconds(400) : idleDelay)
        }
    }

    private func readPlacement() {
        let windows = MenuBarAppearanceMonitor.statusBarWindows()
        sawStatusWindow = sawStatusWindow || !windows.isEmpty
        guard NSMenu.menuBarVisible(), sawStatusWindow else {
            updatePlacement(.init(.unknown), at: ProcessInfo.processInfo.systemUptime)
            return
        }
        let result = MenuBarPlacement.read(windows: windows, displayedWidth: displayedWidth)
        if result.sample.placement == .visible, let newHost = result.host, newHost != host {
            host = newHost
            policy.layoutChanged()
        }
        updatePlacement(result.sample, at: ProcessInfo.processInfo.systemUptime)
    }
}

@MainActor
enum MenuBarPlacement {
    /// Track the trailing anchor on the actual screen. The leading edge moves when our own
    /// artwork changes. A moved anchor can make more room to expand on the same screen.
    struct Host: Equatable {
        let display: UInt32?
        let trailingEdge: CGFloat
    }

    static func read(windows: [NSWindow], displayedWidth: CGFloat) -> (sample: MenuBarOverflowPolicy.Sample, host: Host?) {
        let screens = NSScreen.screens
        // Prefer the original button's window when it has a real position. AppKit can also
        // make copies for secondary displays, including unused windows parked offscreen.
        let original = windows.first { $0.contentView.map(containsStatusButton) == true }
        let candidates = original.map { primary in [primary] + windows.filter { $0 !== primary } } ?? windows
        for window in candidates {
            let frame = window.frame
            guard !frame.isEmpty else { continue }
            // Two displays can share a top edge. Prefer the window’s own screen if its
            // frame still intersects that menu bar, then use geometry for unassigned windows.
            let assignedScreen = window.screen.flatMap { isAtTop(frame, of: $0.frame) ? $0 : nil }
            guard let screen = assignedScreen ?? screens.first(where: { isAtTop(frame, of: $0.frame) }) else { continue }
            let host = Host(display: screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
                            trailingEdge: frame.maxX.rounded())
            let sides = [screen.auxiliaryTopLeftArea, screen.auxiliaryTopRightArea].compactMap { $0 }
            let sample = measure(frame, within: sides.isEmpty ? [screen.frame] : sides,
                                 isVisible: window.isVisible, displayedWidth: displayedWidth)
            return (sample, host)
        }
        return (.init(.hidden), nil)
    }

    static func measure(
        _ frame: CGRect, within menuBarSpans: [CGRect], isVisible: Bool, displayedWidth: CGFloat
    ) -> MenuBarOverflowPolicy.Sample {
        // Leave one point for position rounding on a scaled display.
        let span = menuBarSpans.first { frame.minX >= $0.minX - 1 && frame.maxX <= $0.maxX + 1 }
        guard let span, !frame.isEmpty, isVisible, frame.width >= displayedWidth - 1 else { return .init(.hidden) }
        let buttonPadding = max(0, frame.width - displayedWidth)
        let capacity = min(span.maxX, frame.maxX) - span.minX - buttonPadding
        return .init(.visible, availableWidth: max(displayedWidth, capacity))
    }

    private static func containsStatusButton(_ view: NSView) -> Bool {
        view is NSStatusBarButton || view.subviews.contains(where: containsStatusButton)
    }

    private static func isAtTop(_ item: CGRect, of screen: CGRect) -> Bool {
        // Status windows can differ from the menu-bar safe area by a pixel.
        abs(item.maxY - screen.maxY) <= 2 && item.maxX > screen.minX && item.minX < screen.maxX
    }
}
