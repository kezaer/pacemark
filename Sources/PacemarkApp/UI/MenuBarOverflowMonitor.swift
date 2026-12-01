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
    private(set) var reportedPresentation: MenuBarOverflowPolicy.Presentation = .full

    private let usesRemoteMenuBar: Bool
    @ObservationIgnored private var policy: MenuBarOverflowPolicy
    @ObservationIgnored private var fullWidth: CGFloat?
    @ObservationIgnored private var displayedWidth: CGFloat = 0
    @ObservationIgnored private var displayedCompact: Bool?
    @ObservationIgnored private var popoverOpen = false
    @ObservationIgnored private var trackingMenus: Set<ObjectIdentifier> = []
    @ObservationIgnored private var reopenPending = false
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var notifications: [AnyCancellable] = []
    @ObservationIgnored private var placedFrames: [UInt32: MenuBarPlacement.Frame] = [:]
    @ObservationIgnored private var placementReadyAt: TimeInterval = 0

    init(usesRemoteMenuBar: Bool = false) {
        self.usesRemoteMenuBar = usesRemoteMenuBar
        // The remote menu bar can retain an old anchor when a wide first image is refused.
        // Ask for the small image first so we have a placed anchor before expanding.
        policy = MenuBarOverflowPolicy(startingCompact: usesRemoteMenuBar)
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
                guard let window = note.object as? NSWindow, MenuBarPlacement.isStatusWindowCandidate(window) else { return }
                self?.scheduleCheck(after: .milliseconds(350))
            })
        }
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
            notifications.append(app.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] note in
                guard let self, let menu = note.object as? NSMenu else { return }
                self.setMenuTracking(name == NSMenu.didBeginTrackingNotification, menu: menu)
            })
        }
        scheduleCheck(after: .milliseconds(350))
    }

    func stop() {
        notifications.removeAll()
        check?.cancel()
        check = nil
    }

    func updateWidths(full: CGFloat, displayed: CGFloat, isCompact: Bool? = nil) {
        if fullWidth != full || displayedWidth != displayed { policy.layoutChanged() }
        fullWidth = full
        displayedWidth = displayed
        displayedCompact = isCompact
        if !notifications.isEmpty { scheduleCheck(after: .milliseconds(350)) }
    }

    func updatePlacement(_ sample: MenuBarOverflowPolicy.Sample, at now: TimeInterval,
                         recheck: MenuBarOverflowPolicy.Recheck? = nil) {
        guard let fullWidth else { return }
        let wasFull = policy.presentation == .full
        policy.update(sample, fullWidth: fullWidth, displayedWidth: displayedWidth, at: now)
        if wasFull, let recheck { policy.recheck(recheck, at: now) }
        publishPresentation()
    }

    func recoverOnReopen() {
        guard !notifications.isEmpty else { return }
        if usesRemoteMenuBar, fullWidth != nil {
            if popoverOpen || !trackingMenus.isEmpty {
                reopenPending = true
            } else {
                policy.recheck(.reopen, at: ProcessInfo.processInfo.systemUptime)
                publishPresentation()
            }
        }
        scheduleCheck(after: .milliseconds(350))
    }

    func setPopoverOpen(_ isOpen: Bool) {
        popoverOpen = isOpen
        updateStatusItemPresentation()
    }

    func setMenuTracking(_ isTracking: Bool, menu: NSMenu) {
        let id = ObjectIdentifier(menu)
        if isTracking { trackingMenus.insert(id) } else { trackingMenus.remove(id) }
        updateStatusItemPresentation()
    }

    var calloutsSuppressed: Bool { popoverOpen || !trackingMenus.isEmpty }

    /// While an alert is pending, get a fresh placement even when overflow is idle.
    func calloutItems(width: CGFloat) async -> [MenuBarCalloutAnchor.Item] {
        let settled = placementReadyAt
        guard !calloutsSuppressed, NSMenu.menuBarVisible(), ProcessInfo.processInfo.systemUptime >= settled else { return [] }
        let hosted = await hostedPlacements(MenuBarPlacement.displays())
        guard !calloutsSuppressed, NSMenu.menuBarVisible(), !Task.isCancelled, settled == placementReadyAt else { return [] }
        let displays = MenuBarPlacement.displays()
        let frames = MenuBarPlacement.frames(displays: displays, visibleOnly: true)
        return displays.compactMap { display in
            let local = frames.first {
                $0.display == display.id && $0.measure(displayedWidth: width, previous: placedFrames[display.id])
                    .placement == .visible
            }?.item
            let remote = hosted?[display.id] ?? .unknown
            let fullscreenCover = local == nil && display.menuBarReserved && MenuBarPlacement.isTopCovered(
                on: display.id, hosted: remote
            )
            let frame = MenuBarPlacement.calloutFrame(on: display, displayedWidth: width, local: local,
                                                       hosted: remote, fullscreenCover: fullscreenCover)
            guard let frame else { return nil }
            return .init(display: display.id, screen: display.frame, span: display.span, frame: frame)
        }
    }

    private func hostedPlacements(_ displays: [MenuBarPlacement.Display]) async -> [UInt32: MenuBarPlacement.Hosted]? {
        guard usesRemoteMenuBar, AXIsProcessTrusted() else { return nil }
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
        else { return [:] }
        let pid = agent.processIdentifier
        return await Task.detached(priority: .utility) {
            MenuBarHostAccessibility.placements(process: pid, displays: displays)
        }.value
    }

    private func updateStatusItemPresentation() {
        let presented = calloutsSuppressed
        policy.setStatusItemPresented(presented, at: ProcessInfo.processInfo.systemUptime)
        if !presented, reopenPending {
            reopenPending = false
            recoverOnReopen()
        } else if !notifications.isEmpty {
            scheduleCheck(after: .milliseconds(350))
        }
    }

    private func publishPresentation() {
        if presentation != policy.presentation { presentation = policy.presentation }
        if reportedPresentation != policy.reportedPresentation { reportedPresentation = policy.reportedPresentation }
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

    private func scheduleCheck(after delay: Duration, allowsSpeculation: Bool = false) {
        check?.cancel()
        let transition = max(0, placementReadyAt - ProcessInfo.processInfo.systemUptime)
        check = Task { [weak self] in
            try? await Task.sleep(for: max(delay, .seconds(transition)), tolerance: .milliseconds(50))
            guard let self, !Task.isCancelled else { return }
            await self.readPlacement(allowsSpeculation: allowsSpeculation)
            guard !Task.isCancelled else { return }
            // A layout resize by another item does not always send notifications to our app.
            let idleDelay: Duration = self.presentation.usesCompactStrip ? .seconds(2) : .seconds(5)
            self.scheduleCheck(after: self.isSettling ? .milliseconds(400) : idleDelay,
                               allowsSpeculation: !self.isSettling)
        }
    }

    private func readPlacement(allowsSpeculation: Bool) async {
        BenchCounters.hit("MenuBarOverflowMonitor.readPlacement")
        // Do not measure the old image as the new one during a SwiftUI update.
        let now = ProcessInfo.processInfo.systemUptime
        guard displayedCompact == nil || displayedCompact == presentation.usesCompactStrip else {
            updatePlacement(.init(.unknown), at: now)
            return
        }
        guard NSMenu.menuBarVisible() else { updatePlacement(.init(.unknown), at: now); return }
        let displays = MenuBarPlacement.displays()
        let frames = MenuBarPlacement.frames(displays: displays)
        var recheck: MenuBarOverflowPolicy.Recheck?
        var hosted: [UInt32: MenuBarPlacement.Hosted]?
        hosted = await hostedPlacements(displays)
        if usesRemoteMenuBar, hosted == nil, allowsSpeculation { recheck = .speculative }
        guard !Task.isCancelled else { return }
        let sample: MenuBarOverflowPolicy.Sample
        if let hosted {
            // The host agrees with what the user can reach even if every AppKit proxy
            // is parked. Treat failures as unknown, including displays absent from the scan.
            sample = MenuBarPlacement.sharedSample(displays.map { display in
                MenuBarPlacement.hostedSample(hosted[display.id] ?? .unknown, on: display, displayedWidth: displayedWidth)
            })
        } else {
            var samples = [MenuBarOverflowPolicy.Sample]()
            var accepted = [UInt32: MenuBarPlacement.Frame]()
            for frame in frames {
                let result = frame.measure(displayedWidth: displayedWidth, previous: placedFrames[frame.display])
                samples.append(result)
                if result.placement == .visible, frame.item.width >= (accepted[frame.display]?.item.width ?? 0) {
                    accepted[frame.display] = frame
                }
            }
            placedFrames.merge(accepted) { _, newest in newest }
            sample = MenuBarPlacement.sharedSample(samples)
        }
        updatePlacement(sample, at: now, recheck: recheck)
    }
}

