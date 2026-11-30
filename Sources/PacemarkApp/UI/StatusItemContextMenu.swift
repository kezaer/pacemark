import AppKit
import Observation

/// SwiftUI owns primary clicks. Discover the button under each contextual click so
/// replicas and replacement windows need no new attachment. On macOS 27 the remote
/// menu bar must deliver the click through NSApp.sendEvent for a local monitor to see
/// it. If it delivers no context events, the monitor leaves the existing UI in place.
@MainActor
final class StatusItemContextMenu: NSObject, NSMenuItemValidation {
    struct Actions {
        let canRefresh: () -> Bool
        let refresh: () -> Void
        let openSettings: () -> Void
        let canCheckForUpdates: () -> Bool
        let checkForUpdates: () -> Void
        let openAbout: () -> Void
        let quit: () -> Void
    }

    var actions: Actions?
    weak var popoverWindow: NSWindow?
    private let findAnchor: @MainActor (NSEvent) -> NSView?
    private let present: @MainActor (NSMenu, NSView) -> Void
    private let cancelTracking: @MainActor (NSMenu) -> Void
    private var monitor: Any?
    private var pendingPresentation: Task<Void, Never>?
    private var trackingMenu: NSMenu?
    private var watchingAvailability = false

    init(findAnchor: @escaping @MainActor (NSEvent) -> NSView? = StatusItemContextMenu.statusButton,
         present: @escaping @MainActor (NSMenu, NSView) -> Void = StatusItemContextMenu.show,
         cancelTracking: @escaping @MainActor (NSMenu) -> Void = { $0.cancelTrackingWithoutAnimation() }) {
        self.findAnchor = findAnchor
        self.present = present
        self.cancelTracking = cancelTracking
    }

    /// The app delegate owns one monitor for the application lifetime, including when
    /// the label task updates the actions after a scene rebuild.
    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pendingPresentation?.cancel()
        pendingPresentation = nil
        if let trackingMenu { cancelTracking(trackingMenu) }
        actions = nil
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        guard Self.isContextClick(event.type, modifiers: event.modifierFlags),
              let anchor = findAnchor(event) else { return event }
        if let trackingMenu {
            cancelTracking(trackingMenu)
        } else if let pendingPresentation {
            pendingPresentation.cancel()
            self.pendingPresentation = nil
        } else {
            // A pop-up menu runs a nested AppKit event loop. Let sendEvent finish before
            // entering it, and keep one pending or tracking menu for this item.
            pendingPresentation = Task { @MainActor [weak self, weak anchor] in
                guard !Task.isCancelled, let self else { return }
                self.pendingPresentation = nil
                if let anchor { self.showMenu(at: anchor) }
            }
        }
        return nil
    }

    static func isContextClick(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        // AppKit can translate a Control-click into a right-button event. Respect Command
        // for either form so the menu never takes a status-item reorder gesture.
        guard !modifiers.contains(.command) else { return false }
        return type == .rightMouseDown || (type == .leftMouseDown && modifiers.contains(.control))
    }

    private static func statusButton(_ event: NSEvent) -> NSView? {
        let source = event.window
        if let source, !MenuBarPlacement.isStatusWindowCandidate(source) { return nil }
        let point = source?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
        func buttonHit(_ window: NSWindow) -> NSStatusBarButton? {
            guard window.isVisible, window.frame.contains(point),
                  let button = MenuBarPlacement.statusButton(in: window), !button.isHiddenOrHasHiddenAncestor,
                  window.convertToScreen(button.convert(button.bounds, to: nil)).contains(point) else { return nil }
            return button
        }
        return source.flatMap(buttonHit) ?? NSApp.windows.lazy.compactMap(buttonHit).first
    }

    private func showMenu(at anchor: NSView) {
        PopoverWindowDismissal.dismiss(popoverWindow, immediately: true)
        let menu = makeMenu()
        trackingMenu = menu
        defer { trackingMenu = nil }
        observeAvailability()
        present(menu, anchor)
    }

    private static func show(_ menu: NSMenu, _ anchor: NSView) {
        guard anchor.window?.isVisible == true else { return }
        let button = anchor as? NSStatusBarButton
        button?.highlight(true)
        defer { button?.highlight(false) }
        let bounds = anchor.bounds
        let bottom = anchor.isFlipped ? bounds.maxY : bounds.minY
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bottom), in: anchor)
    }

    private func observeAvailability() {
        guard !watchingAvailability, let actions else { return }
        watchingAvailability = true
        withObservationTracking {
            _ = actions.canRefresh()
            _ = actions.canCheckForUpdates()
        } onChange: { [weak self] in
            // Observation fires before the write. The menu's nested run loop also needs
            // the update, so schedule it in event-tracking as well as common modes.
            RunLoop.main.perform(inModes: [.common, .eventTracking]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.watchingAvailability = false
                    guard let menu = self.trackingMenu else { return }
                    self.observeAvailability()
                    menu.update()
                }
            }
        }
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, action: Selector, key: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            if #available(macOS 27, *) { item.preferredImageVisibility = .hidden }
            menu.addItem(item)
        }
        add("Refresh Now", action: #selector(refresh))
        add("Settings…", action: #selector(openSettings), key: ",")
        add("Check for Updates…", action: #selector(checkForUpdates))
        menu.addItem(.separator())
        add("About Pacemark", action: #selector(openAbout))
        add("Quit Pacemark", action: #selector(quit), key: "q")
        return menu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let actions else { return false }
        switch menuItem.action {
        case #selector(refresh): return actions.canRefresh()
        case #selector(checkForUpdates): return actions.canCheckForUpdates()
        default: return true
        }
    }

    @objc private func refresh() {
        guard let actions, actions.canRefresh() else { return }
        actions.refresh()
    }

    @objc private func openSettings() {
        PopoverWindowDismissal.dismiss(popoverWindow)
        actions?.openSettings()
    }

    @objc private func checkForUpdates() {
        guard let actions, actions.canCheckForUpdates() else { return }
        actions.checkForUpdates()
    }

    @objc private func openAbout() {
        PopoverWindowDismissal.dismiss(popoverWindow)
        actions?.openAbout()
    }

    @objc private func quit() { actions?.quit() }
}
