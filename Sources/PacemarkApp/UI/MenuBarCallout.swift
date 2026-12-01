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

    // Match a small status-bar gap and keep the panel off the edges of the display.
    static let clearance: CGFloat = 6
    // Leaves enough room for the caret base beside the rounded corners.
    static let caretInset: CGFloat = 16

    static func resolve(
        items: [Item], preferredDisplay: UInt32?, artworkWidth: CGFloat, meter: Range<CGFloat>?, size: CGSize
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
        let tipX = meter.map { ($0.lowerBound + $0.upperBound) / 2 } ?? item.frame.midX
        let width = min(size.width, item.screen.width - 2 * clearance)
        let y = min(item.frame.minY, item.span.minY) - clearance - size.height
        guard width >= 2 * caretInset, y >= item.screen.minY else { return nil }
        let x = min(item.screen.maxX - clearance - width, max(item.screen.minX + clearance, tipX - width / 2))
        return Self(display: item.display, frame: CGRect(x: x, y: y, width: width, height: size.height),
                    caretX: min(width - caretInset, max(caretInset, tipX - x)), pointsToMeter: meter != nil)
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

    /// Long enough to switch Spaces or reveal an auto-hidden bar, short enough to drop stale alerts.
    static let hold: TimeInterval = 30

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
        if let active, expired(active) { dismiss() }
        let dropped = before - contents.count
        guard visible else { return dropped }

        for index in pending.indices { pending[index].hiddenSince = nil }
        if active != nil {
            if let lastTick, !wasHovered { remaining -= now - lastTick }
            if remaining <= 0 { dismiss() }
        }
        if active == nil, !pending.isEmpty { active = pending.removeFirst() }
        active?.hiddenSince = nil
        lastTick = now
        wasHovered = hovered
        return dropped
    }

    mutating func dismiss() {
        active = nil
        remaining = 8
        lastTick = nil
        wasHovered = false
    }

    mutating func remove(_ identifiers: Set<String>) {
        pending.removeAll { identifiers.contains($0.content.identifier) }
        if let active, identifiers.contains(active.content.identifier) { dismiss() }
    }
}

@MainActor
@Observable
final class MenuBarCalloutController: NotificationPosting {
    private(set) var highlightedTarget: NotificationContent.Target?
    var artwork: MenuBarCalloutGeometry?
    private(set) var hovered = false
    private(set) var caretX: CGFloat = 0