enum MenuBarPlacement {
    struct Display: Sendable {
        let id: UInt32
        let frame: CGRect
        let span: CGRect
        let expandsLeft: Bool
        var menuBarReserved = true
    }

    enum Hosted: Equatable, Sendable {
        case absent, unknown, placed(CGRect)

        func merging(_ other: Self) -> Self {
            switch (self, other) {
            case (.placed(let first), .placed(let second)): return .placed(first.width >= second.width ? first : second)
            case (.placed, _): return self
            case (_, .placed): return other
            case (.unknown, _), (_, .unknown): return .unknown
            case (.absent, .absent): return .absent
            }
        }
    }

    struct Frame {
        let display: UInt32
        let item: CGRect
        let span: CGRect
        let isOrdered: Bool
        let expandsLeft: Bool

        func measure(displayedWidth: CGFloat, previous: Self? = nil) -> MenuBarOverflowPolicy.Sample {
            guard isOrdered, !item.isEmpty else { return .init(.hidden) }
            // An old wide proxy is not evidence that the narrower artwork was placed.
            // The native button and its AX focus outline add less than 32 pt.
            guard item.width <= displayedWidth + 32 else { return .init(.unknown) }
            guard item.width >= displayedWidth - 1,
                  item.minY >= span.minY - 2, item.maxY <= span.maxY + 2,
                  item.minX >= span.minX - 2, item.maxX <= span.maxX + 2 else { return .init(.hidden) }

            if let previous, item.width > previous.item.width + 2 {
                // An accepted resize moves the leading edge. On macOS 27 a refused resize
                // can retain its leading edge and grow inward from a frozen coordinate.
                let leading = expandsLeft ? item.minX : item.maxX
                let previousLeading = expandsLeft ? previous.item.minX : previous.item.maxX
                if abs(leading - previousLeading) <= 1 { return .init(.hidden) }
            }
            let buttonPadding = max(0, item.width - displayedWidth)
            let spanWidth = expandsLeft ? min(span.maxX, item.maxX) - span.minX : span.maxX - max(span.minX, item.minX)
            return .init(.visible, availableWidth: max(displayedWidth, spanWidth - buttonPadding))
        }
    }

