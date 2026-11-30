import AppKit

/// SwiftUI owns the status button and its primary click. Intercept only contextual
/// clicks delivered to the current status window so there is nothing to reattach
/// when macOS replaces the window or shows another copy on a different display.
/// The window class is an AppKit implementation detail shared with the appearance
/// monitor. If AppKit no longer identifies or delivers the click to that window,
/// let the event through. A hidden item receives no clicks, even if its frame lingers.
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
    private var monitor: Any?

    /// The app delegate owns one monitor for the application lifetime, including when
    /// the label task updates the actions after a scene rebuild.
    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard Self.isContextClick(event.type, modifiers: event.modifierFlags),
              let window = event.window, MenuBarAppearanceMonitor.isStatusBarWindow(window),
              let view = window.contentView else { return event }
        NSMenu.popUpContextMenu(makeMenu(), with: event, for: view)
        return nil
    }

    static func isContextClick(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseDown || (type == .leftMouseDown && modifiers.contains(.control))
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, action: Selector, key: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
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

    @objc private func openSettings() { actions?.openSettings() }
    @objc private func checkForUpdates() { actions?.checkForUpdates() }
    @objc private func openAbout() { actions?.openAbout() }
    @objc private func quit() { actions?.quit() }
}
