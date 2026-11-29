import AppKit
import PacemarkCore
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct MenuBarOverflowTests {
    @Test func measuresTheHostingDisplayAndRejectsAFrameUnderTheNotch() {
        let left = CGRect(x: 1800, y: 1131, width: 790, height: 38)
        let right = CGRect(x: 2810, y: 1131, width: 790, height: 38)
        let clipped = CGRect(x: 2721, y: 1130, width: 556, height: 39)
        let compact = CGRect(x: 3241, y: 1130, width: 36, height: 39)

        #expect(MenuBarPlacement.measure(clipped, within: [left, right], isVisible: true, displayedWidth: 540).placement == .hidden)
        #expect(MenuBarPlacement.measure(compact, within: [left, right], isVisible: true, displayedWidth: 20).availableWidth == 451)
        #expect(MenuBarPlacement.measure(.zero, within: [right], isVisible: true, displayedWidth: 20).placement == .hidden)
    }

    @Test(arguments: [false, true])
    func switchesToAnUnlabelledTightestMeterAndRestoresTheConfiguredStrip(dark: Bool) async throws {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        DemoFixture.applyMenuBarDemoPreferences(to: preferences)
        let fixture = DemoFixture.multiFixture(for: .menubar)
        let date = DemoFixture.now
        let store = UsageStore(providers: fixture.providers, preferences: preferences, accounts: fixture.accounts,
                               now: { date })
        await store.refreshAll()
        let selection = store.menuBarMeterSelection
        let storedSelection = preferences.menuBarMeterSelection
        let labelsEnabled = store.showMenuBarLabels

        let monitor = MenuBarOverflowMonitor()
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: dark), tuning: .defaults, heightLimit: 39)
        func artwork() -> MenuBarStatusArtwork {
            MenuBarStatusArtwork(store: store, renderer: renderer, presentation: monitor.presentation)
        }
        let full = artwork()
        #expect(full.meters.count > 1)
        #expect(full.meters.contains { $0.badge != nil })
        monitor.updateWidths(full: full.fullWidth, displayed: full.image.size.width)
        monitor.updatePlacement(.init(.hidden), at: 0)
        monitor.updatePlacement(.init(.hidden), at: 0.4)

        #expect(monitor.presentation == .compact)
        let compact = artwork()
        let tightest = try #require(PopoverSummaryRecipe.tightest(
            candidates: store.summaryCandidates(at: date), now: date, paceTolerance: store.paceTolerance
        ))
        #expect(compact.meters.map(\.sourceAccountKey) == [tightest.candidate.key])
        #expect(compact.meters.map(\.badge) == [nil])
        #expect(compact.image.size.width < full.image.size.width)
        #expect(compact.fullWidth == full.fullWidth)
        monitor.updateWidths(full: compact.fullWidth, displayed: compact.image.size.width)
        monitor.updatePlacement(.init(.hidden), at: 1)
        monitor.updatePlacement(.init(.hidden), at: 1.4)
        #expect(monitor.presentation == .compactHidden)
        #expect(artwork().accessibilityLabel == compact.accessibilityLabel)

        let room = MenuBarOverflowPolicy.Sample(.visible, availableWidth: full.fullWidth + 20)
        monitor.updatePlacement(room, at: 2)
        monitor.updatePlacement(room, at: 2.4)
        monitor.updatePlacement(room, at: 5)
        monitor.updatePlacement(room, at: 5.4)
        #expect(monitor.presentation == .full)
        #expect(artwork().meters == full.meters)
        #expect(artwork().image.size == full.image.size)
        #expect(store.menuBarMeterSelection == selection)
        #expect(preferences.menuBarMeterSelection == storedSelection)
        #expect(store.showMenuBarLabels == labelsEnabled)
    }
}
