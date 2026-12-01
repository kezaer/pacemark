import AppKit
import Combine
import OSLog
import PacemarkCore
import SwiftUI
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif

struct MenuBarCalloutGeometry: Equatable {
    struct Meter: Equatable {
        let account: AccountKey?
        let windowID: String?
        let range: Range<CGFloat>
    }

    let width: CGFloat
    let meters: [Meter]

    init(width: CGFloat, meters: [MenuBarMeter], ranges: [Range<CGFloat>]) {
        self.width = width
        self.meters = zip(meters, ranges).map {
            Meter(account: $0.sourceAccountKey, windowID: $0.sourceWindowID, range: $1)
        }
    }

    func range(for target: NotificationContent.Target?) -> Range<CGFloat>? {
        guard let target else { return nil }
        return meters.first {
            $0.account == target.account && (target.windowID == nil || target.windowID == $0.windowID)
        }?.range
    }
}

struct MenuBarCalloutSelection: Equatable {
    let target: NotificationContent.Target
    var opacity: CGFloat = 1
}

struct MenuBarCalloutAnchor: Equatable {
    struct Item {
        let display: UInt32
        let screen: CGRect
        /// The native status-item region, excluding the notch.
        let span: CGRect
        let frame: CGRect
    }

    let display: UInt32
    let frame: CGRect
    let caretX: CGFloat
    let pointsToMeter: Bool

    // Preserve the gap below the status item before the caret.
    static let clearance: CGFloat = 6
    static let horizontalMargin = PDS.Space.s
    static let shadowDepth = PDS.Space.m

    // Transparent space lets the tip reach an edge meter and gives the shadow room below.
    var windowFrame: CGRect {
        let width = frame.width + 2 * Self.horizontalMargin
        return CGRect(x: frame.minX - Self.horizontalMargin, y: frame.minY - Self.shadowDepth,
                      width: width, height: frame.height + Self.shadowDepth)
    }

    static func resolve(
        items: [Item], preferredDisplay: UInt32?, artworkWidth: CGFloat, meter: Range<CGFloat>?, size: CGSize,
        fallbackAtLeadingEdge: Bool = false
    ) -> Self? {
        let visible = items.filter {
            !$0.frame.isEmpty && $0.span.insetBy(dx: -2, dy: -2).contains($0.frame)
                && $0.screen.contains($0.frame)
        }
        guard let item = visible.first(where: { $0.display == preferredDisplay }) ?? visible.first else { return nil }
        let artworkX = item.frame.midX - artworkWidth / 2
        let meter = meter.map { (artworkX + $0.lowerBound) ..< (artworkX + $0.upperBound) }.flatMap {
            $0.lowerBound >= item.frame.minX && $0.upperBound <= item.frame.maxX ? $0 : nil
        }
        let fallback = fallbackAtLeadingEdge ? max(item.frame.minX, artworkX) : item.frame.midX
        let tipX = meter.map { ($0.lowerBound + $0.upperBound) / 2 } ?? fallback
        let width = min(size.width, item.screen.width - 2 * horizontalMargin)
        let y = min(item.frame.minY, item.span.minY) - clearance - size.height
        guard width >= CalloutLayout.minimumWidth, y >= item.screen.minY + shadowDepth else { return nil }
        let x = min(item.screen.maxX - horizontalMargin - width,
                    max(item.screen.minX + horizontalMargin, tipX - width / 2))
        return Self(display: item.display, frame: CGRect(x: x, y: y, width: width, height: size.height),
                    caretX: tipX - x, pointsToMeter: meter != nil)
    }
}

/// A deterministic FIFO. The caller supplies monotonic time, including for pointer pauses.
struct MenuBarCalloutQueue {
    struct Entry {
        let content: NotificationContent
        var hiddenSince: TimeInterval?
    }

    private(set) var pending: [Entry] = []
    private(set) var active: Entry?
    private var remaining: TimeInterval = 8
    private var lastTick: TimeInterval?
    private var wasHovered = false
    private var nextPresentationAt: TimeInterval = 0

