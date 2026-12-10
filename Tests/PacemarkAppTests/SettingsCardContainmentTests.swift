import AppKit
import PacemarkCore
import SwiftUI
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct SettingsCardContainmentTests {
    private struct Slots {
        let first: PopoverSummarySlot
        let second: PopoverSummarySlot

        static let combinations = PopoverSummarySlot.allCases.flatMap { first in
            PopoverSummarySlot.allCases.filter { $0 == .off || $0 != first }.map {
                Slots(first: first, second: $0)
            }
        }

        var label: String { "\(first.label) / \(second.label)" }

        @MainActor func apply(to store: UsageStore) {
            store.popoverSummarySlot1 = first
            store.popoverSummarySlot2 = second
        }
    }

    @Test(arguments: [CGFloat(1), 2])
    func summarySlotsFitOnFirstRender(scale: CGFloat) async throws {
        let fixture = await Fixture(scale: scale)
        for slots in Slots.combinations {
            slots.apply(to: fixture.store)
            let host = fixture.host(.appearance)
            await host.layout()
            try host.check("First render, \(slots.label) at \(scale)x", summary: slots)
        }
    }

    @Test(arguments: [CGFloat(1), 2])
    func summarySlotsFitWhileChangingSelections(scale: CGFloat) async throws {
        let fixture = await Fixture(scale: scale)
        let enabled = Slots(first: .tightest, second: .nextReset)
        enabled.apply(to: fixture.store)
        let host = fixture.host(.appearance)
        await host.layout()
        try host.check("Before editing, \(enabled.label) at \(scale)x", summary: enabled)
        for slots in Slots.combinations + [enabled] {
            try host.choose(slots.first, in: "First tile")
            try host.choose(slots.second, in: "Second tile")
            await host.layout()
            #expect(fixture.store.popoverSummarySlot1 == slots.first)
            #expect(fixture.store.popoverSummarySlot2 == slots.second)
            try host.check("Changed to \(slots.label) at \(scale)x", summary: slots)
        }
    }

    @Test(arguments: [CGFloat(1), 2])
    func otherSettingsCardsFit(scale: CGFloat) async throws {
        let fixture = await Fixture(scale: scale)
        for pane in SettingsPane.allCases where pane != .appearance {
            let host = fixture.host(pane)
            await host.layout()
            try host.check("\(pane.label) at \(scale)x")
        }
    }

    @Test func reorganizedCardsRenderOnTheirDestinationPanes() async {
        let fixture = await Fixture(scale: 2)
        let general = fixture.host(.general)
        await general.layout()
        #expect(general.cardTitles == [nil, "Updates"])

        let accounts = fixture.host(.accounts)
        await accounts.layout()
        #expect(accounts.cardTitles.last == "Background activity")

        let pace = fixture.host(.pace)
        await pace.layout()
        #expect(pace.cardTitles == ["Reading a meter", "Pace tolerance"])

        let popover = fixture.host(.appearance)
        await popover.layout()
        #expect(popover.cardTitles == ["Preview", "Limits", "Summary tiles", "Account display"])
    }

    @Test(arguments: [CGFloat(1), 2], [false, true])
    func settingsTableColumnsAlignAndSpanTheirCards(scale: CGFloat, minimum: Bool) async throws {
        let width = minimum ? SettingsView.minimumWindowWidth : SettingsView.windowWidth
        let fixture = await Fixture(scale: scale, warmUpSample: true)
        fixture.store.warmUp.setEnabled(true)
        for (pane, columns) in [
            (SettingsPane.warmUp, ["account", "limit", "weekly", "attempt"]),
            (SettingsPane.accounts, ["identity", "source", "lastRead", "actions"]),
        ] {
            let host = fixture.host(pane, width: width)
            await host.layout()
            try host.checkTableColumns(columns, state: "\(pane.label) at \(width) pt, \(scale)x")
        }
        let popoverFixture = await Fixture(scale: scale, scenario: .popoverWindows)
        let limits = popoverFixture.host(.appearance, width: width)
        await limits.layout()
        try limits.checkTableColumns(["account", "limit", "visibility", "paceColor"],
                                      state: "Popover Limits at \(width) pt, \(scale)x",
                                      cardTitles: ["Limits"], cellCounts: ["account": 7, "limit": 7, "visibility": 7, "paceColor": 7])
        let scenarios: [(DemoFixture.MultiAccountScenario, Int, Int)] = [
            (.t3BankedResets, 6, 0), (.expiringResetsMany, 14, 0), (.expiringResetsStale, 2, 1),
        ]
        var reference: [String: CGRect]?
        for (scenario, dated, undated) in scenarios {
            let fixture = await Fixture(scale: scale, scenario: scenario)
            let host = fixture.host(.expiringResets, width: width)
            await host.layout()
            let state = "Expiring Resets (\(scenario.rawValue)) at \(width) pt, \(scale)x"
            let rails = try host.checkTableColumns(
                ["account", "expires", "remaining"], state: state, cardTitles: ["ChatGPT"],
                cellCounts: ["account": dated + undated, "expires": dated, "remaining": dated, "availability": undated]
            )
            let expires = try #require(rails["expires"])
            let remaining = try #require(rails["remaining"])
            #expect(expires.width >= SettingsTableText.number.width("28. Jan · 16:00") + PDS.Space.m)
            #expect(remaining.width >= SettingsTableText.number.width("24d 23h"))
            #expect(abs(remaining.minX - expires.maxX - PDS.Space.m) <= 0.5, "Time column gap in \(state)")
            if let reference {
                for (column, frame) in [("expires", expires), ("remaining", remaining)] {
                    let expected = try #require(reference[column])
                    #expect(abs(frame.minX - expected.minX) <= 0.5, "\(column) leading edge in \(state)")
                    #expect(abs(frame.maxX - expected.maxX) <= 0.5, "\(column) trailing edge in \(state)")
                }
            } else {
                reference = rails
            }
        }
    }

    @Test(arguments: DemoFixture.MultiAccountScenario.allCases)
    func demoSettingsTablesKeepTheirColumnEdges(scenario: DemoFixture.MultiAccountScenario) async throws {
        let fixture = await Fixture(scale: TestHostWindow.requestedScale ?? 2, scenario: scenario)
        if scenario == .menubar { fixture.store.showMenuBarLabels = true }
        for width in [SettingsView.minimumWindowWidth, SettingsView.windowWidth, SettingsView.windowWidth + PDS.Space.l] {
            for scheme in [ColorScheme.light, .dark] {
                for pane in [SettingsPane.accounts, .menuBar] {
                    let state = "\(scenario.rawValue), \(pane.label), \(width) pt, \(scheme)"
                    let host = fixture.host(pane, width: width, scheme: scheme)
                    await host.layoutForMatrix(waitForMeterWidth: pane == .menuBar)
                    try host.check(state)
                    if pane == .accounts {
                        try host.checkAccounts(fixture.store, state: state)
                    } else {
                        try host.checkMeters(fixture.store, state: state)
                    }
                }
            }
        }
    }

    @MainActor private struct Fixture {
        let defaults = DemoMemoryDefaults()
        let store: UsageStore
        let scale: CGFloat

        init(scale: CGFloat, warmUpSample: Bool = false, scenario: DemoFixture.MultiAccountScenario = .sixProviders) async {
            self.scale = scale
            if warmUpSample {
                store = MenuBarRenderHarness.fixtureStore(preferences: Preferences(defaults: defaults), warmUpSample: true)
                await store.refreshAll()
            } else {
                store = await demoGeometryStore(scenario, defaults: defaults)
            }
        }

        func host(_ pane: SettingsPane, width: CGFloat = SettingsView.minimumWindowWidth, scheme: ColorScheme = .light) -> Host {
            Host(
                SettingsView(store: store, navigation: SettingsNavigation(pane: pane),
                             softwareUpdates: DemoSoftwareUpdateController(),
                             preferences: Preferences(defaults: defaults),
                             credentialStore: AppComposition.makeSettingsCredentialStore(isDemo: true),
                             launchControl: DemoLaunchAtLogin(),
                             duplicateDetector: AppComposition.makeSettingsDuplicateDetector(isDemo: true))
                    .environment(\.loadingDate, DemoFixture.now)
                    .environment(\.colorScheme, scheme)
                    .defaultAppStorage(defaults),
                scale: scale, width: width
            )
        }
    }

    @MainActor private final class Host {
        private struct Card {
            let title: String?
            let bounds: CGRect
            let content: [CGRect]
        }

        private let hosting: NSHostingView<AnyView>
        private var cards: [Namespace.ID: Card] = [:]
        private var columns: [Namespace.ID: (name: String, frame: CGRect)] = [:]
        private let scale: CGFloat

        var cardTitles: [String?] {
            cards.values.filter { card in
                !cards.values.contains { $0.bounds != card.bounds && $0.bounds.contains(card.bounds) }
            }
            .sorted { $0.bounds.minY < $1.bounds.minY }
            .map(\.title)
        }

        init(_ view: some View, scale: CGFloat, width: CGFloat = SettingsView.minimumWindowWidth) {
            self.scale = scale
            // Keep every card in the scroll view's viewport without ordering a window.
            let size = CGSize(width: width, height: 3 * SettingsView.windowHeight)
            hosting = NSHostingView(rootView: AnyView(EmptyView()))
            hosting.rootView = AnyView(view
                .frame(width: size.width, height: size.height)
                .environment(\.displayScale, scale)
                .environment(\.pdsSettingsCardFrameProbe, { [weak self] id, title, bounds, content in
                    self?.cards[id] = Card(title: title, bounds: bounds, content: content)
                })
                .environment(\.pdsSettingsColumnFrameProbe, { [weak self] id, column, frame in
                    self?.columns[id] = (column, frame)
                }))
            hosting.frame.size = size
        }

        func layout() async {
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(35))
            hosting.layoutSubtreeIfNeeded()
        }

        func layoutForMatrix(waitForMeterWidth: Bool) async {
            hosting.layoutSubtreeIfNeeded()
            guard waitForMeterWidth else { return }
            // The meter table fits again after its first content-width report.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            hosting.layoutSubtreeIfNeeded()
        }

        private func measured(_ id: String, state: String) throws -> CGRect {
            let frame = try #require(columns.values.first { $0.name == id && !$0.frame.isEmpty }?.frame,
                                     "\(state), missing visible \(id)")
            let card = try #require(cards.values.first { $0.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame) },
                                    "\(state), \(id) escaped its card at \(frame)")
            check(frame, in: card, state: "\(id), \(state)")
            return frame
        }

        private func checkNonOverlapping(_ frames: [(String, CGRect)], state: String) {
            for (index, (part, frame)) in frames.enumerated() {
                for (other, sibling) in frames.dropFirst(index + 1) {
                    let overlap = frame.intersection(sibling)
                    #expect(overlap.isNull || overlap.width <= 0.5 || overlap.height <= 0.5,
                            "\(state), \(part) \(frame) overlaps \(other) \(sibling)")
                }
            }
        }

        func checkAccounts(_ store: UsageStore, state: String) throws {
            for provider in store.enabledFirstSettingsOrder {
                if let surface = UsageSurface.subscription(for: provider), !store.isSurfaceEnabled(surface) { continue }
                let rows = store.accountSettingsRows(for: provider)
                let available = provider == .codex ? store.availableCodexLogins() : []
                if rows.isEmpty && available.isEmpty {
                    for part in ["text", "action"] {
                        _ = try measured("cell.empty.\(provider.raw).\(part)", state: state)
                    }
                }
                for row in rows {
                    let prefix = "cell.\(row.key)."
                    let identity = try measured(prefix + "identity", state: state)
                    let card = try #require(cards.values.filter { $0.bounds.contains(identity) }
                        .min { $0.bounds.height < $1.bounds.height })
                    let tracks = columns.values.filter { card.bounds.contains($0.frame) }
                    let snapshot = store.appDisplaySnapshot(for: row.key)
                    let health = store.accountHealth(for: row, snapshot: snapshot)
                    var parts = ["identity", "source", "actions"]
                    if row.isRemembered { parts.append("remembered") }
                    if health.showsLastReadStatus || (row.isRemembered ? row.lastReadAt : snapshot.capturedAt) != nil {
                        parts.append("lastRead")
                    }
                    var cells: [(String, CGRect)] = []
                    for part in parts {
                        let content = try measured(prefix + part, state: state)
                        check(content, in: card, state: "\(state), \(prefix)\(part)")
                        cells.append((part, content))
                        let trackName = part == "remembered" ? "identity" : part
                        let heading = try #require(tracks.first { $0.name == trackName }?.frame,
                                                   "\(state), missing \(provider) \(trackName) heading")
                        #expect(content.minX >= heading.minX - 0.5 && content.maxX <= heading.maxX + 0.5,
                                "\(state), \(prefix)\(part) \(content) exceeds track \(heading)")
                    }
                    checkNonOverlapping(cells, state: "\(state), \(row.key)")
                }
                for row in available {
                    _ = try measured("cell.\(row.key).availableIdentity", state: state)
                }
            }
        }

        func checkMeters(_ store: UsageStore, state: String) throws {
            let account = try measured("account", state: state)
            let limit = try measured("limit", state: state)
            let left = try measured("left", state: state)
            let resets = try measured("resets", state: state)
            let rows = store.menuBarMeterRows
            if !rows.contains(where: \.isShown) {
                _ = try measured("cell.meters.emptyText", state: state)
                _ = try measured("cell.meters.emptyAction", state: state)
            }
            var labelRail = columns.values.first { $0.name == "label" }?.frame.minX
            for row in rows {
                let prefix = "cell.\(row.key)."
                let name = try measured(prefix + "account", state: state)
                #expect(abs(name.minX - account.minX) <= 0.5, "\(state), \(prefix)Account edges \(name.minX), \(account.minX)")
                if row.account.isRemembered {
                    let remembered = try measured(prefix + "remembered", state: state)
                    checkNonOverlapping([("Account", name), ("Remembered", remembered)], state: "\(state), \(row.key)")
                    continue
                }
                let menu = try measured(prefix + "limit", state: state)
                #expect(menu.minX >= limit.minX - 0.5 && menu.maxX <= left.minX + 0.5,
                        "\(state), \(prefix)Limit \(menu) crossed its column")
                let action = try measured(prefix + "actions", state: state)
                var cells = [("Account", name), ("Limit", menu), ("Actions", action)]
                let reading = store.menuBarReading(for: row, at: DemoFixture.now).selected
                if reading?.value.displayedPercentage != nil {
                    let amount = try measured(prefix + "left", state: state)
                    cells.append(("Left", amount))
                    #expect(abs(amount.maxX - left.maxX) <= 0.5, "\(state), \(prefix)Left edges \(amount.maxX), \(left.maxX)")
                }
                if reading?.reset.text != nil {
                    let time = try measured(prefix + "resets", state: state)
                    cells.append(("Resets", time))
                    #expect(abs(time.maxX - resets.maxX) <= 0.5, "\(state), \(prefix)Resets edges \(time.maxX), \(resets.maxX)")
                }
                if store.showMenuBarLabels {
                    let label = try measured(prefix + "label", state: state)
                    cells.append(("Label", label))
                    if let labelRail {
                        #expect(abs(label.minX - labelRail) <= 0.5, "\(state), \(prefix)Label edges \(label.minX), \(labelRail)")
                    } else {
                        labelRail = label.minX
                    }
                }
                checkNonOverlapping(cells, state: "\(state), \(row.key)")
            }
        }

        private func picker(_ label: String) throws -> NSPopUpButton {
            func find(in view: NSView) -> NSPopUpButton? {
                if let picker = view as? NSPopUpButton, picker.accessibilityIdentifier() == "summary.\(label)" {
                    return picker
                }
                return view.subviews.lazy.compactMap { find(in: $0) }.first
            }
            return try #require(find(in: hosting), "Missing \(label) picker")
        }

        func choose(_ slot: PopoverSummarySlot, in label: String) throws {
            let picker = try picker(label)
            picker.selectItem(withTitle: slot.label)
            let action = try #require(picker.action)
            #expect(NSApp.sendAction(action, to: picker.target, from: picker))
        }

        func check(_ state: String, summary: Slots? = nil) throws {
            #expect(!cards.isEmpty, "No Settings cards measured in \(state)")
            if let summary {
                let titles = Set(cards.values.compactMap(\.title))
                #expect(titles.isSuperset(of: ["Preview", "Account display", "Summary tiles", "Limits"]))
                let card = try #require(cards.values.first { $0.title == "Summary tiles" }, Comment(rawValue: state))
                #expect(card.content.filter { !$0.isEmpty }.count == 2,
                        "Expected both the card header and body in \(state)")
                for (label, slot) in [("First tile", summary.first), ("Second tile", summary.second)] {
                    let picker = try picker(label)
                    #expect(picker.titleOfSelectedItem == slot.label)
                    var frame = picker.convert(picker.bounds, to: hosting)
                    if !hosting.isFlipped { frame.origin.y = hosting.bounds.height - frame.maxY }
                    check(frame, in: card, state: "\(label) in \(state)")
                }
            }
            for card in cards.values {
                let name = card.title ?? "Untitled card"
                #expect(!card.bounds.isEmpty, "\(name) has no background in \(state)")
                #expect(card.content.contains { !$0.isEmpty }, "\(name) has no measured content in \(state)")
                for frame in card.content where !frame.isEmpty {
                    check(frame, in: card, state: state)
                }
            }
        }

        @discardableResult
        func checkTableColumns(_ names: [String], state: String,
                               cardTitles: Set<String> = ["Claude", "ChatGPT", "Google AI"],
                               cellCounts: [String: Int] = [:]) throws -> [String: CGRect] {
            let tolerance: CGFloat = 0.5
            let tables = cards.values.compactMap { card -> (Card, [(name: String, frame: CGRect)])? in
                let tracks = columns.values.filter { card.bounds.contains($0.frame) }
                return tracks.isEmpty ? nil : (card, tracks)
            }
            #expect(Set(tables.compactMap { $0.0.title }).isSuperset(of: cardTitles),
                    "Missing tables in \(state)")
            var rails: [String: CGRect] = [:]
            for (card, columns) in tables {
                let name = card.title ?? "Untitled card"
                let tracks = columns.filter { !$0.name.hasPrefix("cell.") }
                let byName = Dictionary(grouping: tracks, by: \.name)
                #expect(tracks.count == names.count, "Unexpected heading tracks for \(name) in \(state)")
                for column in names {
                    let cells = try #require(byName[column], "Missing \(column) in \(name), \(state)")
                    #expect(cells.count == 1)
                    let frame = try #require(cells.first?.frame)
                    #expect(frame.width > 0)
                    if let reference = rails[column] {
                        #expect(abs(reference.minX - frame.minX) <= tolerance,
                                "\(name) \(column) leading edge in \(state)")
                        #expect(abs(reference.maxX - frame.maxX) <= tolerance,
                                "\(name) \(column) trailing edge in \(state)")
                    } else {
                        rails[column] = frame
                    }
                }
                let left = try #require(tracks.map(\.frame.minX).min())
                let right = try #require(tracks.map(\.frame.maxX).max())
                let inset = PDS.Metrics.cardHorizontalInset
                #expect(abs(left - card.bounds.minX - inset) <= tolerance, "\(name) leading rail in \(state)")
                #expect(abs(card.bounds.maxX - right - inset) <= tolerance, "\(name) trailing rail in \(state)")
                for (column, count) in cellCounts {
                    let cells = columns.filter { $0.name == "cell.\(column)" }
                    #expect(cells.count == count, "\(name) \(column) cell count in \(state)")
                    let start = try #require(rails[column == "availability" ? "expires" : column])
                    let end = try #require(rails[column == "availability" ? "remaining" : column])
                    for cell in cells {
                        #expect(abs(cell.frame.minX - start.minX) <= tolerance, "\(name) \(column) cell leading edge in \(state)")
                        #expect(abs(cell.frame.maxX - end.maxX) <= tolerance, "\(name) \(column) cell trailing edge in \(state)")
                    }
                }
            }
            return rails
        }

        private func check(_ frame: CGRect, in card: Card, state: String) {
            let pixel = 1 / scale
            #expect(!frame.isEmpty && card.bounds.insetBy(dx: -pixel, dy: -pixel).contains(frame),
                    "\(card.title ?? "Untitled card") content \(frame) exceeds background \(card.bounds) in \(state)")
        }
    }
}
