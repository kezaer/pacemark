import AppKit
import ApplicationServices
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

    @Test func trustedHostedBoundsWorkWithoutAPlacedProxyAndIncompleteReadsStayUnknown() {
        let screen = MenuBarPlacement.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1800, height: 1169),
                                              span: CGRect(x: 1010, y: 1131, width: 790, height: 38), expandsLeft: true)
        let parked = MenuBarPlacement.Frame(display: 1, item: .zero, span: screen.span,
                                             isOrdered: false, expandsLeft: true)
        let placed = MenuBarPlacement.Hosted.placed(CGRect(x: 1285, y: 1134, width: 180, height: 30))
        let partial = MenuBarPlacement.Hosted.absent.merging(.unknown)

        #expect(parked.measure(displayedWidth: 164).placement == .hidden)
        #expect(MenuBarPlacement.hostedSample(placed, on: screen, displayedWidth: 164) ==
                .init(.visible, availableWidth: 439))
        #expect(MenuBarPlacement.hostedSample(partial, on: screen, displayedWidth: 164).placement == .unknown)
        #expect(MenuBarPlacement.hostedSample(.absent, on: screen, displayedWidth: 164).placement == .hidden)
        #expect(MenuBarPlacement.Hosted.unknown.merging(placed) == placed)
        #expect(MenuBarPlacement.sharedSample([.init(.hidden), .init(.unknown)]).placement == .unknown)
    }

    @Test func timedOutAXChildrenDoNotMeanALeafIsAbsent() {
        for role in [kAXButtonRole, kAXMenuBarItemRole, kAXStaticTextRole] {
            #expect(MenuBarPlacement.hostLeaf(role: role, childrenError: .cannotComplete) == .unknown)
            #expect(MenuBarPlacement.hostLeaf(role: role, childrenError: .failure) == .unknown)
            #expect(MenuBarPlacement.hostLeaf(role: role, childrenError: .noValue) == .absent)
            #expect(MenuBarPlacement.hostLeaf(role: role, childrenError: .attributeUnsupported) == .absent)
        }
        #expect(MenuBarPlacement.hostLeaf(role: kAXGroupRole, childrenError: .noValue) == .unknown)
        #expect(MenuBarPlacement.hostLeaf(role: kAXButtonRole, childrenError: .success) == .unknown)
    }

    @Test func unchangedUntrustedProxyGetsRecheckedAndRevealsDisplacement() {
        let monitor = MenuBarOverflowMonitor()
        let span = CGRect(x: 1010, y: 1131, width: 790, height: 38)
        func frame(x: CGFloat, width: CGFloat) -> MenuBarPlacement.Frame {
            .init(display: 1, item: CGRect(x: x, y: 1130, width: width, height: 39),
                  span: span, isOrdered: true, expandsLeft: true)
        }
        let stale = frame(x: 1250, width: 216)
        let staleSample = stale.measure(displayedWidth: 200, previous: stale)
        #expect(staleSample.placement == .visible)

        monitor.updateWidths(full: 200, displayed: 200)
        for second in stride(from: 0.0, through: 2695.0, by: 5) {
            monitor.updatePlacement(staleSample, at: second, recheck: .speculative)
            #expect(monitor.presentation == .full)
        }
        monitor.updatePlacement(staleSample, at: 2700, recheck: .speculative)
        #expect(monitor.presentation == .compact)
        #expect(monitor.reportedPresentation == .full)

        monitor.updateWidths(full: 200, displayed: 30)
        let unacknowledged = stale.measure(displayedWidth: 30, previous: stale)
        #expect(unacknowledged.placement == .unknown)
        monitor.updatePlacement(unacknowledged, at: 2700.35)

        let displaced = frame(x: 1040, width: 46).measure(displayedWidth: 30)
        monitor.updatePlacement(displaced, at: 2700.8)
        #expect(monitor.reportedPresentation == .full)
        monitor.updatePlacement(displaced, at: 2701.2)
        #expect(monitor.presentation == .compact)
        #expect(monitor.reportedPresentation == .compact)

        let roomReturns = frame(x: 1420, width: 46).measure(displayedWidth: 30)
        monitor.updatePlacement(roomReturns, at: 2705)
        monitor.updatePlacement(roomReturns, at: 2705.4)
        #expect(monitor.presentation == .full)
        #expect(monitor.reportedPresentation == .full)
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
    func previewFittingReservesSpaceForTheSignInGlyph(dark: Bool) {
        let tuning = MenuBarMeterTuning.defaults
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: dark), tuning: tuning)
        let store = UsageStore(providers: [], preferences: Preferences(defaults: DemoMemoryDefaults()))
        let preview = MenuBarPreviewStrip(store: store, date: .now, tuning: tuning, highlightedAccount: nil)
        let meter = MenuBarMeter(summary: .init(text: "50%", providerID: .claude, detail: nil, isNeutral: false),
                                 fill: 0.5, badge: "Work")
        let meters = [meter, meter]
        let width = 172 + renderer.image(meters: [meter]).size.width

        let ordinary = preview.fittingPrefix(meters: meters, renderer: renderer, width: width, needsSignIn: false)
        let warning = preview.fittingPrefix(meters: meters, renderer: renderer, width: width, needsSignIn: true)
        let roomy = preview.fittingPrefix(meters: meters, renderer: renderer, width: width + 100, needsSignIn: true)

        #expect(ordinary.count == 1)
        #expect(warning.count == 0)
        #expect(warning.image.size == renderer.image(meters: [], needsSignIn: true).size)
        #expect(warning.image.size.width > renderer.image(meters: []).size.width)
        #expect(roomy.count == 1)
        #expect(roomy.image.size.width > ordinary.image.size.width)
    }

    @Test(arguments: [false, true])
    func signInArtworkSurvivesBaseSizeCompactAndAnEmptySelection(dark: Bool) async throws {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        prefs.setSurfaceEnabled(true, for: .antigravitySubscription)
        let account = ProviderAccount.builtIn(for: .antigravity)
        let fixture = DemoFixture.multiFixture(for: .remembered)
        let provider = DemoUsageProvider(
            id: .antigravity, displayName: "Antigravity",
            snapshot: .stale(for: .antigravity, reason: .providerSetup(.antigravitySignedOutInT3))
        )
        let store = UsageStore(
            providers: fixture.providers + [provider], preferences: prefs, accounts: fixture.accounts + [account],
            defaultLoginRecords: fixture.makeDefaultLoginRecordStore()
        )
        await store.refreshAll()
        let hasRememberedRows = store.displayAccounts(for: .claude).contains { $0.isRemembered }
        #expect(hasRememberedRows)
        let tuning = MenuBarMeterTuning(showNumber: true, iconSize: .base)
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: dark), tuning: tuning, heightLimit: 24)
        func art(_ presentation: MenuBarOverflowPolicy.Presentation) -> MenuBarStatusArtwork {
            MenuBarStatusArtwork(store: store, renderer: renderer, presentation: presentation)
        }
        let full = art(.full)
        #expect(full.meters.count > 1)
        #expect(full.needsSignIn)
        #expect(full.accessibilityLabel.hasSuffix("Account sign-in required"))
        for compact in [art(.compact), art(.compactHidden)] {
            #expect(compact.meters.count == 1)
            #expect(compact.needsSignIn)
            #expect(compact.fullWidth == full.fullWidth)
            #expect(compact.image.size.height == full.image.size.height)
            #expect(compact.image.size.width < full.image.size.width)
            let compactWithoutWarning = renderer.compact.image(
                meters: compact.meters, layout: renderer.compactLayout(matching: renderer.uniformRingLayout(meters: full.meters))
            )
            #expect(compact.image.size.width > compactWithoutWarning.size.width)
        }

        for row in store.menuBarMeterRows where row.isShown {
            store.setMenuBarShown(false, for: row)
        }
        let empty = art(.full)
        #expect(empty.meters.isEmpty)
        #expect(empty.needsSignIn)
        #expect(empty.accessibilityLabel == "Pacemark. Account sign-in required")
        let fallback = renderer.image(meters: [])
        #expect(empty.image.size.width > fallback.size.width)
        #expect(empty.image.size.height == fallback.size.height)

        store.setSurfaceEnabled(false, for: .antigravitySubscription)
        let disabled = art(.full)
        #expect(!disabled.needsSignIn)
        #expect(disabled.accessibilityLabel == "Pacemark")
        #expect(disabled.image.size == fallback.size)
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
        var previousTuning = renderer.tuning
        previousTuning.iconSize = .plus20
        let previousRenderer = MenuBarGaugeRenderer(
            palette: .init(isDarkMenuBar: dark), tuning: previousTuning, heightLimit: 39
        )
        let previousWidth = previousRenderer.image(meters: full.meters).size.width
        #expect(full.fullWidth + 20 < previousWidth)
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