    /// Long enough to switch Spaces or reveal an auto-hidden bar, short enough to drop stale alerts.
    static let hold: TimeInterval = 30
    static let gap: TimeInterval = 0.28

    var next: NotificationContent? { active?.content ?? pending.first?.content }
    var contents: [NotificationContent] { [active?.content].compactMap { $0 } + pending.map(\.content) }

    mutating func enqueue(_ content: NotificationContent) {
        if active?.content.identifier == content.identifier { return }
        if let index = pending.firstIndex(where: { $0.content.identifier == content.identifier }) {
            pending[index] = Entry(content: content, hiddenSince: pending[index].hiddenSince)
        } else {
            pending.append(Entry(content: content))
        }
    }

    /// Returns the number of alerts whose visibility hold elapsed.
    mutating func update(at now: TimeInterval, visible: Bool, hovered: Bool) -> Int {
        if !visible {
            // Clear the tick so unavailable time never spends the reading budget.
            lastTick = nil
            if active != nil, active?.hiddenSince == nil { active?.hiddenSince = now }
            for index in pending.indices where pending[index].hiddenSince == nil { pending[index].hiddenSince = now }
        }
        let expired: (Entry) -> Bool = { entry in entry.hiddenSince.map { now - $0 >= Self.hold } ?? false }
        let before = contents.count
        pending.removeAll(where: expired)
        if let active, expired(active) { dismiss(at: now) }
        let dropped = before - contents.count
        guard visible else { return dropped }

        for index in pending.indices { pending[index].hiddenSince = nil }
        if active != nil {
            if let lastTick, !wasHovered { remaining -= now - lastTick }
            if remaining <= 0 { dismiss(at: now) }
        }
        if active == nil, !pending.isEmpty, now >= nextPresentationAt { active = pending.removeFirst() }
        active?.hiddenSince = nil
        lastTick = now
        wasHovered = hovered
        return dropped
    }

    mutating func dismiss(at now: TimeInterval) {
        if active != nil { nextPresentationAt = now + Self.gap }
        active = nil
        remaining = 8
        lastTick = nil
        wasHovered = false
    }

    mutating func remove(_ identifiers: Set<String>, at now: TimeInterval) {
        pending.removeAll { identifiers.contains($0.content.identifier) }
        if let active, identifiers.contains(active.content.identifier) { dismiss(at: now) }
    }
}

@MainActor
@Observable
final class MenuBarCalloutController: NotificationPosting {
    private(set) var meterSelection: MenuBarCalloutSelection?
    var artwork: MenuBarCalloutGeometry?
    private(set) var hovered = false
    private(set) var caretX: CGFloat = 0

    @ObservationIgnored private var queue = MenuBarCalloutQueue()
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var selectionFade: Task<Void, Never>?
    @ObservationIgnored private let timeOrigin = ContinuousClock().now
    @ObservationIgnored private var panel: CalloutPanel?
    @ObservationIgnored private var fadingPanel: CalloutPanel?
    @ObservationIgnored private var presented: String?
    @ObservationIgnored private var lastAnchor: MenuBarCalloutAnchor?
    @ObservationIgnored private var display: UInt32?
    @ObservationIgnored private var placement: (@MainActor () async -> [MenuBarCalloutAnchor.Item])?
    @ObservationIgnored private var resolveTarget: (NotificationContent.Target) -> NotificationContent.Target = { $0 }
    @ObservationIgnored private var openPopover: (UInt32) -> Void = { _ in }
    @ObservationIgnored private var mute: (PaceBannerPayload) -> Void = { _ in }
    @ObservationIgnored private var mayDeliver: () -> Bool = { true }
    @ObservationIgnored private var sessionObservers: [AnyCancellable] = []
    @ObservationIgnored private var screensaver = false
    @ObservationIgnored private var screenLocked = false
    @ObservationIgnored private var sessionInactive = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var fixtureAppearance: NSAppearance?
    @ObservationIgnored private var fixtureHovered = false

    private static let log = Logger(subsystem: "com.kezaer.pacemark", category: "AlertCallouts")

