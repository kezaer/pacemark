import AppKit
import Foundation
import PacemarkCore
import SwiftUI
import Testing
@testable import Pacemark

/// SQ1: when the popover's window is shorter than its content, the footer must
/// stay in the window and the card list gives up the difference. OS-independent: the window here is sized by hand, the way a
/// `MenuBarExtra` window that grew late or too little would be.
@MainActor
@Suite(.sharedAppState, .serialized)
struct PopoverWindowHeightFitTests {
    // MARK: Hosted popover in a short window

    /// Where the footer landed, in the hosting view's top-left coordinates.
    @MainActor
    private final class FooterProbe {
        var frames: [PopoverFooterPart: CGRect] = [:]
    }

    @MainActor
    private struct Hosted {
        let hosting: NSHostingView<AnyView>
        let window: NSWindow
        let footer: FooterProbe

        func settle(turns: Int = 40) async {
            for _ in 0..<turns {
                try? await Task.sleep(for: .milliseconds(5))
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
        }

        /// Resizes the window with its top edge kept, as under the status item.
        func resize(height: CGFloat, width: CGFloat) {
            let top = window.frame.maxY
            window.setFrame(NSRect(x: window.frame.minX, y: top - height, width: width, height: height), display: false)
        }

        var scrollView: NSScrollView? {
            func find(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                for child in view.subviews { if let found = find(child) { return found } }
                return nil
            }
            return find(hosting)
        }

        var viewportFrame: CGRect? {
            guard let clip = scrollView?.contentView else { return nil }
            let frame = clip.convert(clip.bounds, to: hosting)
            return hosting.isFlipped ? frame : CGRect(x: frame.minX, y: hosting.bounds.maxY - frame.maxY,
                                                      width: frame.width, height: frame.height)
        }

        var viewport: CGFloat? { viewportFrame?.height }

        func teardown() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    /// Hosts the popover at its own fitting size, then shortens the window by `shortfall` from
    /// the bottom (top edge kept, as under the status item). The hosting view's sizing options
    /// are cleared first so it can't push the window back to its fitting size: the
    /// `MenuBarExtra` window keeps whatever height its host gave it.
    private func host(
        _ store: UsageStore, shortfall: CGFloat, displayScale: CGFloat? = nil
    ) async -> (Hosted, fitting: NSSize, viewport: CGFloat) {
        let hosted = await hostInWindow(store, fitsWindow: false, displayScale: displayScale)
        await hosted.settle()
        let fitting = hosted.hosting.fittingSize
        hosted.hosting.sizingOptions = []
        hosted.resize(height: fitting.height, width: fitting.width)
        await hosted.settle()
        let fullViewport = hosted.viewport ?? 0
        hosted.resize(height: fitting.height - shortfall, width: fitting.width)
        await hosted.settle()
        return (hosted, fitting, fullViewport)
    }

    /// The popover in a parked 800×900 window, inside a plain container: as a window's content
    /// view, a hosting view sizes the window to the content whatever its sizing options.
    private func hostInWindow(_ store: UsageStore, fitsWindow: Bool, displayScale: CGFloat? = nil) async -> Hosted {
        let probe = FooterProbe()
        let root = PopoverView(store: store, onOpenSettings: { _ in }, fitsMenuBarWindowHeight: fitsWindow)
            .transformEnvironment(\.displayScale) { if let displayScale { $0 = displayScale } }
            .overlayPreferenceValue(PopoverFooterAnchorKey.self) { anchors in
                GeometryReader { proxy in
                    let origin = proxy.frame(in: .global).origin
                    let frames = anchors.mapValues { proxy[$0].offsetBy(dx: origin.x, dy: origin.y) }
                    Color.clear.onChange(of: frames, initial: true) { probe.frames = frames }
                }
            }
        let hosting = NSHostingView(rootView: AnyView(root.testHostDisplayScale()))
        let window = TestHostWindow(size: NSSize(width: 800, height: 900))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 900))
        window.contentView = container
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        window.orderFrontRegardless()
        return Hosted(hosting: hosting, window: window, footer: probe)
    }

