import AppKit
import ApplicationServices
import Combine
import PacemarkCore
import SwiftUI

extension EnvironmentValues {
    @Entry var menuBarOverflow: MenuBarOverflowMonitor? = nil
}

@MainActor
@Observable
final class MenuBarOverflowMonitor {
    private(set) var presentation: MenuBarOverflowPolicy.Presentation

    @ObservationIgnored private var policy: MenuBarOverflowPolicy
    @ObservationIgnored private var fullWidth: CGFloat?
    @ObservationIgnored private var displayedWidth: CGFloat = 0
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var notifications: [AnyCancellable] = []
    @ObservationIgnored private var placedFrames: [UInt32: MenuBarPlacement.Frame] = [:]
    @ObservationIgnored private var placementReadyAt: TimeInterval = 0

    init(startingCompact: Bool = false) {
        // The remote menu bar can retain an old anchor when a wide first image is refused.
        // Ask for the small image first so we have a placed anchor before expanding.
        policy = MenuBarOverflowPolicy(startingCompact: startingCompact)
        presentation = policy.presentation
    }

    func start() {
        guard notifications.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didWakeNotification] {
            notifications.append(workspace.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.layoutChanged(clearAnchors: name != NSWorkspace.didActivateApplicationNotification)
            })
        }
        let app = NotificationCenter.default
        notifications.append(app.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.layoutChanged(clearAnchors: true) })
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            notifications.append(app.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] note in
                guard let window = note.object as? NSWindow, window.level == .statusBar else { return }
                self?.scheduleCheck(after: .milliseconds(350))
            })
        }
        scheduleCheck(after: .milliseconds(350))
    }

    func stop() {
        notifications.removeAll()
        check?.cancel()
        check = nil
    }

    func updateWidths(full: CGFloat, displayed: CGFloat) {
        if fullWidth != full || displayedWidth != displayed { policy.layoutChanged() }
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

    private func layoutChanged(clearAnchors: Bool) {
        if clearAnchors {
            placedFrames.removeAll()
            placementReadyAt = ProcessInfo.processInfo.systemUptime + 0.9
        }
        policy.layoutChanged()
        scheduleCheck(after: .milliseconds(350))
    }

    private func scheduleCheck(after delay: Duration) {
        check?.cancel()
        let transition = max(0, placementReadyAt - ProcessInfo.processInfo.systemUptime)
        check = Task { [weak self] in
            try? await Task.sleep(for: max(delay, .seconds(transition)), tolerance: .milliseconds(50))
            guard let self, !Task.isCancelled else { return }
            await self.readPlacement()
            guard !Task.isCancelled else { return }
            // A layout resize by another item does not always send notifications to our app.
            let idleDelay: Duration = self.presentation.usesCompactStrip ? .seconds(2) : .seconds(5)
            self.scheduleCheck(after: self.isSettling ? .milliseconds(400) : idleDelay)
        }
    }

    private func readPlacement() async {
        BenchCounters.hit("MenuBarOverflowMonitor.readPlacement")
        let now = ProcessInfo.processInfo.systemUptime
        guard NSMenu.menuBarVisible() else { updatePlacement(.init(.unknown), at: now); return }
        let frames = MenuBarPlacement.frames()
        let hosted: [UInt32: Bool]
        if #available(macOS 27, *), !frames.isEmpty, AXIsProcessTrusted(),
           let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first {
            let pid = agent.processIdentifier
            let displays = Set(frames.map(\.display))
            hosted = await Task.detached(priority: .utility) {
                MenuBarHostAccessibility.presence(process: pid, displays: displays)
            }.value
        } else {
            hosted = [:]
        }
        guard !Task.isCancelled else { return }
        var samples = [MenuBarOverflowPolicy.Sample]()
        var accepted = [UInt32: MenuBarPlacement.Frame]()
        for frame in frames {
            let sample = frame.measure(displayedWidth: displayedWidth, previous: placedFrames[frame.display],
                                       hosted: hosted[frame.display])
            samples.append(sample)
            if sample.placement == .visible, frame.item.width >= (accepted[frame.display]?.item.width ?? 0) {
                accepted[frame.display] = frame
            }
        }
        placedFrames.merge(accepted) { _, newest in newest }
        updatePlacement(MenuBarPlacement.sharedSample(samples), at: now)
    }
}

enum MenuBarPlacement {
    struct Frame {
        let display: UInt32
        let item: CGRect
        let span: CGRect
        let isOrdered: Bool
        let expandsLeft: Bool

