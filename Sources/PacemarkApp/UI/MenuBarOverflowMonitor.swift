import AppKit
import ApplicationServices
import Combine
import Darwin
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
    @ObservationIgnored private(set) var displayedWidth: CGFloat = 0
    @ObservationIgnored private var widthWithoutPercentages: CGFloat?
    @ObservationIgnored private var displayedPresentation: MenuBarOverflowPolicy.Presentation?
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

    func updateWidths(full: CGFloat, displayed: CGFloat, withoutPercentages: CGFloat? = nil,
                      presentation: MenuBarOverflowPolicy.Presentation? = nil) {
        if fullWidth != full || displayedWidth != displayed || widthWithoutPercentages != withoutPercentages {
            policy.layoutChanged()
        }
        fullWidth = full
        displayedWidth = displayed
        widthWithoutPercentages = withoutPercentages
        displayedPresentation = presentation
        if !notifications.isEmpty { scheduleCheck(after: .milliseconds(350)) }
    }

    func updatePlacement(_ sample: MenuBarOverflowPolicy.Sample, at now: TimeInterval,
                         recheck: MenuBarOverflowPolicy.Recheck? = nil) {
        guard let fullWidth else { return }
        let wasFull = policy.presentation == .full
        policy.update(sample, fullWidth: fullWidth, displayedWidth: displayedWidth,
                      withoutPercentages: widthWithoutPercentages, at: now)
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
        menuBarCalloutLog.debug("Popover lifecycle: open=\(isOpen, privacy: .public)")
        updateStatusItemPresentation()
    }

    func setMenuTracking(_ isTracking: Bool, menu: NSMenu) {
        let id = ObjectIdentifier(menu)
        if isTracking { trackingMenus.insert(id) } else { trackingMenus.remove(id) }
        menuBarCalloutLog.debug("Menu lifecycle: began tracking=\(isTracking, privacy: .public), tracking count=\(self.trackingMenus.count, privacy: .public)")
        updateStatusItemPresentation()
    }

    var calloutsSuppressed: Bool { popoverOpen || !trackingMenus.isEmpty }

    /// While an alert is pending, get a fresh placement even when overflow is idle.
    func calloutItems(width: CGFloat) async -> [MenuBarCalloutAnchor.Item] {
        let settled = placementReadyAt
        let barVisible = NSMenu.menuBarVisible()
        let isSettled = ProcessInfo.processInfo.systemUptime >= settled
        menuBarCalloutLog.debug("Placement gate: popover open=\(self.popoverOpen, privacy: .public), menus tracking=\(self.trackingMenus.count, privacy: .public), menu bar visible=\(barVisible, privacy: .public), settled=\(isSettled, privacy: .public), app active=\(NSApp?.isActive == true, privacy: .public), activation policy=\(NSApp?.activationPolicy().rawValue ?? -1, privacy: .public), artwork width=\(width, privacy: .public)")
        guard !calloutsSuppressed, usesRemoteMenuBar || barVisible, isSettled else { return [] }
        let hosted = await hostedPlacements(MenuBarPlacement.displays())
        let stillVisible = NSMenu.menuBarVisible()
        guard !calloutsSuppressed, usesRemoteMenuBar || stillVisible, !Task.isCancelled, settled == placementReadyAt else {
            menuBarCalloutLog.debug("Discarded hosted placement: suppressed=\(self.calloutsSuppressed, privacy: .public), menu bar visible=\(stillVisible, privacy: .public), cancelled=\(Task.isCancelled, privacy: .public), layout unchanged=\(settled == self.placementReadyAt, privacy: .public)")
            return []
        }
        let displays = MenuBarPlacement.displays()
        let frames = MenuBarPlacement.frames(displays: displays, forCallouts: true)
        menuBarCalloutLog.debug("Placement sources: display count=\(displays.count, privacy: .public), local frames=\(frames.count, privacy: .public), hosted scan available=\(hosted != nil, privacy: .public)")
        let panelNumbers = Set(NSApp.windows.filter { $0 is NSPanel }.map(\.windowNumber))
        let windows = usesRemoteMenuBar ? MenuBarPlacement.onScreenWindows(ownPanelNumbers: panelNumbers) : nil
        let revealedDisplays = usesRemoteMenuBar ? RemoteMenuBarReveal.displaysWithRevealedBars(displays) : []
        return MenuBarPlacement.calloutItems(displays: displays, frames: frames, displayedWidth: width,
                                             previous: placedFrames, hosted: hosted ?? [:],
                                             usesRemoteMenuBar: usesRemoteMenuBar, windows: windows,
                                             revealedDisplays: revealedDisplays)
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
            let idleDelay: Duration = self.presentation.isLimited ? .seconds(2) : .seconds(5)
            self.scheduleCheck(after: self.isSettling ? .milliseconds(400) : idleDelay,
                               allowsSpeculation: !self.isSettling)
        }
    }

    private func readPlacement(allowsSpeculation: Bool) async {
        BenchCounters.hit("MenuBarOverflowMonitor.readPlacement")
        // Do not measure the old image as the new one during a SwiftUI update.
        let now = ProcessInfo.processInfo.systemUptime
        guard displayedPresentation == nil || displayedPresentation == presentation else {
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
        let windowServerBounds: CGRect
        var span: CGRect
        let expandsLeft: Bool
        var topInset: CGFloat = 0
    }

    enum Hosted: Equatable, Sendable {
        case absent, unknown, placed(CGRect)

        var diagnosticStatus: String {
            switch self {
            case .absent: "absent"
            case .unknown: "unknown"
            case .placed: "placed"
            }
        }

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

    enum CalloutWindowVisibility: Equatable {
        case hidden, proxy, visible
    }

    struct Frame {
        let display: UInt32
        let item: CGRect
        let span: CGRect
        let isOrdered: Bool
        let expandsLeft: Bool
        var calloutVisibility: CalloutWindowVisibility? = nil

        func measure(displayedWidth: CGFloat, previous: Self? = nil, span: CGRect? = nil) -> MenuBarOverflowPolicy.Sample {
            let span = span ?? self.span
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

    struct OnScreenWindow {
        let bounds: CGRect
        let level: Int
        var alpha: Double = 1
        var isMenuBarOwner = false
        var isOwnPanel = false
    }

    static func calloutItems(displays: [Display], frames: [Frame], displayedWidth: CGFloat,
                             previous: [UInt32: Frame] = [:], hosted: [UInt32: Hosted] = [:],
                             usesRemoteMenuBar: Bool, windows: [OnScreenWindow]?,
                             revealedDisplays: Set<UInt32>) -> [MenuBarCalloutAnchor.Item] {
        displays.compactMap { display in
            var display = display
            let barWindow = windows?.first { isSystemMenuBar($0, on: display) }
            let barRevealed = revealedDisplays.contains(display.id)
            let barConfirmed = barWindow != nil && barRevealed
            if barRevealed, let barWindow, barWindow.bounds.height > display.span.height {
                // Auto-hide can leave AppKit's span shorter than the revealed bar.
                // Keep the horizontal notch boundary and use the live bar height.
                display.span.size.height = barWindow.bounds.height
                display.span.origin.y = display.frame.maxY - barWindow.bounds.height
            }
            let eligible = frames.filter { frame in
                guard frame.display == display.id else { return false }
                let placement = frame.measure(displayedWidth: displayedWidth, previous: previous[display.id],
                                              span: display.span).placement
                menuBarCalloutLog.debug("Status frame: placement=\(String(describing: placement), privacy: .public)")
                return placement == .visible
            }
            let local = eligible.first { $0.calloutVisibility == .visible }?.item
            let proxy = usesRemoteMenuBar ? eligible.first { $0.calloutVisibility == .proxy }?.item : nil
            let remote = usesRemoteMenuBar ? hosted[display.id] ?? .unknown : .unknown
            let covered = windows?.contains { isTopCover($0, on: display, barConfirmed: barConfirmed) } == true
            let bounds = calloutFrame(on: display, displayedWidth: displayedWidth, local: local, proxy: proxy,
                                      hosted: remote, barClear: barConfirmed && !covered)
            menuBarCalloutLog.debug("""
                Display placement: local visible=\(local != nil, privacy: .public), proxy eligible=\(proxy != nil, privacy: .public), \
                hosted status=\(remote.diagnosticStatus, privacy: .public), bar window=\(barWindow != nil, privacy: .public), \
                bar revealed=\(barRevealed, privacy: .public), fullscreen cover=\(covered, privacy: .public), \
                resolved=\(bounds != nil, privacy: .public)
                """)
            guard let bounds else { return nil }
            return .init(display: display.id, screen: display.frame, span: display.span, frame: bounds,
                         menuBarConfirmed: barConfirmed && !covered)
        }
    }

    private static func calloutFrame(on display: Display, displayedWidth: CGFloat, local: CGRect?, proxy: CGRect?,
                                     hosted: Hosted, barClear: Bool) -> CGRect? {
        // Remote proxy and accessibility frames can outlive the system bar.
        switch hosted {
        case .absent: return nil
        case .unknown: return local ?? (barClear ? proxy : nil)
        case .placed(let bounds):
            guard local != nil || barClear,
                  hostedSample(hosted, on: display, displayedWidth: displayedWidth).placement == .visible
            else { return nil }
            return bounds
        }
    }

    private static let normalWindowLevel = Int(CGWindowLevelForKey(.normalWindow))
    private static let mainMenuWindowLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
    private static let statusWindowLevel = Int(CGWindowLevelForKey(.statusWindow))
    private static let saverWindowLevel = Int(CGWindowLevelForKey(.screenSaverWindow))

    private static func isSystemMenuBar(_ window: OnScreenWindow, on display: Display) -> Bool {
        let screen = display.windowServerBounds
        let bounds = window.bounds
        return window.isMenuBarOwner && window.alpha > 0
            && (window.level == mainMenuWindowLevel || window.level == statusWindowLevel)
            && abs(bounds.minX - screen.minX) <= 2 && abs(bounds.maxX - screen.maxX) <= 2
            && abs(bounds.minY - screen.minY) <= 2
            && bounds.height > 0 && bounds.height <= max(display.span.height + 2, 80)
    }

    private static func isTopCover(_ window: OnScreenWindow, on display: Display, barConfirmed: Bool) -> Bool {
        guard !window.isOwnPanel, window.alpha > 0, (normalWindowLevel..<saverWindowLevel).contains(window.level),
              !barConfirmed || window.level >= mainMenuWindowLevel,
              !isSystemMenuBar(window, on: display) else { return false }
        let screen = display.windowServerBounds
        if coversMenuBar(window.bounds, on: screen) { return true }
        // A full-screen window can start below the camera housing. Ordinary
        // maximized windows also fill this safe area while the bar is showing.
        guard display.topInset > 0 else { return false }
        let safeArea = CGRect(x: screen.minX, y: screen.minY + display.topInset,
                              width: screen.width, height: screen.height - display.topInset)
        return coversMenuBar(window.bounds, on: safeArea)
    }

    static func onScreenWindows(ownPanelNumbers: Set<Int> = []) -> [OnScreenWindow]? {
        onScreenWindowInfo()?.compactMap { info in
            guard let level = info[kCGWindowLayer as String] as? Int, let bounds = windowBounds(info),
                  let alpha = info[kCGWindowAlpha as String] as? Double else { return nil }
            let owner = info[kCGWindowOwnerName as String] as? String
            let menuBarOwner = owner == "Window Server" || owner == "WindowServer"
                || owner == "MenuBarAgent" || owner == "SystemUIServer"
            let isOwnPanel = (info[kCGWindowNumber as String] as? Int).map { ownPanelNumbers.contains($0) } == true
            return .init(bounds: bounds, level: level, alpha: alpha, isMenuBarOwner: menuBarOwner, isOwnPanel: isOwnPanel)
        }
    }

    static func onScreenWindowBounds(whereLevel accepts: (Int) -> Bool) -> [CGRect]? {
        onScreenWindowInfo()?.compactMap { info in
            guard let level = info[kCGWindowLayer as String] as? Int, accepts(level) else { return nil }
            return windowBounds(info)
        }
    }

    static func isOnScreen(windowNumber: Int) -> Bool {
        guard windowNumber > 0 else { return false }
        return onScreenWindowInfo()?.contains { info in
            info[kCGWindowNumber as String] as? Int == windowNumber
                && (info[kCGWindowAlpha as String] as? Double ?? 0) > 0
        } == true
    }

    private static func onScreenWindowInfo() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                   kCGNullWindowID) as? [[String: Any]]
    }

    private static func windowBounds(_ info: [String: Any]) -> CGRect? {
        guard let raw = info[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: raw as CFDictionary)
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
            return Display(id: id, frame: screen.frame, windowServerBounds: CGDisplayBounds(id), span: safeSide ?? menuBar,
                           expandsLeft: expandsLeft, topInset: screen.safeAreaInsets.top)
        }
    }

    @MainActor static func frames(displays: [Display], forCallouts: Bool = false, windows: [NSWindow]? = nil) -> [Frame] {
        let windows = windows ?? NSApp.windows
        let candidates = windows.filter(isStatusWindowCandidate)
        if forCallouts {
            menuBarCalloutLog.debug("Status-window lookup: candidates=\(candidates.count, privacy: .public), app windows=\(windows.count, privacy: .public)")
        }
        return candidates.compactMap { window in
            let visibility = forCallouts ? calloutWindowVisibility(window) : nil
            guard visibility != .hidden else { return nil }
            let frame = window.frame
            let assignedID = window.screen?.deviceDescription[.init("NSScreenNumber")] as? UInt32
            let assigned = displays.first { $0.id == assignedID }
            let display = assigned.flatMap { intersectsMenuBar(frame, screen: $0.frame) ? $0 : nil }
                ?? displays.first { intersectsMenuBar(frame, screen: $0.frame) }
            if forCallouts {
                menuBarCalloutLog.debug("Status-window geometry: intersects a menu bar=\(display != nil, privacy: .public), width=\(frame.width, privacy: .public), height=\(frame.height, privacy: .public)")
            }
            if let display {
                return Frame(display: display.id, item: frame, span: display.span, isOrdered: window.isVisible,
                             expandsLeft: display.expandsLeft, calloutVisibility: visibility)
            }
            // A zero-size original may still have a screen while its replicas are placed.
            guard let assigned, frame.isEmpty || statusButton(in: window) != nil else { return nil }
            return Frame(display: assigned.id, item: frame, span: assigned.span, isOrdered: false,
                         expandsLeft: assigned.expandsLeft, calloutVisibility: visibility)
        }
    }

    @MainActor static func isStatusWindowCandidate(_ window: NSWindow) -> Bool {
        !(window is CalloutPanel) && window.level == .statusBar && !window.styleMask.contains(.titled)
    }

    @MainActor static func calloutWindowVisibility(_ window: NSWindow) -> CalloutWindowVisibility {
        let onSpace = window.isOnActiveSpace
        let ordered = window.isVisible
        let unoccluded = window.occlusionState.contains(.visible)
        let button = statusButton(in: window)
        let hidden = window.contentView?.isHiddenOrHasHiddenAncestor == true
            || button?.isHiddenOrHasHiddenAncestor == true
        menuBarCalloutLog.debug("Status-window gate: active Space=\(onSpace, privacy: .public), ordered=\(ordered, privacy: .public), unoccluded=\(unoccluded, privacy: .public), content hidden=\(hidden, privacy: .public), status button present=\(button != nil, privacy: .public)")
        guard ordered, !hidden else { return .hidden }
        // A physically placed macOS 27 replica can report false for isOnActiveSpace
        // or lack .visible while MenuBarAgent is drawing the item.
        return onSpace && unoccluded ? .visible : .proxy
    }

    @MainActor static func statusButton(in window: NSWindow) -> NSStatusBarButton? {
        guard isStatusWindowCandidate(window), let view = window.contentView else { return nil }
        return statusButton(in: view)
    }

    @MainActor private static func statusButton(in view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        return view.subviews.lazy.compactMap { statusButton(in: $0) }.first
    }

    private static func intersectsMenuBar(_ item: CGRect, screen: CGRect) -> Bool {
        abs(item.maxY - screen.maxY) <= 2 && item.maxX > screen.minX && item.minX < screen.maxX
    }
}

