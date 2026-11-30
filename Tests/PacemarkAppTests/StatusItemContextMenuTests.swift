import AppKit
import Observation
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct StatusItemContextMenuTests {
    @Test func interceptsOnlySecondaryButtonDowns() {
        #expect(StatusItemContextMenu.isContextClick(.rightMouseDown, modifiers: []))
        #expect(StatusItemContextMenu.isContextClick(.leftMouseDown, modifiers: .control))
        #expect(!StatusItemContextMenu.isContextClick(.leftMouseDown, modifiers: []))
        #expect(!StatusItemContextMenu.isContextClick(.leftMouseDown, modifiers: .command))
        #expect(!StatusItemContextMenu.isContextClick(.leftMouseDown, modifiers: [.control, .command]))
        #expect(!StatusItemContextMenu.isContextClick(.rightMouseDown, modifiers: .command))
        #expect(!StatusItemContextMenu.isContextClick(.leftMouseUp, modifiers: .control))
        #expect(!StatusItemContextMenu.isContextClick(.rightMouseUp, modifiers: []))
    }

    @Test func refreshBecomesAvailableDuringMenuTracking() async throws {
        let work = RefreshWork()
        let anchor = NSView()
        var presented = false
        let controller = StatusItemContextMenu(findAnchor: { _ in anchor }, present: { menu, _ in
            menu.update()
            #expect(!menu.items[0].isEnabled)
            work.isInFlight = false
            // The native pop-up runs its own event-tracking loop on the main thread.
            RunLoop.current.run(mode: .eventTracking, before: Date().addingTimeInterval(0.1))
            #expect(menu.items[0].isEnabled)
            presented = true
        })
        defer { controller.uninstall() }
        controller.actions = .init(
            canRefresh: { !work.isInFlight }, refresh: {}, openSettings: {},
            canCheckForUpdates: { false }, checkForUpdates: {}, openAbout: {}, quit: {}
        )
        #expect(controller.handle(try mouseDown(.rightMouseDown)) == nil)
        for _ in 0..<20 where !presented { try await Task.sleep(for: .milliseconds(5)) }
        #expect(presented)
    }

    @Test func consumesOnlyStatusContextClicksAndDismissesBeforeTracking() async throws {
        let anchor = NSView()
        let popover = TestPopoverWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        popover.isReleasedWhenClosed = false
        let outside = try mouseDown(.rightMouseDown, x: 0)
        let plain = try mouseDown(.leftMouseDown)
        let control = try mouseDown(.leftMouseDown, modifiers: .control)
        let repeatClick = try mouseDown(.rightMouseDown)
        var presentations = 0
        var cancelled: [NSMenu] = []
        weak var controllerForReentry: StatusItemContextMenu?
        let controller = StatusItemContextMenu(
            findAnchor: { $0.locationInWindow.x == 1 ? anchor : nil },
            present: { menu, view in
                presentations += 1
                #expect(view === anchor)
                #expect(popover.closeCount == 1)
                #expect(controllerForReentry?.handle(repeatClick) == nil)
                #expect(cancelled == [menu])
                #expect(presentations == 1)
            }, cancelTracking: { cancelled.append($0) }
        )
        controllerForReentry = controller
        controller.popoverWindow = popover
        controller.install()
        defer { controller.uninstall() }
        #expect(controller.handle(outside) === outside)
        #expect(controller.handle(plain) === plain)
        #expect(controller.handle(control) == nil)
        #expect(presentations == 0)
        #expect(popover.closeCount == 0)
        for _ in 0..<20 where presentations == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(presentations == 1)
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
        if #available(macOS 27, *) {
            #expect(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.preferredImageVisibility == .hidden })
        }

        menu.update()
        #expect(!menu.items[0].isEnabled)
        #expect(!menu.items[2].isEnabled)
        let refresh = try #require(menu.items[0].action)
        #expect(NSApp.sendAction(refresh, to: controller, from: menu.items[0]))
        let update = try #require(menu.items[2].action)
        #expect(NSApp.sendAction(update, to: controller, from: menu.items[2]))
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

    private func mouseDown(_ type: NSEvent.EventType, x: CGFloat = 1,
                           modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 1), modifierFlags: modifiers,
                                        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                        clickCount: 1, pressure: 1))
    }
}

private final class TestPopoverWindow: NSWindow {
    private(set) var closeCount = 0
    override var isVisible: Bool { closeCount == 0 }
    override func close() { closeCount += 1 }
}

@Observable private final class RefreshWork {
    var isInFlight = true
}
