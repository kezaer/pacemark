import AppKit
import ApplicationServices
import PacemarkCore
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct MenuBarOverflowTests {
    @Test func aCalloutCannotBeUsedAsAStatusItemOrAContextMenuAnchor() {
        let panel = CalloutPanel()
        panel.setContentSize(CGSize(width: 160, height: 60))
        #expect(panel.level == .statusBar)
        #expect(!MenuBarPlacement.isStatusWindowCandidate(panel))
        #expect(MenuBarPlacement.statusButton(in: panel) == nil)
        #expect(StatusItemContextMenu.statusAnchor(at: CGPoint(x: 10, y: 10), source: panel, windows: [panel]) == nil)
    }

    @Test func anOpenPopoverOrAnyTrackingMenuSuppressesCalloutPlacement() async {
        let monitor = MenuBarOverflowMonitor()
        let first = NSMenu()
        let second = NSMenu()
        #expect(!monitor.calloutsSuppressed)
        monitor.setPopoverOpen(true)
        #expect(monitor.calloutsSuppressed)
        #expect(await monitor.calloutItems(width: 80).isEmpty)
        monitor.setMenuTracking(true, menu: first)
        monitor.setMenuTracking(true, menu: second)
        monitor.setPopoverOpen(false)
        monitor.setMenuTracking(false, menu: first)
        #expect(monitor.calloutsSuppressed)
        #expect(await monitor.calloutItems(width: 80).isEmpty)
        monitor.setMenuTracking(false, menu: second)
        #expect(!monitor.calloutsSuppressed)
    }

    @Test func hostedBoundsAloneDoNotProveAnAutoHiddenOrFullscreenMenuBarIsVisible() {
        let screen = CGRect(x: 0, y: 0, width: 1_800, height: 1_100)
        var display = MenuBarPlacement.Display(id: 7, frame: screen,
            span: CGRect(x: 0, y: 1_070, width: 1_800, height: 30), expandsLeft: true)
        let frame = CGRect(x: 1_400, y: 1_070, width: 100, height: 30)
        let hosted = MenuBarPlacement.Hosted.placed(frame)
        func anchor(local: CGRect? = nil, covered: Bool = false) -> CGRect? {
            MenuBarPlacement.calloutFrame(on: display, displayedWidth: 90, local: local,
                                         hosted: hosted, fullscreenCover: covered)
        }
        #expect(anchor() == frame)
        #expect(anchor(covered: true) == nil)
        display.menuBarReserved = false
        #expect(anchor() == nil)
        #expect(anchor(local: frame, covered: true) == frame)
        #expect(MenuBarPlacement.coversMenuBar(screen, on: screen))
        #expect(MenuBarPlacement.coversMenuBar(CGRect(x: 900, y: 0, width: 900, height: 1_100), on: screen))
        #expect(!MenuBarPlacement.coversMenuBar(CGRect(x: 0, y: 30, width: 1_800, height: 1_070), on: screen))
    }

    private final class SpaceWindow: NSWindow {
        var onSpace = true
        var orderedVisible = true
        var unobscured = true
        override var isOnActiveSpace: Bool { onSpace }
        override var isVisible: Bool { orderedVisible }
        override var occlusionState: NSWindow.OcclusionState { unobscured ? .visible : [] }
    }

    @Test func onlyAnOrderedUnobscuredStatusWindowOnTheActiveSpaceProvesLocalVisibility() {
        let window = SpaceWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .statusBar
        #expect(MenuBarPlacement.calloutWindowVisibility(window) == .visible)
        window.onSpace = false
        #expect(MenuBarPlacement.calloutWindowVisibility(window) == .proxy)
        window.onSpace = true
        window.unobscured = false
        #expect(MenuBarPlacement.calloutWindowVisibility(window) == .proxy)
        window.unobscured = true
        window.contentView?.isHidden = true
        #expect(MenuBarPlacement.calloutWindowVisibility(window) == .hidden)
        window.contentView?.isHidden = false
        window.orderedVisible = false
        #expect(MenuBarPlacement.calloutWindowVisibility(window) == .hidden)
    }

    @Test(arguments: [false, true])
    func remoteReplicaCanAnchorOnAReservedUncoveredBarWhenAppKitReportsNoActiveSpace(unoccluded: Bool) {
        let screen = CGRect(x: 0, y: 0, width: 1_800, height: 1_100)
        var display = MenuBarPlacement.Display(id: 1, frame: screen,
            span: CGRect(x: 1_010, y: 1_061, width: 790, height: 39), expandsLeft: true, menuBarReserved: true)
        let frame = CGRect(x: 1_250, y: 1_061, width: 44, height: 39)
        let window = SpaceWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .statusBar
        window.onSpace = false
        window.unobscured = unoccluded
        let visibility = MenuBarPlacement.calloutWindowVisibility(window)
        #expect(visibility == .proxy)

        func anchor(covered: Bool = false, hosted: MenuBarPlacement.Hosted = .unknown) -> CGRect? {
            MenuBarPlacement.calloutFrame(on: display, displayedWidth: 28, local: nil,
                                          proxy: visibility == .proxy ? frame : nil,
                                          hosted: hosted, fullscreenCover: covered)
        }
        #expect(anchor() == frame)
        #expect(anchor(covered: true) == nil)
        #expect(anchor(hosted: .absent) == nil)
        display.menuBarReserved = false
        #expect(anchor() == nil)
    }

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
    func signedOutAccountKeepsItsDottedMeterWithoutAddingArtwork(dark: Bool) async throws {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let claude = ProviderAccount.builtIn(for: .claude)
        let grok = ProviderAccount.builtIn(for: .grok)
        preferences.menuBarMeterSelection = .init(items: [.init(account: claude.key), .init(account: grok.key)])
        let store = UsageStore(
            providers: [
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
                DemoUsageProvider(id: .grok, displayName: "Grok",
                                  snapshot: .stale(for: .grok, reason: .providerSetup(.grokAuthAbsent))),
            ],
            preferences: preferences, accounts: [claude, grok], now: { DemoFixture.now }
        )
        await store.refreshAll()
        let tuning = MenuBarMeterTuning(showNumber: true, iconSize: .base)
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: dark), tuning: tuning, heightLimit: 24)

        let full = MenuBarStatusArtwork(store: store, renderer: renderer, presentation: .full)
        #expect(full.meters.map(\.sourceAccountKey) == [claude.key, grok.key])
        #expect(full.image.size == renderer.image(meters: full.meters).size)
        #expect(full.accessibilityLabel.contains("Grok, no reading"))
        #expect(full.accessibilityLabel.hasSuffix("Account sign-in required"))

        let signedOut = try #require(full.meters.last)
        #expect(signedOut.summary.needsAttention)
        #expect(signedOut.summary.isNeutral)
        #expect(signedOut.fill == nil)
        let neutral = MenuBarMeter(summary: .init(text: "", providerID: .grok, detail: nil, isNeutral: true),
                                   fill: nil, glyph: .providerMark(.grok))
        let dottedImage = renderer.image(meters: [signedOut])
        let solidImage = renderer.image(meters: [neutral])
        #expect(dottedImage.size == solidImage.size)
        let dottedPixels = try #require(dottedImage.tiffRepresentation)
        let solidPixels = try #require(solidImage.tiffRepresentation)
        #expect(dottedPixels != solidPixels)

        let layout = renderer.compactLayout(matching: renderer.uniformRingLayout(meters: full.meters))
        for presentation in [MenuBarOverflowPolicy.Presentation.compact, .compactHidden] {
            let compact = MenuBarStatusArtwork(store: store, renderer: renderer, presentation: presentation)
            #expect(compact.meters.map(\.sourceAccountKey) == [claude.key])
            #expect(compact.image.size == renderer.compact.image(meters: compact.meters, layout: layout).size)
            #expect(compact.fullWidth == full.fullWidth)
            #expect(compact.accessibilityLabel.hasSuffix("Account sign-in required"))
        }

        for row in store.menuBarMeterRows.filter(\.isShown) { store.setMenuBarShown(false, for: row) }
        let empty = MenuBarStatusArtwork(store: store, renderer: renderer, presentation: .full)
        #expect(empty.meters.isEmpty)
        #expect(empty.image.size == renderer.image(meters: []).size)
        #expect(empty.accessibilityLabel == "Pacemark. Account sign-in required")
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