/// On macOS 27 the WindowServer menu-bar window can stay on screen while its
/// contents slide away. Read the active Space's reveal so that window can
/// corroborate an anchor only when the bar is actually showing.
@MainActor
enum RemoteMenuBarReveal {
    private struct Functions {
        let connection: @convention(c) () -> Int32
        let currentSpace: @convention(c) (Int32, CFString) -> UInt64
        let spaceType: @convention(c) (Int32, UInt64) -> Int32
        let reveal: @convention(c) (UInt64) -> Double

        init?() {
            let path = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"
            guard let library = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { return nil }
            guard let connection = dlsym(library, "SLSMainConnectionID"),
                  let currentSpace = dlsym(library, "SLSManagedDisplayGetCurrentSpace"),
                  let spaceType = dlsym(library, "SLSSpaceGetType"),
                  let reveal = dlsym(library, "SLSGetSpaceMenuBarReveal") else {
                dlclose(library)
                return nil
            }
            self.connection = unsafeBitCast(connection, to: (@convention(c) () -> Int32).self)
            self.currentSpace = unsafeBitCast(currentSpace, to: (@convention(c) (Int32, CFString) -> UInt64).self)
            self.spaceType = unsafeBitCast(spaceType, to: (@convention(c) (Int32, UInt64) -> Int32).self)
            self.reveal = unsafeBitCast(reveal, to: (@convention(c) (UInt64) -> Double).self)
        }
    }

