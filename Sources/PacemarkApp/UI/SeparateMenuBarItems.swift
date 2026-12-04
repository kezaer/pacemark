import AppKit
import ApplicationServices
import CryptoKit
import PacemarkCore
import SwiftUI

extension EnvironmentValues {
    @Entry var separateMenuBarController: SeparateMenuBarItems? = nil
}

struct SeparateMenuBarMeter: Equatable {
    struct ID: Hashable {
        let account: AccountKey
        let window: MenuBarMeterWindow

        var autosaveName: String {
            // Auto follows the readings without moving the item when the displayed limit changes.
            let limit: String = switch window {
            case .auto: "auto"
            case .limit(let id): "limit:\(id)"
            }
            // Opaque and stable across launches, including account IDs derived from a home path.
            let fields = [account.providerID.raw, account.accountID.raw, limit]
            let identity = fields.map { "\($0.utf8.count):\($0)" }.joined()
            let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
            return "Pacemark.meter.\(digest)"
        }
    }

    let id: ID
    let account: AccountKey
    let meter: MenuBarMeter
    let accessibilityLabel: String

    @MainActor static func selected(in store: UsageStore, at pinnedDate: Date? = nil) -> [Self] {
        guard store.usesSeparateMenuBarItems else { return [] }
        let rows = store.menuBarMeterRows.filter(\.isShown)
        return zip(rows, store.menuBarMeters(at: pinnedDate)).map { row, meter in
            let provider = store.displayNames[row.key.providerID] ?? row.key.providerID.displayName
            let account = store.desktopAccountName(for: row.account.account)
            let window = meter.sourceWindowID ?? {
                if case .limit(let id) = row.item.window { return id }
                return nil
            }()
            let limit = window.flatMap(WindowKind.init(persistentID:))?.menuBarTerm ?? "Automatic limit"
            let remaining = meter.fill.map { fill in
                let fraction = meter.summary.percentageMode == .used ? 1 - fill : fill
                return "\(Int((fraction * 100).rounded())) percent left"
            } ?? "No reading"
            let state = meter.health?.shortLabel ?? "Checking usage…"
            return Self(id: .init(account: row.item.account, window: row.item.window), account: row.key,
                        meter: meter, accessibilityLabel: [provider, account, limit, remaining, state].joined(separator: ", "))
        }
    }
}

@MainActor
@Observable
final class SeparateMenuBarItems {
    struct Appearance: Equatable {
        let tuning: MenuBarMeterTuning
        let colors: PaceColors
        let selection: MenuBarCalloutSelection?
    }

    struct Item {
        var button: NSStatusBarButton?
        let remove: () -> Void
    }

    struct Actions {
        let hide: (AccountKey) -> Void
        let changeLabel: (AccountKey) -> Void
        let settings: () -> Void
        let quit: () -> Void
        let refresh: () -> Void
        let keyboardSettings: () -> Void
        let openPopover: (CGRect, CGRect) -> SeparateMeterPopoverPanel
        let popoverVisibilityChanged: (Bool) -> Void
    }

    private(set) var visibleOrder: [AccountKey] = []
    @ObservationIgnored let popoverColumns = PopoverPlanModel(cap: Double(PopoverCardMetrics.cardsHeightCap))
    @ObservationIgnored private(set) var orderedIDs: [SeparateMenuBarMeter.ID] = []
    @ObservationIgnored private let makeItem: @MainActor (SeparateMenuBarMeter.ID) -> Item
    @ObservationIgnored private var entries: [SeparateMenuBarMeter.ID: Entry] = [:]
    @ObservationIgnored private var actions: Actions?
    @ObservationIgnored private var appearance: Appearance?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var openPopover: (id: SeparateMenuBarMeter.ID, panel: SeparateMeterPopoverPanel, anchor: CGRect)?
    @ObservationIgnored private var localEvents: Any?
    @ObservationIgnored private var outsideClicks: Any?
    @ObservationIgnored private var trackingMenu: NSMenu?
    @ObservationIgnored private var hostedFrames: [String: [UInt32: CGRect]] = [:]

    var isActive: Bool { appearance != nil }

    init(makeItem: @escaping @MainActor (SeparateMenuBarMeter.ID) -> Item = SeparateMenuBarItems.makeNativeItem) {
        self.makeItem = makeItem
    }