    static func hostLeaf(role: String?, childrenError: AXError) -> Hosted {
        guard childrenError == .noValue || childrenError == .attributeUnsupported else { return .unknown }
        return [kAXButtonRole, kAXMenuBarItemRole, kAXStaticTextRole].contains(role ?? "") ? .absent : .unknown
    }

    static func hostedSample(_ hosted: Hosted, on display: Display, displayedWidth: CGFloat) -> MenuBarOverflowPolicy.Sample {
        switch hosted {
        case .absent: return .init(.hidden)
        case .unknown: return .init(.unknown)
        case .placed(let bounds):
            return Frame(display: display.id, item: bounds, span: display.span, isOrdered: true,
                         expandsLeft: display.expandsLeft).measure(displayedWidth: displayedWidth)
        }
    }

    /// One visible copy keeps the shared item reachable. Let the placed copy with the most
    /// room guide expansion. Incomplete placement on another display prevents a hidden verdict.
    static func sharedSample(_ samples: [MenuBarOverflowPolicy.Sample]) -> MenuBarOverflowPolicy.Sample {
        let visible = samples.filter { $0.placement == .visible }
        if !visible.isEmpty { return .init(.visible, availableWidth: visible.compactMap(\.availableWidth).max()) }
        return .init(!samples.isEmpty && samples.allSatisfy { $0.placement == .hidden } ? .hidden : .unknown)
    }

    static func calloutFrame(on display: Display, displayedWidth: CGFloat, local: CGRect?,
                             hosted: Hosted, fullscreenCover: Bool) -> CGRect? {
        switch hosted {
        case .absent: return nil
        case .unknown: return local
        case .placed(let bounds):
            // An accessibility frame can survive when the remote menu bar is hidden.
            // Require either a visible native proxy or a reserved, uncovered strip.
            guard local != nil || (display.menuBarReserved && !fullscreenCover),
                  hostedSample(hosted, on: display, displayedWidth: displayedWidth).placement == .visible
            else { return nil }
            return bounds
        }
    }

    static func isTopCovered(on display: UInt32, hosted: Hosted) -> Bool {
        guard case .placed = hosted else { return false }
        // A fullscreen or tiled normal-layer window covers the bar from top to bottom.
        // Use on-screen bounds only. This reads no window titles or pixels.
        let screen = CGDisplayBounds(display)
        return onScreenWindowBounds(whereLevel: { $0 == 0 })?.contains { coversMenuBar($0, on: screen) } ?? true
    }