    private static let functions = Functions()

    static func displaysWithRevealedBars(_ displays: [MenuBarPlacement.Display]) -> Set<UInt32> {
        guard let functions else { return [] }
        let connection = functions.connection()
        guard connection != 0 else { return [] }
        return revealedDesktopDisplays(displays.map(\.id), separateSpaces: NSScreen.screensHaveSeparateSpaces,
                                       mainDisplay: CGMainDisplayID(), uuid: { display in
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
            return CFUUIDCreateString(nil, uuid) as String
        }, currentSpace: { functions.currentSpace(connection, $0 as CFString) },
           spaceType: { functions.spaceType(connection, $0) }, reveal: functions.reveal)
    }

    static func revealedDesktopDisplays(_ displays: [UInt32], separateSpaces: Bool, mainDisplay: UInt32,
                                        uuid: (UInt32) -> String?, currentSpace: (String) -> UInt64,
                                        spaceType: (UInt64) -> Int32, reveal: (UInt64) -> Double) -> Set<UInt32> {
        Set(displays.compactMap { display in
            guard separateSpaces || display == mainDisplay else { return nil }
            let displaySpace = separateSpaces ? uuid(display).map(currentSpace) ?? 0 : 0
            let space = displaySpace == 0 ? currentSpace("Main") : displaySpace
            // A visible bar can belong to a native full-screen Space. The
            // callout panel is restricted to desktop Spaces (SkyLight type 0).
            return space != 0 && spaceType(space) == 0 && reveal(space) == 1 ? display : nil
        })
    }
}