    private func defaults() -> UserDefaults {
        DemoMemoryDefaults()
    }

    private func store(
        _ pairs: [(account: ProviderAccount, provider: any UsageProvider)], layout: AccountLayout
    ) async -> UsageStore {
        let prefs = Preferences(defaults: defaults())
        for id in Set(pairs.map(\.account.providerID)) {
            if let surface = UsageSurface.subscription(for: id) { prefs.setSurfaceEnabled(true, for: surface) }
        }
        let registry = AccountRegistry(defaults: defaults())
        registry.seed(pairs.map(\.account))
        let store = UsageStore(
            providers: pairs.map(\.provider),
            preferences: prefs,
            accounts: pairs.map(\.account),
            accountRegistry: registry,
            providerFactory: { account in
                DemoUsageProvider(
                    id: account.providerID, displayName: account.providerID.displayName,
                    snapshot: .pending(for: account.providerID), accountID: account.id
                )
            },
            previewAccountLayout: layout
        )
        await store.refreshAll()
        return store
    }

    private func singleClaude(layout: AccountLayout = .standard) async -> UsageStore {
        await store([(
            ProviderAccount.builtIn(for: .claude),
            DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot)
        )], layout: layout)
    }

    private func multiSeven(layout: AccountLayout = .standard) async -> UsageStore {
        let fixture = DemoFixture.multiFixture(for: .multiSeven)
        return await store(Array(zip(fixture.accounts, fixture.providers)), layout: layout)
    }

    @Test func reportsRequestedDisplayScale() throws {
        guard let requested = TestHostWindow.requestedScale else { return }
        let window = TestHostWindow(size: NSSize(width: 100, height: 100))
        defer { window.close() }
        let host = NSHostingView(rootView: ScaleProbe().testHostDisplayScale())
        window.contentView = host
        #expect(window.backingScaleFactor == requested)
        #expect(host.fittingSize.width == requested, "SwiftUI sees the forced display scale")
        print("Pacemark layout host backing scale: \(Int(requested))x")
    }

    private struct ScaleProbe: View {
        @Environment(\.displayScale) private var scale
        var body: some View { Color.clear.frame(width: scale, height: 1) }
    }

    @Test(arguments: [1.0, 2.0] as [CGFloat], [1, 2])
    func ledgerCardViewportStartsEightPointsFromTheShell(scale: CGFloat, columns: Int) async throws {
        let store = await multiSeven(layout: .ledger)
        store.setExpandAccountsHorizontally(columns == 2)
        let (hosted, fitting, _) = await host(store, shortfall: 0, displayScale: scale)
        defer { hosted.teardown() }
        let scrollView = try #require(hosted.scrollView)
        let viewport = try #require(hosted.viewportFrame)
        let width: CGFloat = columns == 2 ? 750 : 384
        let pixel = 1 / scale
        #expect(abs(fitting.width - width) <= pixel)
        #expect(!scrollView.hasVerticalScroller)
        #expect(abs(viewport.minX - 8) <= pixel, "Viewport \(viewport) in \(hosted.hosting.bounds)")
        #expect(abs(width - viewport.maxX - 8) <= pixel, "Viewport \(viewport) in \(hosted.hosting.bounds)")
        #expect(abs(viewport.minY - 8) <= pixel, "Viewport \(viewport) in \(hosted.hosting.bounds)")
    }

    @Test(arguments: AccountLayout.allCases)
    func theFooterStaysInAWindowShorterThanItsContent(layout: AccountLayout) async throws {
        let store = await multiSeven(layout: layout)
        let shortfall: CGFloat = 120
        let (hosted, fitting, fullViewport) = await host(store, shortfall: shortfall)
        defer { hosted.teardown() }

        let pixel = 1 / max(hosted.window.backingScaleFactor, 1)
        #expect(abs(hosted.window.frame.height - (fitting.height - shortfall)) <= pixel)
        let footer = try #require(hosted.footer.frames[.content])
        let bounds = hosted.hosting.bounds
        let bottomInset = layout == .ledger ? LedgerMetrics.footerClearance : PopoverCardMetrics.shellMargin
        let contentHeight = layout == .ledger ? LedgerMetrics.footerContentHeight : PopoverFooterActions.hitSize
        #expect(abs(bounds.maxY - footer.maxY - bottomInset) < 1)
        #expect(abs(footer.height - contentHeight) < 0.5)
        #expect(footer.minY >= bounds.minY)
        var previousTarget: CGRect?
        for action in [PopoverFooterPart.refresh, .settings, .quit] {
            let target = try #require(hosted.footer.frames[action])
            #expect(target.width >= 40)
            #expect(target.height >= 40)
            #expect(abs(target.midY - footer.midY) <= pixel)
            #expect(bounds.insetBy(dx: -0.5, dy: -0.5).contains(target))
            if let previousTarget {
                #expect(abs(target.minX - previousTarget.maxX - PDS.Space.xs) <= pixel)
            }
            previousTarget = target
        }
        let viewport = try #require(hosted.viewport)
        #expect(viewport > 0)
        if layout == .ledger {
            let plate = try #require(hosted.footer.frames[.settingsPlate])
            let viewportFrame = try #require(hosted.viewportFrame)
            #expect(abs(plate.minY - viewportFrame.maxY - LedgerMetrics.footerClearance) <= pixel)
            #expect(abs(plate.minY - viewportFrame.maxY - (bounds.maxY - plate.maxY)) <= pixel)
        }
        // The two viewport heights snap independently to the backing grid.
        #expect(abs(viewport - (fullViewport - shortfall)) <= max(pixel, 0.5) + 0.5)
    }

    /// The macOS 15 path, forced on: the fitter shrinks a too-tall window to the content and
    /// grows a too-short one back on the next open, its top edge kept.
    ///
    /// This proves the fitter's own wiring against a plain test window only. It says nothing
    /// about whether a real macOS 15 `MenuBarExtra` window accepts the frame and keeps it; that
    /// is a device check (BUGS.md).
    @Test func theForcedFitterResizesAPlainTestWindowWithItsTopKept() async throws {
        PopoverWindowHeightFitter.debugOverride = true
        defer { PopoverWindowHeightFitter.debugOverride = nil }
        let store = await singleClaude()
        // The content's own size, from a reference host with no fitter.
        let reference = await hostInWindow(store, fitsWindow: false)
        await reference.settle()
        let ideal = reference.hosting.fittingSize
        reference.teardown()
        #expect(ideal.height > 100)

        let hosted = await hostInWindow(store, fitsWindow: true)
        defer { hosted.teardown() }
        hosted.hosting.sizingOptions = []
        let top = hosted.window.frame.maxY
        await hosted.settle()
        // Shrink: 900pt down to the content, top kept.
        #expect(abs(hosted.window.frame.height - ideal.height) < 0.5)
        #expect(abs(hosted.window.frame.maxY - top) < 0.5)

        // A host that hands back a window 120pt short, then the popover opens again.
        hosted.resize(height: ideal.height - 120, width: ideal.width)
        hosted.hosting.removeFromSuperview()
        await hosted.settle(turns: 4)
        hosted.window.contentView?.addSubview(hosted.hosting)
        hosted.hosting.frame = hosted.window.contentView?.bounds ?? .zero
        await hosted.settle()
        #expect(abs(hosted.window.frame.height - ideal.height) < 0.5)
        #expect(abs(hosted.window.frame.maxY - top) < 0.5)
        let footer = try #require(hosted.footer.frames[.content])
        #expect(abs(hosted.hosting.bounds.maxY - footer.maxY - PopoverCardMetrics.shellMargin) < 1)
    }

    // MARK: Host chrome rounding (SQ2)

    /// Hosted as the window's content view, the way `MenuBarExtra` hosts it, the popover's
    /// window chrome (PC1) rounds only leaves that span the content. On macOS 15.7.7 the
    /// small text and controls are also direct leaves, and rounding them clipped their ink. On macOS 26 the leaves
    /// here are small `KeyViewProxy` views that draw nothing; before SQ2 they were rounded too,
    /// which is what this test catches on a 26 host.
    @Test(arguments: [false, true])
    func theHostChromeRoundsOnlyLeavesSpanningTheContent(multiAccount: Bool) async throws {
        let store = multiAccount ? await multiSeven() : await singleClaude()
        let hosting = NSHostingView(rootView: AnyView(
            PopoverView(store: store, onOpenSettings: { _ in }, fitsMenuBarWindowHeight: false)
                .testHostDisplayScale()
        ))
        let window = TestHostWindow(size: NSSize(width: 384, height: 600))
        window.contentView = hosting
        window.orderFrontRegardless()
        let hosted = Hosted(hosting: hosting, window: window, footer: FooterProbe())
        defer { hosted.teardown() }
        await hosted.settle()

        let bounds = hosting.bounds
        #expect(bounds.height > 100)
        let radius = PacemarkTuning().shellCornerRadius
        for leaf in hosting.subviews where leaf.subviews.isEmpty {
            guard !PopoverHostBackdrop.spansContent(leaf.frame, bounds: bounds, cornerRadius: radius),
                  let layer = leaf.layer else { continue }
            #expect(!(layer.masksToBounds && layer.cornerRadius == radius), "\(type(of: leaf)) \(leaf.frame)")
        }
    }

    private final class PanelResizeCounter: NSObject, NSWindowDelegate {
        private(set) var heights: [CGFloat] = []
        func windowDidResize(_ notification: Notification) {
            if let window = notification.object as? NSWindow { heights.append(window.frame.height) }
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func separateMeterPanelDefersResizeUntilAfterLayout(appearance: NSAppearance.Name) async throws {
        let store = await singleClaude(layout: .ledger)
        store.popoverSummarySlot1 = .off
        store.popoverSummarySlot2 = .off
        let available = CGRect(x: -20_000, y: -20_000, width: 1_500, height: 900)
        let anchor = CGRect(x: available.minX + 100, y: available.maxY, width: 35, height: 30)
        let counter = PanelResizeCounter()
        let panel = SeparateMeterPopoverPanel(anchor: anchor, availableFrame: available, rootView:
            PopoverView(store: store, onOpenSettings: { _ in }))
        defer { panel.close() }
        panel.delegate = counter
        let hosting = try #require(panel.contentView)
        panel.appearance = NSAppearance(named: appearance)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        try #require(NSScreen.screens.allSatisfy { !$0.frame.intersects(available) })
        panel.orderFrontRegardless()

        func hasHostMaterial(_ view: NSView) -> Bool {
            if view === hosting { return false }
            if view is NSVisualEffectView { return true }
            if #available(macOS 26.0, *), view is NSGlassEffectView { return true }
            return view.subviews.contains { hasHostMaterial($0) }
        }
        #expect(!hasHostMaterial(hosting.superview ?? hosting))

        func settle() async {
            for _ in 0..<24 {
                try? await Task.sleep(for: .milliseconds(5))
                hosting.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
            }
        }
        await settle()

        let before = panel.frame
        // At 1x, AppKit can report a zero-height frame before fitting the content.
        let openingHeights = counter.heights
        #expect(openingHeights.count <= 40, "\(openingHeights)")
        let oscillates = openingHeights.indices.dropFirst(2).contains { index in
            openingHeights[index] == openingHeights[index - 2] && openingHeights[index] != openingHeights[index - 1]
        }
        #expect(!oscillates, "\(openingHeights)")
        #expect(before.height > 0)
        #expect(before.maxY == anchor.minY)
        await settle()
        #expect(panel.frame == before)
        #expect(counter.heights == openingHeights)

        // AppKit can round each frame to either adjacent point. Derive the new height from
        // the host's fitting size so rounding the old frame doesn't compound the error.
        let expectedHeight = hosting.fittingSize.height + LedgerMetrics.summaryHeight + LedgerMetrics.summaryToCards
        let allowedHeights = expectedHeight.rounded(.down)...expectedHeight.rounded(.up)
        store.popoverSummarySlot1 = .tightest
        await settle()
        #expect(allowedHeights.contains(panel.frame.height),
                "Panel grew from \(before.height) to \(panel.frame.height)")
        #expect(panel.frame.origin.x == before.origin.x)
        #expect(panel.frame.maxY == anchor.minY)

        let grownCount = counter.heights.count
        let grownHeight = panel.frame.height
        #expect(Array(counter.heights.dropFirst(openingHeights.count)) == [grownHeight], "\(counter.heights)")
        store.popoverSummarySlot1 = .off
        await settle()
        #expect(abs(panel.frame.height - before.height) <= 1)
        #expect(panel.frame.origin.x == before.origin.x)
        #expect(panel.frame.maxY == anchor.minY)
        #expect(Array(counter.heights.dropFirst(grownCount)) == [panel.frame.height], "\(counter.heights)")
    }

    // MARK: Frame math (pure)

    @Test func separateMeterPanelFitsFractionalContentToWholePoints() {
        let available = CGRect(x: 0, y: 0, width: 1_500, height: 900)
        let anchor = CGRect(x: 300, y: 870, width: 35, height: 30)
        let fractional = SeparateMeterPopoverPanel.anchoredFrame(size: CGSize(width: 384.5, height: 169.5),
                                                                 anchor: anchor, availableFrame: available)
        let whole = SeparateMeterPopoverPanel.anchoredFrame(size: CGSize(width: 384, height: 169),
                                                            anchor: anchor, availableFrame: available)
        #expect(fractional == whole)
        #expect(fractional.maxY == anchor.minY)
    }

    @Test(arguments: [1, 2] as [CGFloat])
    func separateMeterPanelFitsFractionalScreenEdges(scale: CGFloat) {
        let pixel = 1 / scale
        let available = CGRect(x: 10 + pixel / 2, y: 20 + pixel / 2, width: 400, height: 300)
        let anchor = CGRect(x: 398 + pixel / 2, y: 300 + pixel / 2, width: 10, height: 19)
        let clamped = SeparateMeterPopoverPanel.anchoredFrame(size: CGSize(width: 149.75, height: 400),
                                                              anchor: anchor, availableFrame: available)
        #expect(clamped == CGRect(x: 261, y: 21, width: 149, height: 279))

        let innerAnchor = CGRect(x: 42 + pixel / 2, y: 270 + pixel / 2, width: 20, height: 19)
        let placed = SeparateMeterPopoverPanel.anchoredFrame(size: CGSize(width: 149.75, height: 80.75),
                                                             anchor: innerAnchor, availableFrame: available)
        #expect(placed == CGRect(x: 42, y: 190, width: 149, height: 80))
    }

    @Test func separateMeterPanelResizesBeneathTheSameAnchor() async {
        let available = CGRect(x: -19_999.75, y: -19_999.75, width: 1_500, height: 900)
        let anchor = CGRect(x: available.maxX - 100, y: available.maxY, width: 35, height: 30)
        let panel = SeparateMeterPopoverPanel(anchor: anchor, availableFrame: available,
                                             rootView: Color.clear.frame(width: 384, height: 320))
        defer { panel.close() }
        let right = available.maxX.rounded(.down)
        let top = anchor.minY.rounded(.down)
        let bottom = available.minY.rounded(.up)
        #expect(panel.frame == CGRect(x: right - 384, y: top - 320, width: 384, height: 320))

        // Drive the panel directly, without the hosting controller also requesting its preferred size.
        panel.contentViewController = nil
        panel.contentView = NSView()
        let before = panel.frame
        panel.setFrame(CGRect(origin: .zero, size: CGSize(width: 750, height: 400)), display: true)
        panel.setFrame(CGRect(origin: .zero, size: CGSize(width: 750, height: 1_200)), display: false)
        #expect(panel.frame == before)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(panel.frame == CGRect(x: right - 750, y: bottom, width: 750, height: top - bottom))
    }

    private let current = NSRect(x: 100, y: 400, width: 384, height: 300)

    @Test func aFittedFrameKeepsItsTopEdgeAndWidth() throws {
        let grown = try #require(PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 420))
        #expect(grown.maxY == current.maxY)
        #expect(grown.height == 420)
        #expect(grown.minX == current.minX && grown.width == current.width)
        let shrunk = try #require(PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 180))
        #expect(shrunk.maxY == current.maxY)
        #expect(shrunk.height == 180)
        #expect(shrunk.minY == 520)
    }

    @Test func aFrameWithinHalfAPointIsLeftAlone() {
        #expect(PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 300) == nil)
        #expect(PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 300.5) == nil)
        #expect(PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 299.6) == nil)
        #expect(PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 300.6) != nil)
        #expect(PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 0) == nil)
    }

    /// The window stops at the screen's visible bottom; the top-pinned popover scrolls the rest.
    @Test func aFittedFrameStopsAtTheVisibleBottom() throws {
        let limited = try #require(
            PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 900, bottomLimit: 50)
        )
        #expect(limited.maxY == current.maxY)
        #expect(limited.minY == 50)
        #expect(PopoverWindowHeightFitter.fittedFrame(current: current, targetHeight: 900, bottomLimit: 400) == nil)
    }

    /// A window that keeps 28pt above its hosting view (a title bar or top inset) needs those
    /// 28pt on top of the content, or every fit leaves the popover 28pt short.
    @Test func theTargetCountsWhatTheWindowKeepsOutsideTheHostingView() {
        #expect(PopoverWindowHeightFitter.windowHeight(forContent: 440, windowHeight: 300, hostHeight: 300) == 440)
        #expect(PopoverWindowHeightFitter.windowHeight(forContent: 440, windowHeight: 328, hostHeight: 300) == 468)
        #expect(PopoverWindowHeightFitter.windowHeight(
            forContent: 440, windowHeight: 300, hostHeight: 300, hostSafeArea: 28
        ) == 468)
        // A hosting view taller than its window adds nothing.
        #expect(PopoverWindowHeightFitter.windowHeight(forContent: 440, windowHeight: 300, hostHeight: 320) == 440)
    }

    /// Two displays, the second stacked below the menu-bar one. A popover hanging from the top
    /// display stops at that display's visible bottom even when most of it overlaps the lower one.
    @Test func theBottomLimitComesFromTheScreenHoldingTheTopEdge() {
        let top = (frame: NSRect(x: 0, y: 0, width: 1440, height: 900), visible: NSRect(x: 0, y: 70, width: 1440, height: 805))
        let below = (frame: NSRect(x: 0, y: -1080, width: 1920, height: 1080), visible: NSRect(x: 0, y: -1080, width: 1920, height: 1080))
        let window = NSRect(x: 600, y: -700, width: 384, height: 800)
        #expect(PopoverWindowHeightFitter.visibleFrame(under: window, screens: [below, top], fallback: below.visible) == top.visible)
        #expect(PopoverWindowHeightFitter.visibleBottom(under: window, screens: [below, top], fallback: below.visible) == 70)
        // A top edge on no screen falls back to the window's own screen.
        let lost = NSRect(x: 5000, y: 0, width: 384, height: 300)
        #expect(PopoverWindowHeightFitter.visibleBottom(under: lost, screens: [below, top], fallback: below.visible) == -1080)
        #expect(PopoverWindowHeightFitter.visibleBottom(under: lost, screens: [top], fallback: nil) == nil)
    }

    // MARK: Root layout sizing (pure)

    /// Only a real window shorter than the content changes the height the content is laid out
    /// at; every probe and a taller window still get the content's own height.
    @Test func theContentKeepsItsHeightExceptInAShorterWindow() {
        let ideal: CGFloat = 500
        #expect(PopoverTopPinnedLayout.visibleHeight(proposed: nil, ideal: ideal) == ideal)
        #expect(PopoverTopPinnedLayout.visibleHeight(proposed: 0, ideal: ideal) == ideal)
        #expect(PopoverTopPinnedLayout.visibleHeight(proposed: .infinity, ideal: ideal) == ideal)
        #expect(PopoverTopPinnedLayout.visibleHeight(proposed: 900, ideal: ideal) == ideal)
        #expect(PopoverTopPinnedLayout.visibleHeight(proposed: 380, ideal: ideal) == 380)
    }
}
