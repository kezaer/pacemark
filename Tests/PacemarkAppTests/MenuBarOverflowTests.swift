import AppKit
import PacemarkCore
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct MenuBarOverflowTests {
    @Test func rejectsClippingAndStaleInBoundsFrames() {
        let right = CGRect(x: 2810, y: 1131, width: 790, height: 38)
        func frame(x: CGFloat, width: CGFloat, y: CGFloat = 1130) -> MenuBarPlacement.Frame {
            .init(display: 2, item: CGRect(x: x, y: y, width: width, height: 39),
                  span: right, isOrdered: true, expandsLeft: true)
        }
        let compact = frame(x: 2817, width: 56)
        let stale = frame(x: 2817, width: 516)
        let clipped = frame(x: 2721, width: 556)
        let placed = frame(x: 3241, width: 36)

        #expect(compact.measure(displayedWidth: 40).availableWidth == 47)
        #expect(stale.measure(displayedWidth: 500, previous: compact).placement == .hidden)
        #expect(stale.measure(displayedWidth: 500, hosted: false).placement == .hidden)
        #expect(clipped.measure(displayedWidth: 540).placement == .hidden)
        #expect(frame(x: 3200, width: 36, y: 1010).measure(displayedWidth: 20).placement == .hidden)
        #expect(placed.measure(displayedWidth: 20).availableWidth == 451)
    }

    @Test func visibilityWinsAcrossDisplayCandidatesInEitherOrder() {
        let placed = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 451)
        let narrower = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 120)
        let zero = MenuBarOverflowPolicy.Sample(.hidden)
        let missing = MenuBarOverflowPolicy.Sample(.unknown)
        #expect(MenuBarPlacement.sharedSample([zero, missing, placed, narrower]) == placed)
        #expect(MenuBarPlacement.sharedSample([narrower, placed, missing, zero]) == placed)
        #expect(MenuBarPlacement.sharedSample([missing]) == missing)
        #expect(MenuBarPlacement.sharedSample([]) == missing)
    }

    @Test func compactMeterKeepsTheDiameterStrokeAndClearanceOfTheFullStrip() {
        var tuning = MenuBarMeterTuning.defaults
        tuning.iconSize = .plus10
        tuning.ringLineWidth = 2
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: true), tuning: tuning, heightLimit: 39)
        let meter = MenuBarMeter(summary: .init(text: "50%", providerID: .claude, detail: nil, isNeutral: false),
                                fill: 0.5, badge: "Work")
        let full = renderer.uniformRingLayout(meters: [meter]).geometry
        let compact = renderer.compactLayout(matching: renderer.uniformRingLayout(meters: [meter])).geometry

        #expect(compact.diameter == full.diameter)
        #expect(compact.stroke == full.stroke)
        #expect(compact.innerRadius == full.innerRadius)
        #expect(!compact.showsLabelBand)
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

        monitor.updatePlacement(.init(.hidden), at: 6)
        monitor.updatePlacement(.init(.hidden), at: 6.4)
        monitor.updatePlacement(.init(.hidden), at: 7)
        monitor.updatePlacement(.init(.hidden), at: 7.4)
        #expect(monitor.presentation == .compactHidden)
        for row in store.menuBarMeterRows.filter(\.isShown) { store.setMenuBarShown(false, for: row) }
        let mark = artwork()
        #expect(mark.meters.isEmpty)
        #expect(mark.image.size.width < compact.image.size.width)
    }
}