/// The macOS 27 host owns actual placement. Read its geometry only with existing AX trust.
enum MenuBarHostAccessibility {
    static func identifiedFrames(process: pid_t, displays: [MenuBarPlacement.Display]) -> [String: [UInt32: CGRect]] {
        let host = AXUIElementCreateApplication(process)
        AXUIElementSetMessagingTimeout(host, 0.12)
        guard let windows = attribute(host, kAXWindowsAttribute) as? [AXUIElement] else { return [:] }
        var result: [String: [UInt32: CGRect]] = [:]
        for window in windows {
            guard let bar = frame(window), let display = displays.first(where: {
                let screen = CGDisplayBounds($0.id)
                return abs(bar.minY - screen.minY) <= 2 && abs(bar.minX - screen.minX) <= 2
                    && abs(bar.width - screen.width) <= 2 && bar.height > 0 && bar.height <= 80
            }) else { continue }
            let screen = CGDisplayBounds(display.id)
            func walk(_ element: AXUIElement, depth: Int) {
                var pid: pid_t = 0
                guard AXUIElementGetPid(element, &pid) == .success else { return }
                if pid == getpid(), let id = attribute(element, kAXIdentifierAttribute) as? String,
                   id.hasPrefix("Pacemark.meter."), let bounds = frame(element), !bounds.isEmpty, bar.intersects(bounds),
                   case .placed(let converted) = MenuBarPlacement.Hosted.placed(bounds)
                    .convertingToAppKit(screen: display.frame, globalScreen: screen) {
                    result[id, default: [:]][display.id] = converted
                    return
                }
                guard (pid == process || pid == getpid()), depth > 0,
                      let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
                for child in children { walk(child, depth: depth - 1) }
            }
            walk(window, depth: 4)
        }
        return result
    }

    static func placements(process: pid_t, displays: [MenuBarPlacement.Display]) -> [UInt32: MenuBarPlacement.Hosted] {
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
                    current.merging(placement(child, in: bounds, hostPID: process, depth: 3))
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

    private static func placement(_ element: AXUIElement, in bar: CGRect, hostPID: pid_t, depth: Int) -> MenuBarPlacement.Hosted {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return .unknown }
        if pid == getpid() {
            guard let bounds = frame(element) else { return .unknown }
            guard !bounds.isEmpty, bar.intersects(bounds) else { return .absent }
            return .placed(bounds)
        }
        guard pid == hostPID else { return .absent }
        guard depth > 0 else { return .unknown }
        let (childrenError, childrenValue) = copyAttribute(element, kAXChildrenAttribute)
        if childrenError == .success, let children = childrenValue as? [AXUIElement] {
            return children.reduce(.absent) { current, child in
                current.merging(placement(child, in: bar, hostPID: hostPID, depth: depth - 1))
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