    static func onScreenWindowBounds(whereLevel accepts: (Int) -> Bool) -> [CGRect]? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]]
        return windows?.compactMap { info in
            guard let level = info[kCGWindowLayer as String] as? Int, accepts(level),
                  let raw = info[kCGWindowBounds as String] as? [String: Any] else { return nil }
            return CGRect(dictionaryRepresentation: raw as CFDictionary)
        }
    }

    static func coversMenuBar(_ bounds: CGRect, on screen: CGRect) -> Bool {
        let overlap = bounds.intersection(screen)
        return !overlap.isNull && abs(overlap.minY - screen.minY) <= 2
            && abs(overlap.maxY - screen.maxY) <= 2 && overlap.width >= screen.width / 2
    }

    @MainActor static func displays() -> [Display] {
        let expandsLeft = NSApp.userInterfaceLayoutDirection == .leftToRight
        return NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? UInt32 else { return nil }
            let safeSide = expandsLeft ? screen.auxiliaryTopRightArea : screen.auxiliaryTopLeftArea
            let reserved = screen.frame.maxY - screen.visibleFrame.maxY
            let thickness = NSStatusBar.system.thickness
            let menuBarHeight = max(thickness, reserved)
            let menuBar = CGRect(x: screen.frame.minX, y: screen.frame.maxY - menuBarHeight,
                                 width: screen.frame.width, height: menuBarHeight)
            return Display(id: id, frame: screen.frame, span: safeSide ?? menuBar, expandsLeft: expandsLeft,
                           menuBarReserved: reserved >= thickness - 2)
        }
    }

    @MainActor static func frames(displays: [Display], visibleOnly: Bool = false) -> [Frame] {
        let candidates = NSApp.windows.filter(isStatusWindowCandidate)
        return candidates.compactMap { window in
            if visibleOnly, !isVisibleOnActiveSpace(window) { return nil }
            let frame = window.frame
            let assignedID = window.screen?.deviceDescription[.init("NSScreenNumber")] as? UInt32
            let assigned = displays.first { $0.id == assignedID }
            let display = assigned.flatMap { intersectsMenuBar(frame, screen: $0.frame) ? $0 : nil }
                ?? displays.first { intersectsMenuBar(frame, screen: $0.frame) }
            if let display {
                return Frame(display: display.id, item: frame, span: display.span, isOrdered: window.isVisible,
                             expandsLeft: display.expandsLeft)
            }
            // A zero-size original may still have a screen while its replicas are placed.
            guard let assigned, frame.isEmpty || statusButton(in: window) != nil else { return nil }
            return Frame(display: assigned.id, item: frame, span: assigned.span, isOrdered: false,
                         expandsLeft: assigned.expandsLeft)
        }
    }

    @MainActor static func isStatusWindowCandidate(_ window: NSWindow) -> Bool {
        !(window is CalloutPanel) && window.level == .statusBar && !window.styleMask.contains(.titled)
    }

    @MainActor static func isVisibleOnActiveSpace(_ window: NSWindow) -> Bool {
        window.isOnActiveSpace && window.isVisible && window.occlusionState.contains(.visible)
            && window.contentView?.isHiddenOrHasHiddenAncestor != true
            && statusButton(in: window)?.isHiddenOrHasHiddenAncestor != true
    }

    @MainActor static func statusButton(in window: NSWindow) -> NSStatusBarButton? {
        guard isStatusWindowCandidate(window), let view = window.contentView else { return nil }
        return statusButton(in: view)
    }

    @MainActor static func pressStatusItem(on display: UInt32) {
        let buttons = NSApp.windows.compactMap { statusButton(in: $0) }
        if let button = actionableStatusButton(in: buttons, on: display) {
            button.performClick(nil)
        } else if #available(macOS 27, *), AXIsProcessTrusted(),
                  let screen = displays().first(where: { $0.id == display }),
                  let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent")
                      .first?.processIdentifier {
            Task {
                let pressed = await Task.detached(priority: .userInitiated) {
                    MenuBarHostAccessibility.pressItem(process: pid, on: screen)
                }.value
                if !pressed { actionableStatusButton(in: buttons)?.performClick(nil) }
            }
        } else {
            actionableStatusButton(in: buttons)?.performClick(nil)
        }
    }

    @MainActor static func actionableStatusButton(in buttons: [NSStatusBarButton], on display: UInt32? = nil) -> NSStatusBarButton? {
        buttons.first { button in
            guard button.action != nil, button.isEnabled, !button.isHiddenOrHasHiddenAncestor else { return false }
            guard let display else { return true }
            return button.window?.screen?.deviceDescription[.init("NSScreenNumber")] as? UInt32 == display
        }
    }

    @MainActor private static func statusButton(in view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        return view.subviews.lazy.compactMap { statusButton(in: $0) }.first
    }

    private static func intersectsMenuBar(_ item: CGRect, screen: CGRect) -> Bool {
        abs(item.maxY - screen.maxY) <= 2 && item.maxX > screen.minX && item.minX < screen.maxX
    }
}