    private static func makeNativeItem(_ id: SeparateMenuBarMeter.ID) -> Item {
        let bar = NSStatusBar.system
        let item = bar.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = id.autosaveName
        return Item(button: item.button, remove: { bar.removeStatusItem(item) })
    }

    func update(meters: [SeparateMenuBarMeter], appearance: Appearance, actions: Actions) {
        self.actions = actions
        self.appearance = appearance
        let ids = meters.map(\.id)
        let desired = Set(ids)
        for id in orderedIDs where !desired.contains(id) {
            if openPopover?.id == id { closePopover() }
            entries.removeValue(forKey: id)?.item.remove()
        }
        // New NSStatusItems are inserted from the trailing edge. Retain existing instances so
        // updating, hiding or showing a neighboring meter leaves the user's positions intact.
        for meter in meters.reversed() {
            if let entry = entries[meter.id] {
                entry.model = meter
            } else {
                entries[meter.id] = Entry(owner: self, item: makeItem(meter.id), model: meter)
            }
        }
        orderedIDs = ids
        if !meters.isEmpty { observeNativePlacement() }
        refreshArtwork()
        updateVisibleOrder()
    }

    func stop() {
        trackingMenu?.cancelTrackingWithoutAnimation()
        closePopover()
        for id in orderedIDs { entries.removeValue(forKey: id)?.item.remove() }
        orderedIDs = []
        visibleOrder = []
        hostedFrames = [:]
        appearance = nil
        actions = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func observeNativePlacement() {
        guard observers.isEmpty, entries.values.contains(where: { $0.item.button != nil }) else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSApplication.didChangeScreenParametersNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    if let window, !MenuBarPlacement.isStatusWindowCandidate(window) { return }
                    self?.refreshArtwork()
                    self?.updateVisibleOrder()
                }
            })
        }
    }

    private func refreshArtwork() {
        guard let appearance else { return }
        let meters = orderedIDs.compactMap { entries[$0]?.model.meter }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let dark = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: true, increasedContrast: contrast,
                                                       paceColors: appearance.colors), tuning: appearance.tuning)
        let light = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: false, increasedContrast: contrast,
                                                        paceColors: appearance.colors), tuning: appearance.tuning)
        let layout = dark.uniformRingLayout(meters: meters)
        for id in orderedIDs {
            guard let entry = entries[id], let button = entry.item.button else { continue }
            let effective = button.window?.effectiveAppearance ?? button.effectiveAppearance
            let renderer = effective.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            entry.render(using: renderer, layout: layout, selection: appearance.selection)
        }
    }

    private func menusAreHosted() -> Bool {
        if #available(macOS 27, *) { return true }
        return false
    }

    private func readHostedFrames(on displays: [MenuBarPlacement.Display]) async -> [String: [UInt32: CGRect]] {
        guard menusAreHosted(), AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else { return [:] }
        let pid = agent.processIdentifier
        return await Task.detached(priority: .utility) {
            MenuBarHostAccessibility.identifiedFrames(process: pid, displays: displays)
        }.value
    }

    private func updateVisibleOrder() {
        let displays = MenuBarPlacement.displays()
        let preferred = displays.first { $0.frame.contains(NSEvent.mouseLocation) }?.id
        let positions: [(account: AccountKey, x: CGFloat)] = orderedIDs.compactMap { id in
            guard let entry = entries[id] else { return nil }
            let hosted = hostedFrames[id.autosaveName]
            let local = entry.item.button?.window.flatMap {
                MenuBarPlacement.frames(displays: displays, windows: [$0]).first
            }
            let displayed = preferred.flatMap { hosted?[$0] } ?? local.flatMap { frame in
                let width = entry.artwork?.width ?? 0
                return frame.measure(displayedWidth: width).placement == .visible ? frame.item : nil
            }
            return displayed.map { (entry.model.account, $0.minX) }
        }
        let order = positions.sorted { $0.x < $1.x }.map(\.account)
        if visibleOrder != order { visibleOrder = order }
    }

    func refreshVisibleOrder() async {
        guard !orderedIDs.isEmpty else { return }
        let hosted = await readHostedFrames(on: MenuBarPlacement.displays())
        guard !Task.isCancelled, !orderedIDs.isEmpty else { return }
        hostedFrames = hosted
        updateVisibleOrder()
    }

    func calloutItems() async -> [MenuBarCalloutAnchor.Item] {
        let hosted = menusAreHosted()
        guard openPopover == nil, trackingMenu == nil, hosted || NSMenu.menuBarVisible() else { return [] }
        let displays = MenuBarPlacement.displays()
        let identified = await readHostedFrames(on: displays)
        guard !Task.isCancelled, openPopover == nil, trackingMenu == nil,
              hosted || NSMenu.menuBarVisible() else { return [] }
        let panelNumbers = Set(NSApp.windows.filter { $0 is NSPanel }.map(\.windowNumber))
        let windows = hosted ? MenuBarPlacement.onScreenWindows(ownPanelNumbers: panelNumbers) : nil
        let revealed = hosted ? RemoteMenuBarReveal.displaysWithRevealedBars(displays) : []
        return orderedIDs.flatMap { id -> [MenuBarCalloutAnchor.Item] in
            guard let entry = entries[id], let artwork = entry.artwork else { return [] }
            let frames = entry.item.button?.window.map {
                MenuBarPlacement.frames(displays: displays, forCallouts: true, windows: [$0])
            } ?? []
            let known = identified[id.autosaveName]?.mapValues(MenuBarPlacement.Hosted.placed) ?? [:]
            return MenuBarPlacement.calloutItems(displays: displays, frames: frames, displayedWidth: artwork.width,
                                                 hosted: known, usesRemoteMenuBar: hosted, windows: windows,
                                                 revealedDisplays: revealed).map { item in
                var item = item
                item.artwork = artwork
                return item
            }
        }.sorted { $0.frame.minX < $1.frame.minX }
    }

    func menu(for id: SeparateMenuBarMeter.ID) -> NSMenu? { entries[id]?.contextMenu() }

    private func activate(_ entry: Entry, from event: NSEvent?) {
        let modifiers = event?.modifierFlags ?? []
        guard !modifiers.contains(.command) else { return }
        if event?.type == .rightMouseUp || modifiers.contains(.control) {
            // Return from NSApp.sendEvent before the NSMenu starts its nested tracking loop.
            RunLoop.main.perform(inModes: [.default, .eventTracking]) { [weak self, weak entry] in
                MainActor.assumeIsolated {
                    guard let self, let entry, self.entries[entry.model.id] === entry else { return }
                    self.showMenu(for: entry)
                }
            }
            return
        }
        guard let button = entry.item.button, let window = event?.window ?? button.window,
              let screen = window.screen else { return }
        let anchor = window === button.window ? window.convertToScreen(button.convert(button.bounds, to: nil)) : window.frame
        guard !anchor.isEmpty, screen.frame.intersects(anchor) else { return }
        togglePopover(for: entry.model.id, anchor: anchor, availableFrame: screen.visibleFrame) {
            $0.makeKeyAndOrderFront(nil)
        }
    }

    func togglePopover(for id: SeparateMenuBarMeter.ID, anchor: CGRect, availableFrame: CGRect,
                       present: (SeparateMeterPopoverPanel) -> Void) {
        if openPopover?.id == id { closePopover(); return }
        guard let entry = entries[id], let actions else { return }
        closePopover()
        let panel = actions.openPopover(anchor, availableFrame)
        panel.delegate = entry
        openPopover = (id, panel, anchor)
        actions.popoverVisibilityChanged(true)
        present(panel)
        if panel.isVisible { watchForDismissal() }
    }

    private func watchForDismissal() {
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localEvents = NSEvent.addLocalMonitorForEvents(matching: buttons.union(.keyDown)) { [weak self] event in
            guard let self, let openPopover = self.openPopover else { return event }
            if event.type == .keyDown, event.window === openPopover.panel {
                if event.keyCode == 53 { self.closePopover(); return nil }
                if event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command {
                    switch event.charactersIgnoringModifiers?.lowercased() {
                    case "r": self.actions?.refresh(); return nil
                    case ",":
                        self.closePopover()
                        self.actions?.keyboardSettings()
                        return nil
                    default: break
                    }
                }
            } else if event.window !== openPopover.panel,
                      !self.entries.values.contains(where: { $0.item.button?.window === event.window && event.window != nil }) {
                self.closePopover()
            }
            return event
        }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self] event in
            let point = event.locationInWindow
            Task { @MainActor in
                guard let self, let popover = self.openPopover, !popover.anchor.contains(point) else { return }
                self.closePopover()
            }
        }
    }

    private func closePopover() { openPopover?.panel.close() }

    private func didClose(_ window: NSWindow) {
        guard openPopover?.panel === window else { return }
        openPopover = nil
        if let localEvents { NSEvent.removeMonitor(localEvents) }
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        localEvents = nil
        outsideClicks = nil
        actions?.popoverVisibilityChanged(false)
    }

    private func showMenu(for entry: Entry) {
        closePopover()
        guard let button = entry.item.button, button.window != nil else { return }
        guard let menu = menu(for: entry.model.id) else { return }
        trackingMenu = menu
        defer { trackingMenu = nil }
        let bounds = button.bounds
        menu.popUp(positioning: nil, at: CGPoint(x: bounds.minX, y: button.isFlipped ? bounds.maxY : bounds.minY), in: button)
    }

    @MainActor
    private final class Entry: NSObject, NSWindowDelegate {
        weak var owner: SeparateMenuBarItems?
        let item: Item
        var model: SeparateMenuBarMeter
        private(set) var artwork: MenuBarCalloutGeometry?
        private var rendered: RenderState?
        private var appearanceObservation: NSKeyValueObservation?

        struct RenderState: Equatable {
            let meter: MenuBarMeter
            let palette: MenuBarPalette
            let tuning: MenuBarMeterTuning
            let layout: MenuBarGaugeRenderer.UniformRingLayout
            let selection: MenuBarCalloutSelection?
        }

        init(owner: SeparateMenuBarItems, item: Item, model: SeparateMenuBarMeter) {
            self.owner = owner
            self.item = item
            self.model = model
            super.init()
            if let button = item.button {
                button.target = self
                button.action = #selector(activate)
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.setAccessibilityIdentifier(model.id.autosaveName)
                button.imagePosition = .imageOnly
                button.imageScaling = .scaleNone
                appearanceObservation = button.observe(\.effectiveAppearance) { [weak owner] _, _ in
                    Task { @MainActor in owner?.refreshArtwork() }
                }
            }
        }

        func render(using renderer: MenuBarGaugeRenderer, layout: MenuBarGaugeRenderer.UniformRingLayout,
                    selection: MenuBarCalloutSelection?) {
            guard let button = item.button else { return }
            if button.accessibilityLabel() != model.accessibilityLabel {
                button.setAccessibilityLabel(model.accessibilityLabel)
            }
            let highlight = selection.flatMap { $0.target.matches(model.meter) ? $0 : nil }
            let state = RenderState(meter: model.meter, palette: renderer.palette, tuning: renderer.tuning,
                                    layout: layout, selection: highlight)
            guard rendered != state else { return }
            rendered = state
            let strip = renderer.strip(meters: [model.meter], selection: highlight, layout: layout)
            artwork = .init(width: strip.image.size.width, meters: [model.meter], ranges: strip.ranges)
            let image = NSImage(size: strip.image.size)
            for scale in [1, 2] {
                if let bitmap = MenuBarGaugeRenderer.rasterize(strip.image, scale: scale) { image.addRepresentation(bitmap) }
            }
            button.image = image.representations.isEmpty ? strip.image : image
        }

        func contextMenu() -> NSMenu {
            let menu = NSMenu()
            func add(_ title: String, _ action: Selector) {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                if #available(macOS 27, *) { item.preferredImageVisibility = .hidden }
                menu.addItem(item)
            }
            add("Hide this meter", #selector(hide))
            add("Change label…", #selector(changeLabel))
            add("Menu Bar Settings…", #selector(settings))
            menu.addItem(.separator())
            add("Quit Pacemark", #selector(quit))
            return menu
        }

        @objc private func activate() { owner?.activate(self, from: NSApp.currentEvent) }
        @objc private func hide() { owner?.actions?.hide(model.account) }
        @objc private func changeLabel() { owner?.actions?.changeLabel(model.account) }
        @objc private func settings() { owner?.actions?.settings() }
        @objc private func quit() { owner?.actions?.quit() }

        func windowWillClose(_ notification: Notification) {
            if let window = notification.object as? NSWindow { owner?.didClose(window) }
        }
    }
}