    func configure(
        placement: @escaping @MainActor () async -> [MenuBarCalloutAnchor.Item],
        resolveTarget: @escaping @MainActor (NotificationContent.Target) -> NotificationContent.Target,
        mayDeliver: @escaping @MainActor () -> Bool,
        openPopover: @escaping @MainActor (UInt32) -> Void,
        mute: @escaping @MainActor (PaceBannerPayload) -> Void
    ) {
        self.placement = placement
        self.resolveTarget = resolveTarget
        self.mayDeliver = mayDeliver
        self.openPopover = openPopover
        self.mute = mute
        observeSession()
    }

    func post(_ content: NotificationContent) async -> Bool {
        postBatch([content])
    }

    func postBatch(_ contents: [NotificationContent]) -> Bool {
        guard placement != nil, mayDeliver(), !contents.isEmpty else { return false }
        for content in contents { queue.enqueue(content) }
        start()
        return true
    }

    func deliveredBanners() async -> [DeliveredBanner] {
        // Pending alerts can be withdrawn by the same stale/muted sweep as visible alerts.
        queue.contents.map { DeliveredBanner(identifier: $0.identifier, payload: $0.payload) }
    }

    func remove(identifiers: [String]) async {
        queue.remove(Set(identifiers), at: now)
        if let presented, identifiers.contains(presented) { hide(animated: true) }
    }

    func clear() {
        queue = MenuBarCalloutQueue()
        hide()
        work?.cancel()
        work = nil
    }