/// The macOS 27 host owns actual placement. Read its geometry only with existing AX trust.
private enum MenuBarHostAccessibility {
    static func pressItem(process: pid_t, on display: MenuBarPlacement.Display) -> Bool {
        var pressed = false
        _ = placements(process: process, displays: [display]) { element in
            if !pressed { pressed = AXUIElementPerformAction(element, kAXPressAction as CFString) == .success }
        }
        return pressed
    }

    static func placements(
        process: pid_t, displays: [MenuBarPlacement.Display], visit: ((AXUIElement) -> Void)? = nil
    ) -> [UInt32: MenuBarPlacement.Hosted] {
        let host = AXUIElementCreateApplication(process)
        AXUIElementSetMessagingTimeout(host, 0.12)
        guard let windows = attribute(host, kAXWindowsAttribute) as? [AXUIElement] else { return [:] }
        var found = [UInt32: MenuBarPlacement.Hosted]()
        var hasUnreadableWindow = false
        for window in windows {
            guard let bounds = frame(window) else {
                hasUnreadableWindow = true
                continue
            }
            guard let display = displays.first(where: {
                let screen = CGDisplayBounds($0.id)
                return abs(bounds.minY - screen.minY) <= 2 && abs(bounds.minX - screen.minX) <= 2
                    && abs(bounds.width - screen.width) <= 2 && bounds.height > 0 && bounds.height <= 80
            }) else { continue }
            let result: MenuBarPlacement.Hosted
            if let children = attribute(window, kAXChildrenAttribute) as? [AXUIElement], !children.isEmpty {
                let cocoaFrame = display.frame
                let screenBounds = CGDisplayBounds(display.id)
                result = children.reduce(MenuBarPlacement.Hosted.absent) { current, child in
                    current.merging(placement(child, in: bounds, hostPID: process, depth: 3, visit: visit))
                }.convertingToAppKit(screen: cocoaFrame, globalScreen: screenBounds)
            } else {
                result = .unknown
            }
            found[display.id] = found[display.id].map { $0.merging(result) } ?? result
        }
        if hasUnreadableWindow {
            return found.mapValues { $0.merging(.unknown) }
        }
        return found
    }

    private static func placement(_ element: AXUIElement, in bar: CGRect, hostPID: pid_t, depth: Int,
                                  visit: ((AXUIElement) -> Void)?) -> MenuBarPlacement.Hosted {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return .unknown }
        if pid == getpid() {
            guard let bounds = frame(element) else { return .unknown }
            guard !bounds.isEmpty, bar.intersects(bounds) else { return .absent }
            visit?(element)
            return .placed(bounds)
        }
        guard pid == hostPID else { return .absent }
        guard depth > 0 else { return .unknown }
        let (childrenError, childrenValue) = copyAttribute(element, kAXChildrenAttribute)
        if childrenError == .success, let children = childrenValue as? [AXUIElement] {
            return children.reduce(.absent) { current, child in
                current.merging(placement(child, in: bar, hostPID: hostPID, depth: depth - 1, visit: visit))
            }
        }
        let role = attribute(element, kAXRoleAttribute) as? String
        return MenuBarPlacement.hostLeaf(role: role, childrenError: childrenError)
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
        let (error, value) = copyAttribute(element, name)
        return error == .success ? value : nil
    }

    private static func copyAttribute(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (error, value)
    }
}

private extension MenuBarPlacement.Hosted {
    func convertingToAppKit(screen: CGRect, globalScreen: CGRect) -> Self {
        guard case .placed(let bounds) = self else { return self }
        return .placed(CGRect(x: screen.minX + bounds.minX - globalScreen.minX,
                              y: screen.maxY - (bounds.maxY - globalScreen.minY),
                              width: bounds.width, height: bounds.height))
    }
}
