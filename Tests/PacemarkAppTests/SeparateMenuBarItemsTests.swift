import AppKit
import PacemarkCore
import SwiftUI
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct SeparateMenuBarItemsTests {
    // P1
    @Test func defaultsKeepTheCombinedItemAndTightestRemainsCombined() {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        let store = fixture(preferences: prefs)
        let originalMeters = store.menuBarMeters
        #expect(!prefs.separateMenuBarItems)
        #expect(!store.usesSeparateMenuBarItems)
        #expect(SeparateMenuBarMeter.selected(in: store).isEmpty)
        #expect(originalMeters.count == 2)

        store.separateMenuBarItems = true
        #expect(SeparateMenuBarMeter.selected(in: store).map(\.meter) == originalMeters)
        store.setMenuBarMode(.tightest)
        #expect(!store.usesSeparateMenuBarItems)
        #expect(SeparateMenuBarMeter.selected(in: store).isEmpty)
        #expect(store.menuBarMeters.count == 1)
        store.setMenuBarMode(.chosen)
        store.separateMenuBarItems = false
        #expect(store.menuBarMeters == originalMeters)
        #expect(!fixture(preferences: prefs).usesSeparateMenuBarItems)
    }

    // P1
    // P10
    @Test func hideAndShowRetainMeterIdentityAndToggleRemovesEveryItem() throws {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        let store = fixture(preferences: prefs)
        store.separateMenuBarItems = true
        var created: [SeparateMenuBarMeter.ID] = []
        var removed: [SeparateMenuBarMeter.ID] = []
        let items = SeparateMenuBarItems { id in
            created.append(id)
            return .init(button: nil, remove: { removed.append(id) })
        }
        let actions = actions(for: store)
        let initial = SeparateMenuBarMeter.selected(in: store)
        items.update(meters: initial, appearance: appearance, actions: actions)
        #expect(created.count == 2)
        #expect(Set(created.map(\.autosaveName)).count == 2)
        let first = try #require(initial.first)
        let menu = try #require(items.menu(for: first.id))
        #expect(menu.items.map(\.title) == ["Hide this meter", "Change label…", "Menu Bar Settings…", "", "Quit Pacemark"])
        try send(menu.items[0])
        items.update(meters: SeparateMenuBarMeter.selected(in: store), appearance: appearance, actions: actions)
        #expect(removed == [first.id])
        #expect(store.displayAccounts(for: first.account.providerID).contains { $0.key == first.account })

        let row = try #require(store.menuBarMeterRows.first { $0.key == first.account })
        store.setMenuBarShown(true, for: row)
        items.update(meters: SeparateMenuBarMeter.selected(in: store), appearance: appearance, actions: actions)
        #expect(created.count == 3)
        #expect(created.last == first.id)
        let reopened = SeparateMenuBarMeter.selected(in: fixture(preferences: prefs))
        #expect(Set(reopened.map(\.id.autosaveName)) == Set(initial.map(\.id.autosaveName)))
        for _ in 0..<3 {
            store.separateMenuBarItems = false
            items.stop()
            #expect(items.orderedIDs.isEmpty)
            #expect(created.count == removed.count)

            store.separateMenuBarItems = true
            items.update(meters: SeparateMenuBarMeter.selected(in: store), appearance: appearance, actions: actions)
            #expect(items.orderedIDs == reopened.map(\.id))
        }
        store.separateMenuBarItems = false
        items.stop()
        #expect(items.orderedIDs.isEmpty)
        #expect(created.count == removed.count)
    }

    // P10
    @Test func settingsMirrorVisibleMeterOrderWithoutReorderingCards() throws {
        let store = fixture(preferences: Preferences(defaults: DemoMemoryDefaults()))
        let rows = store.menuBarMeterRows
        let savedMeterOrder = store.menuBarMeterSelection
        let cardOrder = store.providerOrder
        let shown = rows.filter(\.isShown).map(\.key)
        let last = try #require(shown.last)
        #expect(shown.count == 2)

        let dragged = MenuBarMeterTable.rowsInMenuBarOrder(rows, visibleOrder: Array(shown.reversed()))
        #expect(dragged.map(\.key) == Array(shown.reversed()))
        let overflowed = MenuBarMeterTable.rowsInMenuBarOrder(rows, visibleOrder: [last])
        #expect(overflowed.map(\.key) == [last] + shown.dropLast())
        #expect(store.menuBarMeterSelection == savedMeterOrder)
        #expect(store.providerOrder == cardOrder)
    }

    @Test func menuRoutesEditingSettingsAndQuitAndOnlyOnePopoverOpens() throws {
        let store = fixture(preferences: Preferences(defaults: DemoMemoryDefaults()))
        store.separateMenuBarItems = true
        var edited: AccountKey?
        var settingsOpened = false
        var quitRequested = false
        var visibility: [Bool] = []
        let items = SeparateMenuBarItems { _ in .init(button: nil, remove: {}) }
        let meters = SeparateMenuBarMeter.selected(in: store)
        items.update(meters: meters, appearance: appearance, actions: actions(
            for: store, edit: { edited = $0 }, settings: { settingsOpened = true },
            quit: { quitRequested = true }, visibility: { visibility.append($0) }
        ))
        let first = try #require(meters.first)
        let second = try #require(meters.last)
        let menu = try #require(items.menu(for: second.id))
        try send(menu.items[1])
        #expect(edited == second.account)
        try send(menu.items[2])
        #expect(settingsOpened)
        try send(menu.items[4])
        #expect(quitRequested)

        let available = CGRect(x: -20_000, y: -20_000, width: 1_500, height: 900)
        let anchor = CGRect(x: available.minX + 100, y: available.maxY, width: 35, height: 30)
        var frames: [CGRect] = []
        items.togglePopover(for: first.id, anchor: anchor, availableFrame: available) { frames.append($0.frame) }
        let nextAnchor = anchor.offsetBy(dx: 200, dy: 0)
        items.togglePopover(for: second.id, anchor: nextAnchor, availableFrame: available) { frames.append($0.frame) }
        items.togglePopover(for: second.id, anchor: nextAnchor, availableFrame: available) { frames.append($0.frame) }
        #expect(visibility == [true, false, true, false])
        #expect(frames.map(\.minX) == [anchor.minX, nextAnchor.minX])
        items.stop()
    }

    @Test func calloutsChooseTheMeterThenTheFirstAvailableItem() throws {
        let store = fixture(preferences: Preferences(defaults: DemoMemoryDefaults()))
        store.separateMenuBarItems = true
        let meters = SeparateMenuBarMeter.selected(in: store)
        let screen = CGRect(x: 0, y: 0, width: 1_500, height: 900)
        let span = CGRect(x: 0, y: 870, width: 1_500, height: 30)
        let items = meters.enumerated().map { index, meter in
            MenuBarCalloutAnchor.Item(display: 1, screen: screen, span: span,
                frame: CGRect(x: 200 + index * 50, y: 870, width: 36, height: 30),
                artwork: .init(width: 36, meters: [meter.meter], ranges: [3..<33]))
        }
        let size = CGSize(width: 220, height: 48)
        let target = NotificationContent.Target(account: try #require(meters.last?.account), windowID: nil)
        let match = MenuBarCalloutAnchor.resolveSeparateItem(items: items, preferredDisplay: 1, target: target, size: size)
        #expect(match?.itemFrame == items.last?.frame)
        #expect(match?.pointsToMeter == true)
        let fallback = MenuBarCalloutAnchor.resolveSeparateItem(items: Array(items.prefix(1)), preferredDisplay: 1,
                                                               target: target, size: size)
        #expect(fallback?.itemFrame == items.first?.frame)
        #expect(fallback?.pointsToMeter == false)
    }

    private let appearance = SeparateMenuBarItems.Appearance(tuning: .defaults, colors: .default, selection: nil)

    private func fixture(preferences: Preferences) -> UsageStore {
        let providers: [any UsageProvider] = [
            DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
            DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: DemoFixture.codexSnapshot)
        ]
        preferences.setSurfaceEnabled(true, for: .claudeSubscription)
        preferences.setSurfaceEnabled(true, for: .codexSubscription)
        return UsageStore(providers: providers, preferences: preferences, accountStorage: DemoAccountStorage())
    }

    private func actions(for store: UsageStore, edit: @escaping (AccountKey) -> Void = { _ in },
                         settings: @escaping () -> Void = {}, quit: @escaping () -> Void = {},
                         visibility: @escaping (Bool) -> Void = { _ in }) -> SeparateMenuBarItems.Actions {
        .init(hide: { account in
            if let row = store.menuBarMeterRows.first(where: { $0.key == account }) { store.setMenuBarShown(false, for: row) }
        }, changeLabel: edit, settings: settings, quit: quit, refresh: {}, keyboardSettings: {},
        openPopover: { anchor, available in
            SeparateMeterPopoverPanel(anchor: anchor, availableFrame: available,
                                      rootView: Color.clear.frame(width: 400, height: 320))
        }, popoverVisibilityChanged: visibility)
    }

    private func send(_ item: NSMenuItem) throws {
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
    }
}