    private func start() {
        guard work == nil else { return }
        work = Task { [weak self] in
            while !Task.isCancelled, let self, self.queue.next != nil {
                await self.update()
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard !Task.isCancelled else { return }
            self?.hide(animated: true)
            self?.work = nil
        }
    }

    private func update() async {
        guard mayDeliver() else { clear(); return }
        var items: [MenuBarCalloutAnchor.Item] = []
        if sessionAllowsCallouts() { items = await placement?() ?? [] }
        guard !Task.isCancelled else { return }
        guard mayDeliver() else { clear(); return }
        if !sessionAllowsCallouts() { items = [] }
        let mouse = NSEvent.mouseLocation
        let preferred = display ?? items.first(where: { $0.screen.contains(mouse) })?.display
        func anchor(for content: NotificationContent?, hovered: Bool) -> MenuBarCalloutAnchor? {
            guard let artwork, let content else { return nil }
            return .resolve(items: items, preferredDisplay: preferred, artworkWidth: artwork.width,
                            meter: artwork.range(for: content.target.map(resolveTarget)),
                            size: CalloutLayout.size(for: content, hovered: hovered),
                            fallbackAtLeadingEdge: !artwork.meters.isEmpty)
        }
        let pointerInside = fixtureHovered || (panel?.isVisible == true && lastAnchor?.frame.contains(mouse) == true)
        let proposed = anchor(for: queue.next, hovered: pointerInside)
        tick(visible: proposed != nil, hovered: pointerInside)
        guard let content = queue.active?.content else { hide(animated: proposed != nil); return }
        let showActions = fixtureHovered || (presented == content.identifier && pointerInside)
        guard let resolved = anchor(for: content, hovered: showActions) else { hide(); return }
        hovered = showActions
        caretX = resolved.caretX
        if presented != content.identifier {
            show(content, anchor: resolved)
        } else if lastAnchor != resolved {
            panel?.setFrame(resolved.windowFrame, display: true)
            lastAnchor = resolved
            display = resolved.display
        }
        let selection = resolved.pointsToMeter
            ? content.target.map { MenuBarCalloutSelection(target: resolveTarget($0)) } : nil
        if selection != meterSelection { meterSelection = selection }
    }

    private func hide(animated: Bool = false) {
        let closing = panel
        panel = nil
        presented = nil
        lastAnchor = nil
        display = nil
        hovered = false
        if animated, closing == nil { return }

        fadingPanel?.orderOut(nil)
        fadingPanel = nil
        selectionFade?.cancel()
        selectionFade = nil
        guard let closing, animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            closing?.orderOut(nil)
            meterSelection = nil
            return
        }
        fadingPanel = closing
        closing.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = PacemarkMotion.windowOutDuration
            context.timingFunction = PacemarkMotion.windowCurve
            closing.animator().alphaValue = 0
        } completionHandler: { [weak self, weak closing] in
            MainActor.assumeIsolated {
                closing?.orderOut(nil)
                if self?.fadingPanel === closing { self?.fadingPanel = nil }
            }
        }
        selectionFade = Task { [weak self] in
            for opacity in PacemarkMotion.calloutSelectionFadeOpacities {
                try? await Task.sleep(for: PacemarkMotion.calloutSelectionFadeStep)
                guard !Task.isCancelled else { return }
                self?.meterSelection?.opacity = opacity
            }
            self?.meterSelection = nil
            self?.selectionFade = nil
        }
    }

    private var now: TimeInterval {
        let elapsed = timeOrigin.duration(to: ContinuousClock().now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    private func tick(visible: Bool, hovered: Bool) {
        let dropped = queue.update(at: now, visible: visible, hovered: hovered)
        if dropped > 0 { Self.log.info("Dropped \(dropped) alerts after the menu bar visibility hold") }
    }

    private func suspend() {
        tick(visible: false, hovered: false)
        hide()
    }

    private func show(_ content: NotificationContent, anchor: MenuBarCalloutAnchor) {
        panel?.orderOut(nil)
        fadingPanel?.orderOut(nil)
        fadingPanel = nil
        selectionFade?.cancel()
        selectionFade = nil
        let newPanel = CalloutPanel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let view = CalloutView(content: content, controller: self,
                               onOpen: { [weak self] in self?.open() },
                               onMute: { [weak self] in self?.muteCurrent() },
                               onClose: { [weak self] in self?.dismiss() })
        newPanel.contentView = CalloutHostingView(rootView: view)
        newPanel.setFrame(anchor.windowFrame, display: true)
        if let fixtureAppearance {
            newPanel.title = "QA Callout"
            newPanel.appearance = fixtureAppearance
        }
        panel = newPanel
        presented = content.identifier
        lastAnchor = anchor
        display = anchor.display
        if reduceMotion {
            newPanel.orderFrontRegardless()
        } else {
            newPanel.alphaValue = 0
            // Slide from the bar by no more than the gap, without entering the menu bar.
            newPanel.setFrameOrigin(anchor.windowFrame.origin.applying(.init(translationX: 0, y: MenuBarCalloutAnchor.clearance)))
            newPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = PacemarkMotion.windowInDuration
                context.timingFunction = PacemarkMotion.windowCurve
                newPanel.animator().setFrameOrigin(anchor.windowFrame.origin)
                newPanel.animator().alphaValue = 1
            }
        }
        NSAccessibility.post(element: newPanel, notification: .announcementRequested, userInfo: [
            .announcement: "\(content.title). \(content.calloutDetail)",
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private func dismiss() {
        queue.dismiss(at: now)
        hide(animated: true)
    }

    private func open() {
        guard let display else { return }
        dismiss()
        openPopover(display)
    }

    private func muteCurrent() {
        guard let payload = queue.active?.content.payload else { return }
        dismiss()
        mute(payload)
    }

    private func sessionAllowsCallouts() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return !screensaver && !screenLocked && !sessionInactive && !sleeping
            && session?[kCGSessionOnConsoleKey as String] as? Bool == true
            && session?["CGSSessionScreenIsLocked"] as? Bool != true
            && !NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.ScreenSaver.Engine" }
    }

    private func observeSession() {
        guard sessionObservers.isEmpty else { return }
        let distributed = DistributedNotificationCenter.default()
        for (name, active) in [("com.apple.screensaver.didstart", true), ("com.apple.screensaver.didstop", false)] {
            sessionObservers.append(distributed.publisher(for: .init(name)).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.screensaver = active
                    if active { self?.suspend() }
                })
        }
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            sessionObservers.append(distributed.publisher(for: .init(name)).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.screenLocked = locked
                    if locked { self?.suspend() }
                })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, inactive) in [(NSWorkspace.sessionDidResignActiveNotification, true),
                                 (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            sessionObservers.append(workspace.publisher(for: name)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in
                    self?.sessionInactive = inactive
                    if inactive { self?.suspend() }
                })
        }
        for (name, asleep) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            sessionObservers.append(workspace.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.sleeping = asleep
                    if asleep { self?.suspend() }
                })
        }
    }

    func prepareFixture(appearance: NSAppearance?, hovered: Bool) {
        fixtureAppearance = appearance
        fixtureHovered = hovered
    }

    func fixtureIsVisible(on display: UInt32, pointsToMeter: Bool) -> Bool {
        self.display == display && lastAnchor?.pointsToMeter == pointsToMeter
            && panel?.isVisible == true && panel?.isKeyWindow == false
    }
}