    @ObservationIgnored private var queue = MenuBarCalloutQueue()
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let timeOrigin = ContinuousClock().now
    @ObservationIgnored private var panel: CalloutPanel?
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
    // Fit a title and a detail in two rows while keeping the meter visible above them.
    private static let size = CGSize(width: 300, height: 60)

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
        guard placement != nil, mayDeliver() else { return false }
        queue.enqueue(content)
        start()
        return true
    }

    func deliveredBanners() async -> [DeliveredBanner] {
        // Pending alerts can be withdrawn by the same stale/muted sweep as visible alerts.
        queue.contents.map { DeliveredBanner(identifier: $0.identifier, payload: $0.payload) }
    }

    func remove(identifiers: [String]) async {
        queue.remove(Set(identifiers))
        if let presented, identifiers.contains(presented) { hide() }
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
            self?.hide()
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
        func anchor(for content: NotificationContent?) -> MenuBarCalloutAnchor? {
            let target = content?.target.map(resolveTarget)
            guard let artwork else { return nil }
            return .resolve(items: items, preferredDisplay: preferred, artworkWidth: artwork.width,
                            meter: artwork.range(for: target), size: Self.size)
        }
        let proposed = anchor(for: queue.next)
        let pointerInside = fixtureHovered || (panel?.isVisible == true && panel?.frame.contains(mouse) == true)
        tick(visible: proposed != nil, hovered: pointerInside)
        guard let content = queue.active?.content, let resolved = anchor(for: content) else { hide(); return }
        hovered = fixtureHovered || (presented == content.identifier && pointerInside)
        highlightedTarget = resolved.pointsToMeter ? content.target.map(resolveTarget) : nil
        caretX = resolved.caretX
        if presented != content.identifier {
            show(content, anchor: resolved)
        } else if lastAnchor != resolved {
            if let panel { panel.setFrame(resolved.frame, display: true) }
            lastAnchor = resolved
            display = resolved.display
        }
    }

    private func hide() {
        panel?.orderOut(nil)
        panel = nil
        highlightedTarget = nil
        presented = nil
        lastAnchor = nil
        display = nil
        hovered = false
    }

    private func tick(visible: Bool, hovered: Bool) {
        let elapsed = timeOrigin.duration(to: ContinuousClock().now).components
        let now = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let dropped = queue.update(at: now, visible: visible, hovered: hovered)
        if dropped > 0 { Self.log.info("Dropped \(dropped) alerts after the menu bar visibility hold") }
    }

    private func suspend() {
        tick(visible: false, hovered: false)
        hide()
    }

    private func show(_ content: NotificationContent, anchor: MenuBarCalloutAnchor) {
        panel?.orderOut(nil)
        let newPanel = CalloutPanel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let view = CalloutView(content: content, controller: self,
                               onOpen: { [weak self] in self?.open() },
                               onMute: { [weak self] in self?.muteCurrent() },
                               onClose: { [weak self] in self?.dismiss() })
        newPanel.contentView = CalloutHostingView(rootView: view)
        newPanel.setFrame(anchor.frame, display: true)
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
            newPanel.setFrameOrigin(anchor.frame.origin.applying(.init(translationX: 0, y: MenuBarCalloutAnchor.clearance)))
            newPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = PacemarkMotion.windowInDuration
                context.timingFunction = PacemarkMotion.windowCurve
                newPanel.animator().setFrameOrigin(anchor.frame.origin)
                newPanel.animator().alphaValue = 1
            }
        }
        NSAccessibility.post(element: newPanel, notification: .announcementRequested, userInfo: [
            .announcement: "\(content.title). \(content.calloutDetail)",
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private func dismiss() {
        queue.dismiss()
        hide()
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
        hasShadow = true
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

private struct CalloutView: View {
    let content: NotificationContent
    let controller: MenuBarCalloutController
    let onOpen: () -> Void
    let onMute: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = CalloutOutline(caretX: controller.caretX)
        ZStack {
            CalloutMaterial()
                .clipShape(shape)
                .overlay { shape.strokeBorder(PDS.Ink.separator, lineWidth: 0.5) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                HStack(spacing: PDS.Space.xs) {
                    Text(content.title).font(PDS.Typography.rowTitle).lineLimit(1)
                    Spacer(minLength: PDS.Space.xs)
                    Button(action: onClose) { Image(systemName: "xmark").font(PDS.Typography.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close Alert")
                        .opacity(controller.hovered ? 1 : 0)
                        .allowsHitTesting(controller.hovered)
                        .accessibilityHidden(!controller.hovered)
                }
                HStack(spacing: PDS.Space.xs) {
                    Text(content.calloutDetail)
                        .font(PDS.Typography.secondary)
                        .foregroundStyle(ProviderStyle.secondaryText(scheme: scheme))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if controller.hovered && content.offersCalloutMute {
                        Button(PaceBannerCategory.muteTitle, action: onMute)
                            .buttonStyle(CalloutActionStyle())
                            .fixedSize()
                    }
                }
                .frame(minHeight: PDS.Metrics.control)
            }
            .padding(.horizontal, PDS.Space.s)
            .padding(.top, CalloutOutline.caretHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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

private struct CalloutActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(PDS.Typography.secondary)
            .foregroundStyle(PDS.Ink.link(scheme))
            .padding(PDS.Space.xs)
            .background(
                configuration.isPressed ? PDS.Ink.separator : PDS.Ink.cardFill,
                in: RoundedRectangle(cornerRadius: PDS.Radius.control)
            )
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
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct CalloutOutline: InsettableShape {
    // A short caret reads as part of the material and leaves the meter itself unobscured.
    static let caretHeight: CGFloat = 6
    var caretX: CGFloat
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let r = PDS.Radius.chip
        let top = rect.minY + Self.caretHeight + insetAmount
        let tip = min(bounds.maxX - r - Self.caretHeight, max(bounds.minX + r + Self.caretHeight, caretX))
        return Path { path in
            path.move(to: CGPoint(x: bounds.minX + r, y: top))
            path.addLine(to: CGPoint(x: tip - Self.caretHeight, y: top))
            path.addLine(to: CGPoint(x: tip, y: bounds.minY))
            path.addLine(to: CGPoint(x: tip + Self.caretHeight, y: top))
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
