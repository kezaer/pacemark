import AppKit
import ApplicationServices
import PacemarkCore
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct MenuBarOverflowTests {
    @Test(arguments: MenuBarMeterTuning.IconSize.allCases, [24.0, 39.0])
    func combinedArtworkMeasuresAndPaintsEveryGauge(size: MenuBarMeterTuning.IconSize, height: CGFloat) async throws {
        let store = MenuBarRenderHarness.statusStore(preferences: Preferences(defaults: DemoMemoryDefaults()))
        await store.refreshAll()
        for labels in [false, true] {
            store.showMenuBarLabels = labels
            let meters = store.menuBarMeters
            try #require(meters.count == 6)
            for count in 1...meters.count {
                for numbers in [false, true] {
                    let tuning = MenuBarMeterTuning(showNumber: numbers, iconSize: size)
                    let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: true), tuning: tuning,
                                                        heightLimit: height)
                    try checkPaint(renderer, meters: Array(meters.prefix(count)))
                }
            }
        }
    }

    private func checkPaint(_ renderer: MenuBarGaugeRenderer, meters: [MenuBarMeter]) throws {
        let layout = renderer.uniformRingLayout(meters: meters)
        let strip = renderer.strip(meters: meters, layout: layout)
        let gap = MenuBarGaugeRenderer.meterGap
        try #require(strip.ranges.count == meters.count)
        // A single-meter image includes the same two half-gaps as one cell's advance.
        // Each single image rounds up independently, so allow less than one point per cell.
        let cells = meters.map { renderer.image(meters: [$0], layout: layout) }
        let sum = cells.reduce(CGFloat.zero) { $0 + $1.size.width }
        #expect(strip.image.size.width <= sum)
        #expect(strip.image.size.width > sum - CGFloat(meters.count))

        for scale in [1, 2] {
            let painted = try paintedColumns(strip.image, scale: scale)
            for (index, range) in strip.ranges.enumerated() {
                let start = range.lowerBound - gap / 2
                let end = index + 1 < strip.ranges.count ? strip.ranges[index + 1].lowerBound - gap / 2 : strip.image.size.width
                let cellPaint = painted.filter { (start..<end).contains($0) }
                let isolated = try paintedColumns(cells[index], scale: scale)
                let left = try #require(cellPaint.first) - start
                let right = try #require(cellPaint.last) - start
                let expectedLeft = try #require(isolated.first)
                let expectedRight = try #require(isolated.last)
                // Moving a cell to a fractional origin changes antialiasing at its edges.
                #expect(abs(left - expectedLeft) <= 2)
                #expect(abs(right - expectedRight) <= 2)
                #expect(cellPaint.contains(where: range.contains), "Missing gauge \(index) at \(scale)x")
                let hasNumber = renderer.tuning.showNumber && !meters[index].summary.isNeutral
                #expect(cellPaint.contains { $0 >= range.upperBound + 1 } == hasNumber)
            }
        }
    }

    private func paintedColumns(_ image: NSImage, scale: Int) throws -> [CGFloat] {
        let bitmap = try MenuBarRenderHarness.rasterize(image, scale: scale)
        return (0..<bitmap.pixelsWide).filter { x in
            (0..<bitmap.pixelsHigh).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.08 }
        }.map { CGFloat($0) / CGFloat(scale) }
    }

    @Test func sixChosenMetersDropOnlyPercentagesAndRecoverAfterStyleChanges() async throws {
        let store = MenuBarRenderHarness.statusStore(preferences: Preferences(defaults: DemoMemoryDefaults()))
        await store.refreshAll()
        let monitor = MenuBarOverflowMonitor()
        var tuning = MenuBarMeterTuning(showNumber: true, iconSize: .plus30, textSize: .medium)
        func render() -> MenuBarStatusArtwork {
            let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: true), tuning: tuning, heightLimit: 39)
            let artwork = MenuBarStatusArtwork(store: store, renderer: renderer, presentation: monitor.presentation)
            monitor.updateWidths(full: artwork.fullWidth, displayed: artwork.image.size.width,
                                 withoutPercentages: artwork.widthWithoutPercentages, presentation: monitor.presentation)
            return artwork
        }
        func sample(_ placement: MenuBarOverflowPolicy.Sample, at time: TimeInterval) {
            monitor.updatePlacement(placement, at: time)
            monitor.updatePlacement(placement, at: time + 0.4)
        }

        let full = render()
        #expect(full.meters.map(\.summary.providerID) == [.claude, .codex, .codex, .antigravity, .cursor, .grok])
        #expect(full.meters.compactMap(\.badge) == ["100", "200"])
        #expect(full.meters.filter(\.isLiveReading).count == 5)
        #expect(full.meters.last?.summary.needsAttention == true)
        let narrowWidth = try #require(full.widthWithoutPercentages)
        let constrainedWidth = narrowWidth + 12
        #expect(full.fullWidth > constrainedWidth)
        let limitedRoom = MenuBarOverflowPolicy.Sample(.visible, availableWidth: constrainedWidth)
        sample(.init(.hidden), at: 0)
        #expect(monitor.presentation == .withoutPercentages)
        let fallback = render()
        #expect(fallback.meters == full.meters)
        #expect(fallback.image.size.width == narrowWidth)
        #expect(fallback.accessibilityLabel == full.accessibilityLabel)

        tuning.showNumber = false
        let numbersOff = render()
        #expect(numbersOff.widthWithoutPercentages == nil)
        sample(limitedRoom, at: 1)
        #expect(monitor.presentation == .full)
        #expect(render().image.size == fallback.image.size)

        tuning.showNumber = true
        store.showMenuBarLabels = false
        tuning.iconSize = .base
        let smaller = render()
        #expect(smaller.meters.count == 6)
        #expect(smaller.meters.allSatisfy { $0.badge == nil })
        #expect(smaller.fullWidth < full.fullWidth)
        sample(.init(.visible, availableWidth: 400), at: 4)
        #expect(monitor.presentation == .full)

        store.showMenuBarLabels = true
        tuning.iconSize = .plus30
        let restored = render()
        #expect(restored.meters == full.meters)
        #expect(restored.image.size == full.image.size)
    }

    @Test func aCalloutCannotBeUsedAsAStatusItemOrAContextMenuAnchor() {
        let panel = CalloutPanel()
        panel.setContentSize(CGSize(width: 160, height: 60))
        #expect(panel.level == .statusBar)
        #expect(panel.collectionBehavior.contains(.fullScreenNone))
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

    @Test func fullscreenCoverageRequiresTheTopBottomAndAtLeastHalfTheWidth() {
        let screen = CGRect(x: 0, y: 0, width: 1_800, height: 1_100)
        #expect(MenuBarPlacement.coversMenuBar(screen, on: screen))
        #expect(MenuBarPlacement.coversMenuBar(CGRect(x: 900, y: 0, width: 900, height: 1_100), on: screen))
        #expect(!MenuBarPlacement.coversMenuBar(CGRect(x: 0, y: 30, width: 1_800, height: 1_070), on: screen))
    }

    private let notched = MenuBarPlacement.Display(
        id: 1, frame: CGRect(x: 0, y: 0, width: 1_800, height: 1_100),
        windowServerBounds: CGRect(x: 0, y: 0, width: 1_800, height: 1_100),
        span: CGRect(x: 1_010, y: 1_061, width: 790, height: 39), expandsLeft: true, topInset: 39
    )

    private let external = MenuBarPlacement.Display(
        id: 2, frame: CGRect(x: 1_800, y: -120, width: 1_920, height: 1_080),
        windowServerBounds: CGRect(x: 1_800, y: 140, width: 1_920, height: 1_080),
        span: CGRect(x: 1_800, y: 936, width: 1_920, height: 24), expandsLeft: true
    )

    private func statusFrame(on display: MenuBarPlacement.Display, x: CGFloat? = nil, height: CGFloat? = nil,
                             visibility: MenuBarPlacement.CalloutWindowVisibility = .proxy) -> MenuBarPlacement.Frame {
        let height = height ?? display.span.height
        let frame = CGRect(x: x ?? display.span.minX + 100, y: display.span.maxY - height, width: 44, height: height)
        return .init(display: display.id, item: frame, span: display.span, isOrdered: true,
                     expandsLeft: display.expandsLeft, calloutVisibility: visibility)
    }

    private func systemBar(on display: MenuBarPlacement.Display, height: CGFloat? = nil) -> MenuBarPlacement.OnScreenWindow {
        let screen = display.windowServerBounds
        return .init(bounds: CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: height ?? display.span.height),
                     level: Int(CGWindowLevelForKey(.mainMenuWindow)), isMenuBarOwner: true)
    }

    private final class SpaceWindow: NSWindow {
        var onSpace = true
        var orderedVisible = true
        var unobscured = true
        /// The fixture's frame, reported as is. AppKit places a real window against the
        /// runner's actual displays, which differ between machines (a hosted runner's
        /// screen is not the 1800×1100 fixture), so these tests never read it back.
        var fixtureFrame: CGRect?
        override var isOnActiveSpace: Bool { onSpace }
        override var isVisible: Bool { orderedVisible }
        override var occlusionState: NSWindow.OcclusionState { unobscured ? .visible : [] }
        override var frame: NSRect { fixtureFrame ?? super.frame }
        override var screen: NSScreen? { fixtureFrame == nil ? super.screen : nil }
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
        let button = NSStatusBarButton(frame: CGRect(x: 0, y: 0, width: 40, height: 24))
        window.contentView?.addSubview(button)
        button.isHidden = true
        #expect(MenuBarPlacement.calloutWindowVisibility(window) == .hidden)
        button.isHidden = false
        window.orderedVisible = false
        #expect(MenuBarPlacement.calloutWindowVisibility(window) == .hidden)
    }

    @Test func calloutFramesKeepVisibleAndProxyStatusWindowsAndFilterHiddenOnes() {
        func window(x: CGFloat, onSpace: Bool = true, hidden: Bool = false) -> SpaceWindow {
            let bounds = statusFrame(on: notched, x: x).item
            let window = SpaceWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.fixtureFrame = bounds
            window.level = .statusBar
            window.onSpace = onSpace
            window.contentView?.isHidden = hidden
            return window
        }
        let windows = [window(x: 1_100), window(x: 1_160, onSpace: false), window(x: 1_220, hidden: true)]
        let frames = MenuBarPlacement.frames(displays: [notched], forCallouts: true, windows: windows)
        #expect(frames.map(\.calloutVisibility) == [.visible, .proxy])
        #expect(frames.map(\.item.minX) == [1_100, 1_160])
    }

    @Test func onlyTheRemoteMenuBarCanUseAnOffSpaceReplica() {
        let proxy = statusFrame(on: notched)
        for usesRemoteMenuBar in [false, true] {
            let items = MenuBarPlacement.calloutItems(displays: [notched], frames: [proxy], displayedWidth: 28,
                usesRemoteMenuBar: usesRemoteMenuBar, windows: [systemBar(on: notched)], revealedDisplays: [notched.id])
            #expect(items.map(\.frame) == (usesRemoteMenuBar ? [proxy.item] : []))
        }
    }

    @Test func trustedHostedGeometryWinsAndOnlyAVisibleLocalFrameCanReplaceProxyEvidence() {
        let proxy = statusFrame(on: notched)
        let local = statusFrame(on: notched, x: 1_240, visibility: .visible)
        let hostedFrame = statusFrame(on: notched, x: 1_380).item
        let clippedFrame = hostedFrame.offsetBy(dx: -500, dy: 0)
        let staleFrame = hostedFrame.insetBy(dx: -50, dy: 0)
        let bar = systemBar(on: notched)
        let cover = MenuBarPlacement.OnScreenWindow(bounds: notched.windowServerBounds,
            level: Int(CGWindowLevelForKey(.mainMenuWindow)))

        func resolved(_ frames: [MenuBarPlacement.Frame], hosted: MenuBarPlacement.Hosted = .unknown,
                      windows: [MenuBarPlacement.OnScreenWindow]? = nil) -> CGRect? {
            MenuBarPlacement.calloutItems(displays: [notched], frames: frames, displayedWidth: 28,
                hosted: [notched.id: hosted], usesRemoteMenuBar: true, windows: windows,
                revealedDisplays: [notched.id]).first?.frame
        }
        #expect(resolved([proxy, local]) == local.item)
        #expect(resolved([proxy, local], windows: [bar, cover]) == local.item)
        #expect(resolved([proxy], hosted: .placed(hostedFrame), windows: [bar]) == hostedFrame)
        #expect(resolved([proxy, local], hosted: .placed(hostedFrame), windows: [bar]) == hostedFrame)
        #expect(resolved([proxy], hosted: .placed(hostedFrame)) == nil)
        #expect(resolved([proxy], hosted: .placed(hostedFrame), windows: [bar, cover]) == nil)
        #expect(resolved([proxy], hosted: .placed(clippedFrame), windows: [bar]) == nil)
        #expect(resolved([proxy], hosted: .placed(staleFrame), windows: [bar]) == nil)
        #expect(resolved([proxy, local], hosted: .absent, windows: [bar]) == nil)
    }

    @Test func notchInsetAndUnrelatedWindowsCannotConfirmAnAutoHiddenBar() {
        let bar = systemBar(on: notched)
        let hiddenBar = MenuBarPlacement.OnScreenWindow(bounds: bar.bounds.offsetBy(dx: 0, dy: -38),
            level: bar.level, isMenuBarOwner: true)
        let transparentBar = MenuBarPlacement.OnScreenWindow(bounds: bar.bounds, level: bar.level,
            alpha: 0, isMenuBarOwner: true)
        let nonSystemStrip = MenuBarPlacement.OnScreenWindow(bounds: bar.bounds, level: bar.level)
        let placed = statusFrame(on: notched)
        let behindNotch = statusFrame(on: notched, x: 980)

        func frames(windows: [MenuBarPlacement.OnScreenWindow]?, revealed: Bool = true) -> [CGRect] {
            MenuBarPlacement.calloutItems(displays: [notched], frames: [behindNotch, placed], displayedWidth: 28,
                usesRemoteMenuBar: true, windows: windows, revealedDisplays: revealed ? [notched.id] : []).map(\.frame)
        }
        #expect(frames(windows: nil).isEmpty)
        #expect(frames(windows: [hiddenBar, transparentBar, nonSystemStrip, systemBar(on: external)]).isEmpty)
        #expect(frames(windows: [bar], revealed: false).isEmpty)
        #expect(frames(windows: [bar]) == [placed.item])
    }

    @Test func letterboxedFullscreenOnOneDisplayUsesTheOtherDisplaysConfirmedBar() {
        let desktop = notched.windowServerBounds
        let letterboxed = CGRect(x: desktop.minX, y: desktop.minY + notched.topInset,
                                 width: desktop.width, height: desktop.height - notched.topInset)
        let fullscreen = MenuBarPlacement.OnScreenWindow(bounds: letterboxed, level: 0)
        let second = statusFrame(on: external)
        let first = statusFrame(on: notched)
        let bars = [systemBar(on: notched), systemBar(on: external, height: 20)]

        func items(first: MenuBarPlacement.Frame) -> [MenuBarCalloutAnchor.Item] {
            MenuBarPlacement.calloutItems(displays: [notched, external], frames: [first, second], displayedWidth: 28,
                usesRemoteMenuBar: true, windows: [fullscreen] + bars, revealedDisplays: [external.id])
        }
        #expect(items(first: first).map(\.display) == [external.id])
        // Even a usable local frame loses to a display with fresh system-bar evidence.
        let local = statusFrame(on: notched, visibility: .visible)
        let candidates = items(first: local)
        #expect(candidates.map(\.menuBarConfirmed) == [false, true])
        let anchor = MenuBarCalloutAnchor.resolve(items: candidates, preferredDisplay: notched.id, artworkWidth: 28,
                                                  meter: nil, size: CGSize(width: 180, height: 40))
        #expect(anchor?.display == external.id)
    }

    @Test func displaysSharingSpacesUseTheMainIdentifierAndOnlyThePrimaryBar() {
        var lookups: [String] = []
        let revealed = RemoteMenuBarReveal.revealedDesktopDisplays([external.id, notched.id],
            separateSpaces: false, mainDisplay: notched.id, uuid: { _ in "hardware-uuid" }, currentSpace: { identifier in
                lookups.append(identifier)
                return identifier == "Main" ? 1 : 0
            }, spaceType: { _ in 0 }, reveal: { _ in 1 })
        let items = MenuBarPlacement.calloutItems(displays: [external, notched],
            frames: [statusFrame(on: external), statusFrame(on: notched)], displayedWidth: 28,
            usesRemoteMenuBar: true, windows: [systemBar(on: external), systemBar(on: notched)], revealedDisplays: revealed)
        #expect(lookups == ["Main"])
        #expect(items.map(\.display) == [notched.id])
    }

    @Test(arguments: [nil, "hardware-uuid"] as [String?])
    func aMissingOrUnmappedDisplayUUIDFallsBackToMain(uuid: String?) {
        var lookups: [String] = []
        let revealed = RemoteMenuBarReveal.revealedDesktopDisplays([external.id],
            separateSpaces: true, mainDisplay: notched.id, uuid: { _ in uuid }, currentSpace: { identifier in
                lookups.append(identifier)
                return identifier == "Main" ? 1 : 0
            }, spaceType: { _ in 0 }, reveal: { _ in 1 })
        #expect(lookups == [uuid, "Main"].compactMap { $0 })
        #expect(revealed == [external.id])
    }

    @Test func alwaysRevealedMenuBarDoesNotMakeANativeFullscreenSpaceAPlaceForCallouts() {
        let revealed = RemoteMenuBarReveal.revealedDesktopDisplays([notched.id, external.id], separateSpaces: true,
            mainDisplay: notched.id, uuid: { String($0) }, currentSpace: { UInt64($0) ?? 0 },
            spaceType: { $0 == UInt64(notched.id) ? 4 : 0 }, reveal: { _ in 1 })
        let items = MenuBarPlacement.calloutItems(displays: [notched, external],
            frames: [statusFrame(on: notched), statusFrame(on: external)], displayedWidth: 28,
            usesRemoteMenuBar: true, windows: [systemBar(on: notched), systemBar(on: external)], revealedDisplays: revealed)
        #expect(items.map(\.display) == [external.id])
    }

    @Test func largeAndAutoHideRevealedBarsUseTheSystemHeightWithoutCrossingTheNotch() {
        let large = statusFrame(on: notched, height: 48)
        let revealed = statusFrame(on: external, height: 32)
        let behindNotch = statusFrame(on: notched, x: 980, height: 48)
        let windows = [systemBar(on: notched, height: 48), systemBar(on: external, height: 32)]
        let items = MenuBarPlacement.calloutItems(displays: [notched, external],
            frames: [behindNotch, large, revealed], displayedWidth: 28,
            hosted: [external.id: .placed(revealed.item)], usesRemoteMenuBar: true,
            windows: windows, revealedDisplays: [notched.id, external.id])
        #expect(items.map(\.frame) == [large.item, revealed.item])
        #expect(items.map(\.span.height) == [48, 32])
        #expect(items.first?.span.minX == notched.span.minX)
    }

    @Test func floatingHalfScreenWindowBelowAConfirmedNotchedBarLeavesTheCalloutVisible() {
        let bounds = notched.windowServerBounds
        let halfScreen = CGRect(x: bounds.midX, y: bounds.minY + notched.topInset,
                                width: bounds.width / 2, height: bounds.height - notched.topInset)
        let floating = MenuBarPlacement.OnScreenWindow(bounds: halfScreen, level: Int(CGWindowLevelForKey(.floatingWindow)))
        let proxy = statusFrame(on: notched)
        let items = MenuBarPlacement.calloutItems(displays: [notched], frames: [proxy], displayedWidth: 28,
            usesRemoteMenuBar: true, windows: [systemBar(on: notched), floating], revealedDisplays: [notched.id])
        #expect(items.map(\.frame) == [proxy.item])
    }

    @Test(arguments: [CGWindowLevelKey.normalWindow, .floatingWindow, .mainMenuWindow, .statusWindow, .popUpMenuWindow,
                      .overlayWindow])
    func fullscreenWindowsAtAppLevelsHoldProxyCallouts(level: CGWindowLevelKey) {
        let windowLevel = Int(CGWindowLevelForKey(level))
        let desktop = notched.windowServerBounds
        let cover = MenuBarPlacement.OnScreenWindow(bounds: desktop, level: windowLevel)
        let ownPanel = MenuBarPlacement.OnScreenWindow(bounds: desktop, level: windowLevel, isOwnPanel: true)
        let transparent = MenuBarPlacement.OnScreenWindow(bounds: desktop, level: windowLevel, alpha: 0)
        let safeArea = CGRect(x: desktop.minX, y: desktop.minY + notched.topInset,
                              width: desktop.width, height: desktop.height - notched.topInset)
        let letterboxed = MenuBarPlacement.OnScreenWindow(bounds: safeArea, level: windowLevel)
        func resolves(extra: [MenuBarPlacement.OnScreenWindow]) -> Bool {
            !MenuBarPlacement.calloutItems(displays: [notched], frames: [statusFrame(on: notched)], displayedWidth: 28,
                usesRemoteMenuBar: true, windows: [systemBar(on: notched)] + extra, revealedDisplays: [notched.id]).isEmpty
        }
        let belowBar = windowLevel < Int(CGWindowLevelForKey(.mainMenuWindow))
        #expect(resolves(extra: [cover]) == belowBar)
        #expect(resolves(extra: [ownPanel, transparent]))
        #expect(resolves(extra: [letterboxed]) == belowBar)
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
        let bounds = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let screen = MenuBarPlacement.Display(id: 1, frame: bounds, windowServerBounds: bounds,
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
                DemoUsageProvider(id: .grok, displayName: ProviderID.grok.displayName,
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
        let bitmaps = full.image.representations.compactMap { $0 as? NSBitmapImageRep }
        #expect(bitmaps.count == full.image.representations.count)
        #expect(bitmaps.map(\.pixelsWide).sorted() == [1, 2].map { $0 * Int(full.image.size.width) })
        #expect(bitmaps.allSatisfy { $0.size == full.image.size })
        #expect(full.accessibilityLabel.contains("X Subscription, signed out"))
        #expect(full.accessibilityLabel.hasSuffix("Account sign-in required"))

        let signedOut = try #require(full.meters.last)
        #expect(signedOut.summary.needsAttention)
        #expect(signedOut.summary.isNeutral)
        #expect(signedOut.fill == nil)
        let neutral = MenuBarMeter(summary: .init(text: "", providerID: .grok, detail: nil, isNeutral: true),
                                   fill: nil, glyph: signedOut.glyph)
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