private final class CalloutPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        // The status-level window draws the shadow from its caret path.
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .transient]
        setAccessibilityRole(.window)
        setAccessibilityLabel("Pacemark Alert")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class CalloutHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private enum CalloutLayout {
    // Preserve a small boundary around the two lines without giving each line its own row.
    static let verticalPadding: CGFloat = 10
    static let lineGap: CGFloat = 3
    static let maximumWidth: CGFloat = 300
    static let minimumWidth: CGFloat = 2 * (CalloutOutline.cornerRadius + CalloutOutline.caretHalfWidth)

    @MainActor private static let titleFont = NSFont.systemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold)
    @MainActor private static let detailFont = NSFont.systemFont(ofSize: PDS.Typography.calloutDetailSize)
    @MainActor private static let actionFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

    // SwiftUI's single-line labels use the corresponding system font metrics.
    @MainActor
    static func size(for content: NotificationContent, hovered: Bool) -> CGSize {
        func width(_ value: String, font: NSFont) -> CGFloat {
            ceil((value as NSString).size(withAttributes: [.font: font]).width)
        }
        func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }
        let closeWidth = hovered ? PDS.Space.m + PDS.Space.xs : 0
        let actionWidth = hovered && content.offersCalloutMute ? width(PaceBannerCategory.muteTitle, font: actionFont) + PDS.Space.xs : 0
        let bodyWidth = max(width(content.title, font: titleFont) + closeWidth,
                            width(content.calloutDetail, font: detailFont) + actionWidth)
        return CGSize(
            width: min(maximumWidth, max(minimumWidth, bodyWidth + 2 * PDS.Space.m)),
            height: lineHeight(titleFont) + lineHeight(detailFont) + lineGap + 2 * verticalPadding + CalloutOutline.caretHeight
        )
    }
}

private struct CalloutView: View {
    let content: NotificationContent
    let controller: MenuBarCalloutController
    let onOpen: () -> Void
    let onMute: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = CalloutOutline(caretX: controller.caretX)
        ZStack {
            // Keep only the shadow. The live material supplies the fill inside the shape.
            shape.fill(.black)
                .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.10), radius: 5, y: 2)
                .overlay { shape.fill(.black).blendMode(.destinationOut) }
                .compositingGroup()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            CalloutMaterial(shape: shape)
                .overlay {
                    // Match the quieter light NSPopover tint on top of the live material.
                    if scheme == .light { shape.fill(.black.opacity(0.05)) }
                    shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.18 : 0.15),
                                       lineWidth: 1 / displayScale)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: CalloutLayout.lineGap) {
                HStack(spacing: PDS.Space.xs) {
                    Text(content.title).font(PDS.Typography.rowTitle).lineLimit(1)
                    if controller.hovered {
                        Spacer(minLength: 0)
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(PDS.Typography.secondary)
                                .frame(width: PDS.Space.m)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close Alert")
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: PDS.Space.xs) {
                    Text(content.calloutDetail)
                        .font(PDS.Typography.calloutDetail)
                        .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                        .lineLimit(1)
                    if controller.hovered && content.offersCalloutMute {
                        Button(PaceBannerCategory.muteTitle, action: onMute)
                            .buttonStyle(.link)
                            .font(PDS.Typography.secondary)
                            .foregroundStyle(PDS.Ink.link(scheme))
                            .fixedSize()
                    }
                }
            }
            .padding(.horizontal, PDS.Space.m + MenuBarCalloutAnchor.horizontalMargin)
            .padding(.vertical, CalloutLayout.verticalPadding)
            .padding(.top, CalloutOutline.caretHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(shape)
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Pacemark Alert")
            .accessibilityIdentifier("callout.content")
            .accessibilityAction(named: "Open Pacemark", onOpen)
            .accessibilityAction(named: "Close Alert", onClose)
            .modifier(CalloutMuteAccessibility(enabled: content.offersCalloutMute, action: onMute))
        }
    }
}

