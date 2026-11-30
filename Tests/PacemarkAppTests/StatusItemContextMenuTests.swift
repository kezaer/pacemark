import AppKit
import Testing
@testable import Pacemark

@MainActor
struct StatusItemContextMenuTests {
    @Test func interceptsOnlySecondaryButtonDowns() {
        #expect(StatusItemContextMenu.isContextClick(.rightMouseDown, modifiers: []))
        #expect(StatusItemContextMenu.isContextClick(.leftMouseDown, modifiers: .control))
        #expect(!StatusItemContextMenu.isContextClick(.leftMouseDown, modifiers: []))
        #expect(!StatusItemContextMenu.isContextClick(.leftMouseDown, modifiers: .command))
        #expect(!StatusItemContextMenu.isContextClick(.leftMouseUp, modifiers: .control))
        #expect(!StatusItemContextMenu.isContextClick(.rightMouseUp, modifiers: []))
    }

    @Test func menuValidatesAvailabilityAndDispatchesActions() throws {
        let controller = StatusItemContextMenu()
        var invoked: [String] = []
        var isRefreshing = true
        var updatesAvailable = false
        controller.actions = .init(
            canRefresh: { !isRefreshing }, refresh: { invoked.append("refresh") },
            openSettings: { invoked.append("settings") },
            canCheckForUpdates: { updatesAvailable }, checkForUpdates: { invoked.append("update") },
            openAbout: { invoked.append("about") }, quit: { invoked.append("quit") }
        )
        let menu = controller.makeMenu()
        #expect(menu.items.map(\.title) == [
            "Refresh Now", "Settings…", "Check for Updates…", "", "About Pacemark", "Quit Pacemark",
        ])
        #expect(menu.items[3].isSeparatorItem)
        #expect(menu.items[1].keyEquivalent == ",")
        #expect(menu.items[1].keyEquivalentModifierMask == .command)
        #expect(menu.items[5].keyEquivalent == "q")
        #expect(menu.items[5].keyEquivalentModifierMask == .command)

        menu.update()
        #expect(!menu.items[0].isEnabled)
        #expect(!menu.items[2].isEnabled)
        let refresh = try #require(menu.items[0].action)
        #expect(NSApp.sendAction(refresh, to: controller, from: menu.items[0]))
        #expect(invoked.isEmpty)

        isRefreshing = false
        updatesAvailable = true
        menu.update()
        for item in menu.items where !item.isSeparatorItem {
            #expect(item.isEnabled)
            let action = try #require(item.action)
            #expect(NSApp.sendAction(action, to: item.target, from: item))
        }
        #expect(invoked == ["refresh", "settings", "update", "about", "quit"])
    }
}