        func measure(
            displayedWidth: CGFloat, previous: Self? = nil, hosted: Bool? = nil
        ) -> MenuBarOverflowPolicy.Sample {
            guard hosted != false else { return .init(.hidden) }
            guard isOrdered, !item.isEmpty, item.width >= displayedWidth - 1,
                  item.minY >= span.minY - 2, item.maxY <= span.maxY + 2,
                  item.minX >= span.minX - 1, item.maxX <= span.maxX + 1 else { return .init(.hidden) }

            if hosted == nil, let previous, item.width > previous.item.width + 2 {
                // An accepted resize moves the leading edge. On macOS 27 a refused resize
                // can retain its leading edge and still grow the reported window inward
                // from that frozen coordinate, even when the new frame fits inside the screen.
                let leading = expandsLeft ? item.minX : item.maxX
                let previousLeading = expandsLeft ? previous.item.minX : previous.item.maxX
                if abs(leading - previousLeading) <= 1 { return .init(.hidden) }
            }
            let buttonPadding = max(0, item.width - displayedWidth)
            let spanWidth = expandsLeft ? min(span.maxX, item.maxX) - span.minX : span.maxX - max(span.minX, item.minX)
            return .init(.visible, availableWidth: max(displayedWidth, spanWidth - buttonPadding))
        }
    }

    /// One visible copy keeps the shared item reachable. Let the placed copy with the
    /// most room guide expansion. Missing candidates, including parked replicas, are unknown.
    static func sharedSample(_ samples: [MenuBarOverflowPolicy.Sample]) -> MenuBarOverflowPolicy.Sample {
        let visible = samples.filter { $0.placement == .visible }
        if !visible.isEmpty { return .init(.visible, availableWidth: visible.compactMap(\.availableWidth).max()) }
        return .init(samples.contains { $0.placement == .hidden } ? .hidden : .unknown)
    }

    @MainActor static func frames() -> [Frame] {
        let expandsLeft = NSApp.userInterfaceLayoutDirection == .leftToRight
        let screens = NSScreen.screens
        let candidates = NSApp.windows.filter { $0.level == .statusBar && !$0.styleMask.contains(.titled) }
        return candidates.compactMap { window in
            let frame = window.frame
            let assigned = window.screen
            let screen = assigned.flatMap { intersectsMenuBar(frame, screen: $0.frame) ? $0 : nil }
                ?? screens.first { intersectsMenuBar(frame, screen: $0.frame) }
            guard let screen, let id = screen.deviceDescription[.init("NSScreenNumber")] as? UInt32 else {
                // A zero-size original may still have a screen while its replicas are placed.
                guard let assigned,
                      frame.isEmpty || window.contentView.map(containsStatusButton) == true,
                      let id = assigned.deviceDescription[.init("NSScreenNumber")] as? UInt32 else { return nil }
                return Frame(display: id, item: frame, span: .zero, isOrdered: false, expandsLeft: expandsLeft)
            }
            let safeSide = expandsLeft ? screen.auxiliaryTopRightArea : screen.auxiliaryTopLeftArea
            let menuBarHeight = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
            let menuBar = CGRect(x: screen.frame.minX, y: screen.frame.maxY - menuBarHeight,
                                 width: screen.frame.width, height: menuBarHeight)
            // A status extra belongs to the trailing side. The app-menu side of a notch
            // cannot establish room, even if a stale frame ends up wholly in that area.
            let span = safeSide ?? menuBar
            return Frame(display: id, item: frame, span: span, isOrdered: window.isVisible, expandsLeft: expandsLeft)
        }
    }

    @MainActor private static func containsStatusButton(_ view: NSView) -> Bool {
        view is NSStatusBarButton || view.subviews.contains(where: containsStatusButton)
    }

    private static func intersectsMenuBar(_ item: CGRect, screen: CGRect) -> Bool {
        abs(item.maxY - screen.maxY) <= 2 && item.maxX > screen.minX && item.minX < screen.maxX
    }
}

/// On macOS 27 the host, rather than the app's proxy window, owns actual placement.
/// Use this extra evidence only when the user already granted Accessibility access.
private enum MenuBarHostAccessibility {
    static func presence(process: pid_t, displays: Set<UInt32>) -> [UInt32: Bool] {
        let host = AXUIElementCreateApplication(process)
        AXUIElementSetMessagingTimeout(host, 0.12)
        guard let windows = attribute(host, kAXWindowsAttribute) as? [AXUIElement] else { return [:] }
        var found = [UInt32: Bool]()
        for window in windows {
            guard let bounds = frame(window), let display = displays.first(where: {
                let screen = CGDisplayBounds($0)
                return abs(bounds.minY - screen.minY) <= 2 && abs(bounds.minX - screen.minX) <= 2
                    && abs(bounds.width - screen.width) <= 2 && bounds.height > 0 && bounds.height <= 80
            }), let children = attribute(window, kAXChildrenAttribute) as? [AXUIElement], !children.isEmpty else { continue }
            let placed = children.contains { containsOwnItem($0, in: bounds, hostPID: process, depth: 3) }
            found[display] = placed || found[display] == true
        }
        return found
    }

    private static func containsOwnItem(_ element: AXUIElement, in bar: CGRect, hostPID: pid_t, depth: Int) -> Bool {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        if pid == getpid() {
            return frame(element).map { !$0.isEmpty && bar.intersects($0) } ?? false
        }
        guard pid == hostPID, depth > 0,
              let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        return children.contains { containsOwnItem($0, in: bar, hostPID: hostPID, depth: depth - 1) }
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