private struct CalloutMuteAccessibility: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: Text(PaceBannerCategory.muteTitle), action)
        } else {
            content
        }
    }
}

private struct CalloutMaterial: NSViewRepresentable {
    let shape: CalloutOutline

    func makeNSView(context: Context) -> CalloutEffectView {
        let view = CalloutEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: CalloutEffectView, context: Context) {
        view.shape = shape
    }
}

private final class CalloutEffectView: NSVisualEffectView {
    var shape = CalloutOutline(caretX: 0) {
        didSet { if shape != oldValue { needsLayout = true } }
    }
    private var maskSize = CGSize.zero
    private var maskShape: CalloutOutline?

    override func layout() {
        super.layout()
        let size = bounds.size
        guard size.width > 0, size.height > 0, size != maskSize || shape != maskShape else { return }
        maskSize = size
        maskShape = shape
        let path = shape.path(in: CGRect(origin: .zero, size: size)).cgPath
        // Keep the live backdrop material in the same silhouette as the caret and border.
        maskImage = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(path)
            context.fillPath()
            return true
        }
    }
}

private struct CalloutOutline: InsettableShape, Equatable {
    // Match the rounded, continuous profile of the AppKit popover on the QA display.
    static let cornerRadius: CGFloat = 18
    static let caretHeight: CGFloat = 9
    static let caretHalfWidth: CGFloat = 14
    var caretX: CGFloat
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let gutter = MenuBarCalloutAnchor.horizontalMargin
        var bounds = rect.insetBy(dx: gutter + insetAmount, dy: insetAmount)
        bounds.size.height -= MenuBarCalloutAnchor.shadowDepth
        let r = Self.cornerRadius
        let top = rect.minY + Self.caretHeight + insetAmount
        let tip = rect.minX + gutter + caretX
        // At an edge the base clears the corner while the tip remains over the exact target.
        let w = Self.caretHalfWidth
        let base = min(bounds.maxX - r - w, max(bounds.minX + r + w, tip))
        let crest = bounds.minY
        return Path { path in
            path.move(to: CGPoint(x: bounds.minX + r, y: top))
            path.addLine(to: CGPoint(x: base - w, y: top))
            path.addCurve(to: CGPoint(x: tip, y: crest),
                          control1: CGPoint(x: base - w / 2, y: top),
                          control2: CGPoint(x: tip - w / 4, y: crest))
            path.addCurve(to: CGPoint(x: base + w, y: top),
                          control1: CGPoint(x: tip + w / 4, y: crest),
                          control2: CGPoint(x: base + w / 2, y: top))
            path.addArc(tangent1End: CGPoint(x: bounds.maxX, y: top),
                        tangent2End: CGPoint(x: bounds.maxX, y: bounds.maxY), radius: r)
            path.addArc(tangent1End: CGPoint(x: bounds.maxX, y: bounds.maxY),
                        tangent2End: CGPoint(x: bounds.minX, y: bounds.maxY), radius: r)
            path.addArc(tangent1End: CGPoint(x: bounds.minX, y: bounds.maxY),
                        tangent2End: CGPoint(x: bounds.minX, y: top), radius: r)
            path.addArc(tangent1End: CGPoint(x: bounds.minX, y: top),
                        tangent2End: CGPoint(x: bounds.minX + r, y: top), radius: r)
            path.closeSubpath()
        }
    }

    func inset(by amount: CGFloat) -> Self {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}
