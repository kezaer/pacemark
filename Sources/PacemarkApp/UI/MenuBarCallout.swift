import AppKit
import Combine
import OSLog
import PacemarkCore
import SwiftUI
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif

let menuBarCalloutLog = Logger(subsystem: "com.kezaer.pacemark", category: "callout")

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

    func exampleTarget(matching target: NotificationContent.Target?) -> NotificationContent.Target? {
        guard let target else { return nil }
        let matching = meters.filter { $0.account != nil && (target.windowID == nil || $0.windowID == target.windowID) }
        let sameProvider = matching.first { $0.account?.providerID == target.account.providerID }
        // Pace and reminder examples can point to any provider with the named limit.
        let meter = sameProvider ?? (target.windowID == nil ? nil : matching.first)
        guard let meter, let account = meter.account else { return nil }
        return .init(account: account, windowID: meter.windowID)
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
        var menuBarConfirmed = true
        var artwork: MenuBarCalloutGeometry?
    }

    let display: UInt32
    let frame: CGRect
    let caretX: CGFloat
    let itemFrame: CGRect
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
        fallbackSize: CGSize? = nil,
        fallbackAtLeadingEdge: Bool = false
    ) -> Self? {
        let visible = items.filter {
            !$0.frame.isEmpty && $0.span.insetBy(dx: -2, dy: -2).contains($0.frame)
                && $0.screen.insetBy(dx: -2, dy: -2).contains($0.frame)
        }
        let confirmed = visible.filter(\.menuBarConfirmed)
        let candidates = confirmed.isEmpty ? visible : confirmed
        guard let item = candidates.first(where: { $0.display == preferredDisplay }) ?? candidates.first else {
            menuBarCalloutLog.debug("Anchor unavailable: items=\(items.count, privacy: .public), within screen and span=0")
            return nil
        }
        let artworkX = item.frame.midX - artworkWidth / 2
        let meter = meter.map { (artworkX + $0.lowerBound) ..< (artworkX + $0.upperBound) }.flatMap {
            $0.lowerBound >= item.frame.minX && $0.upperBound <= item.frame.maxX ? $0 : nil
        }
        let size = meter == nil ? fallbackSize ?? size : size
        let fallback = fallbackAtLeadingEdge ? max(item.frame.minX, artworkX) : item.frame.midX
        let targetX = meter.map { ($0.lowerBound + $0.upperBound) / 2 } ?? fallback
        let tipX = min(item.screen.maxX, max(item.screen.minX, targetX))
        let width = min(size.width, item.screen.width - 2 * horizontalMargin)
        let y = min(item.frame.minY, item.span.minY) - clearance - size.height
        guard width >= CalloutLayout.minimumWidth, y >= item.screen.minY + shadowDepth else {
            menuBarCalloutLog.debug("Anchor unavailable: fits width=\(width >= CalloutLayout.minimumWidth, privacy: .public), fits height=\(y >= item.screen.minY + shadowDepth, privacy: .public)")
            return nil
        }
        let x = min(item.screen.maxX - horizontalMargin - width,
                    max(item.screen.minX + horizontalMargin, tipX - width / 2))
        return Self(display: item.display, frame: CGRect(x: x, y: y, width: width, height: size.height),
                    caretX: tipX - x, itemFrame: item.frame, pointsToMeter: meter != nil)
    }

    static func resolveSeparateItem(
        items: [Item], preferredDisplay: UInt32?, target: NotificationContent.Target?, size: CGSize,
        fallbackSize: CGSize? = nil
    ) -> Self? {
        let matches = items.filter { $0.artwork?.range(for: target) != nil }
        let candidates = matches.isEmpty ? items : matches
        guard let item = candidates.first(where: { $0.display == preferredDisplay }) ?? candidates.first,
              let artwork = item.artwork else { return nil }
        return resolve(items: [item], preferredDisplay: preferredDisplay, artworkWidth: artwork.width,
                       meter: artwork.range(for: target), size: size, fallbackSize: fallbackSize)
    }
}

/// A deterministic FIFO. The caller supplies monotonic time, including for pointer pauses.
struct MenuBarCalloutQueue {
    struct Entry {
        let content: NotificationContent
        let accountName: String?
        var hasPresented = false
    }

    private(set) var pending: [Entry] = []
    private(set) var active: Entry?
    private let readingTime: TimeInterval
    private var remaining: TimeInterval
    private var lastTick: TimeInterval?
    private var wasHovered = false
    private var nextPresentationAt: TimeInterval = 0

    static let gap: TimeInterval = 0.28

    init(readingTime: TimeInterval = 8) {
        self.readingTime = readingTime
        remaining = readingTime
    }

    var nextEntry: Entry? { active ?? pending.first }
    var next: NotificationContent? { nextEntry?.content }
    var contents: [NotificationContent] { [active?.content].compactMap { $0 } + pending.map(\.content) }

    mutating func enqueue(_ content: NotificationContent, accountName: String? = nil) {
        if active?.content.identifier == content.identifier { return }
        let entry = Entry(content: content, accountName: accountName)
        if let index = pending.firstIndex(where: { $0.content.identifier == content.identifier }) {
            pending[index] = entry
        } else {
            pending.append(entry)
        }
    }

    mutating func update(at now: TimeInterval, visible: Bool, hovered: Bool, panelOnScreen: Bool = true) {
        guard visible else {
            // Hidden time never spends the reading budget or expires a notice.
            lastTick = nil
            return
        }
        if active != nil, panelOnScreen {
            if let lastTick, !wasHovered, !hovered { remaining -= now - lastTick }
            if remaining <= 0 { dismiss(at: now) }
        }
        if active == nil, !pending.isEmpty, now >= nextPresentationAt { active = pending.removeFirst() }
        recordReadingSample(at: now, panelOnScreen: panelOnScreen, hovered: hovered)
    }

    mutating func recordReadingSample(at now: TimeInterval, panelOnScreen: Bool, hovered: Bool) {
        lastTick = panelOnScreen ? now : nil
        wasHovered = hovered
    }

    mutating func expire(at date: Date, uptime: TimeInterval) {
        let expired: (Entry) -> Bool = { entry in
            entry.content.calloutExpiresAt.map { !(date < $0) } ?? false
        }
        pending.removeAll(where: expired)
        if let active, expired(active) { dismiss(at: uptime) }
    }

    mutating func markPresented(_ identifier: String) -> Bool {
        guard active?.content.identifier == identifier, active?.hasPresented == false else { return false }
        active?.hasPresented = true
        return true
    }

    mutating func dismiss(at now: TimeInterval) {
        if active != nil { nextPresentationAt = now + Self.gap }
        active = nil
        remaining = readingTime
        lastTick = nil
        wasHovered = false
    }

    mutating func remove(_ identifiers: Set<String>, at now: TimeInterval) {
        pending.removeAll { identifiers.contains($0.content.identifier) }
        if let active, identifiers.contains(active.content.identifier) { dismiss(at: now) }
    }
}

enum MenuBarCalloutExample {
    case pace(PaceCoachMoment, kind: WindowKind = .weekly, limited: Bool = false, runOut: TimeInterval? = nil)
    case unusedReset, bankedReset, signOut
    case resetOutcome(NotificationContent.ResetOutcome)

    static let weeklyFast: Self = .pace(.usingVeryFast, runOut: TimeInterval(46 * 3_600))

    static var all: [Self] {
        let pace = PaceCoachMoment.shipped.flatMap { moment -> [Self] in
            switch moment {
            case .usingVeryFast:
                let runOut = TimeInterval(2 * 3_600 + 10 * 60)
                return [.weeklyFast, .pace(moment, kind: .fiveHour, runOut: runOut)]
            case .outOfQuotaEarly:
                return [.pace(moment, limited: true), .pace(moment)]
            default:
                return [.pace(moment)]
            }
        }
        let resetOutcomes = NotificationContent.ResetOutcome.allCases.map(Self.resetOutcome)
        return pace + [.unusedReset, .bankedReset, .signOut] + resetOutcomes
    }

    var content: NotificationContent {
        let claude = AccountKey(providerID: .claude, accountID: .primary)
        let codex = AccountKey(providerID: .codex, accountID: .primary)

        func example(_ id: String, _ text: String, account: AccountKey, kind: WindowKind? = nil,
                     moment: PaceCoachMoment? = nil) -> NotificationContent {
            .init(identifier: "example.\(id)", threadIdentifier: "examples", title: text, body: "",
                  target: .init(account: account, windowID: kind?.persistentID), calloutPaceMoment: moment)
        }

        switch self {
        case let .pace(moment, kind, limited, runOut):
            let reading = moment == .usingVerySlowly
                ? PaceCoachContent.sampleMember(moment, kind: kind, now: Date(timeIntervalSince1970: 0)).reading
                : nil
            let text = PaceCoachContent.calloutText(for: moment, kind: kind, isLimited: limited,
                                                   projectedTime: runOut, reading: reading)
            return example("\(moment.rawValue).\(kind.persistentID)\(limited ? ".limited" : "")",
                           text, account: claude, kind: kind, moment: moment)
        case .unusedReset:
            return example("unusedReset", NotificationContent.unusedResetText(percent: 50, kind: .weekly),
                           account: claude, kind: .weekly)
        case .bankedReset:
            return example("bankedReset", NotificationContent.bankedResetText(count: 2), account: codex)
        case .signOut:
            return example("signOut", SignOutCallout.calloutText, account: claude)
        case let .resetOutcome(outcome):
            return example(outcome.rawValue, outcome.text, account: codex)
        }
    }
}

@MainActor
@Observable
final class MenuBarCalloutController: NotificationPosting {
    struct Environment {
        var uptime: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var date: @MainActor () -> Date = { Date() }
        var sessionAllowsCallouts: @MainActor () -> Bool = { MenuBarCalloutController.sessionAllowsCallouts() }
        var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        var orderPanel: @MainActor (CalloutPanel) -> Void = { $0.orderFrontRegardless() }
        var panelIsOnScreen: @MainActor (CalloutPanel) -> Bool = { $0.isOnScreen }
        var announce: @MainActor (String) -> Void = { message in
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
                .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
        var automaticUpdates = true
    }

    private(set) var meterSelection: MenuBarCalloutSelection?
    private(set) var isShowingExamples = false
    var artwork: MenuBarCalloutGeometry?
    private(set) var caretX: CGFloat = 0

    @ObservationIgnored private var queue = MenuBarCalloutQueue()
    @ObservationIgnored private var examples = MenuBarCalloutQueue(readingTime: 3)
    @ObservationIgnored private var loopExamples = false
    @ObservationIgnored private var exampleRevision = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var selectionFade: Task<Void, Never>?
    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private var panel: CalloutPanel?
    @ObservationIgnored private var fadingPanel: CalloutPanel?
    @ObservationIgnored private var presented: String?
    @ObservationIgnored private var lastAnchor: MenuBarCalloutAnchor?
    @ObservationIgnored private var display: UInt32?
    @ObservationIgnored private var placement: (@MainActor () async -> [MenuBarCalloutAnchor.Item])?
    @ObservationIgnored private var resolveTarget: (NotificationContent.Target) -> NotificationContent.Target = { $0 }
    @ObservationIgnored private var resolveAccountName: (NotificationContent.Target) -> String? = { _ in nil }
    @ObservationIgnored private var mayDeliver: () -> Bool = { true }
    @ObservationIgnored private var sessionObservers: [AnyCancellable] = []
    @ObservationIgnored private var fixtureAppearance: NSAppearance?

    init(environment: Environment = .init()) {
        self.environment = environment
    }

    func configure(
        placement: @escaping @MainActor () async -> [MenuBarCalloutAnchor.Item],
        resolveTarget: @escaping @MainActor (NotificationContent.Target) -> NotificationContent.Target,
        resolveAccountName: @escaping @MainActor (NotificationContent.Target) -> String? = { _ in nil },
        mayDeliver: @escaping @MainActor () -> Bool
    ) {
        self.placement = placement
        self.resolveTarget = resolveTarget
        self.resolveAccountName = resolveAccountName
        self.mayDeliver = mayDeliver
        observeSession()
    }

    func post(_ content: NotificationContent) async -> Bool {
        postBatch([content])
    }

    func postPace(_ batch: NotificationContent, individual: [NotificationContent]) async -> Bool {
        postBatch(individual)
    }

    func postBatch(_ contents: [NotificationContent]) -> Bool {
        let enabled = mayDeliver()
        let configured = placement != nil
        menuBarCalloutLog.info("Live post: configured=\(configured, privacy: .public), enabled=\(enabled, privacy: .public), count=\(contents.count, privacy: .public)")
        guard configured, enabled, !contents.isEmpty else { return false }
        for content in contents { queue.enqueue(content, accountName: accountName(for: content)) }
        start()
        return true
    }

    func queuedCallouts() async -> [QueuedCallout] {
        // Pending alerts can be withdrawn by the same stale/muted sweep as visible alerts.
        queue.contents.map { QueuedCallout(identifier: $0.identifier, payload: $0.payload, calloutMoment: $0.calloutPaceMoment) }
    }

    func remove(identifiers: [String]) async {
        queue.remove(Set(identifiers), at: environment.uptime())
        if let presented, identifiers.contains(presented) { hide(animated: true) }
    }

    func clear() {
        queue = MenuBarCalloutQueue()
        resetExamples()
        hide()
        work?.cancel()
        work = nil
    }

    func suspendLivePresentation() {
        if !isShowingExamples { suspendPresentation() }
    }

    func startExamples(loop: Bool = false) {
        menuBarCalloutLog.info("Start examples: configured=\(self.placement != nil, privacy: .public), already playing=\(self.isShowingExamples, privacy: .public), live enabled=\(self.mayDeliver(), privacy: .public), app active=\(NSApp?.isActive == true, privacy: .public)")
        guard placement != nil, !isShowingExamples else { return }
        queue.update(at: environment.uptime(), visible: false, hovered: false)
        hide()
        loopExamples = loop
        enqueueExamples()
        isShowingExamples = true
        exampleRevision += 1
        start()
    }

    func stopExamples() {
        guard isShowingExamples else { return }
        resetExamples()
        hide()
    }

    private func resetExamples() {
        examples = MenuBarCalloutQueue(readingTime: 3)
        isShowingExamples = false
        exampleRevision += 1
    }

    private func enqueueExamples() {
        for example in MenuBarCalloutExample.all {
            let content = example.content
            examples.enqueue(content, accountName: accountName(for: content))
        }
    }

    private func completeExamplesIfNeeded() {
        guard examples.next == nil else { return }
        if loopExamples { enqueueExamples() }
        else { resetExamples() }
    }

    private var nextEntry: MenuBarCalloutQueue.Entry? { isShowingExamples ? examples.nextEntry : queue.nextEntry }

    private func accountName(for content: NotificationContent) -> String? {
        guard let target = content.target.map(resolveTarget) else { return nil }
        if let name = resolveAccountName(target), !name.isEmpty { return name }
        guard target.account.accountID == .primary else { return "Account" }
        return ProviderAccount.builtIn(for: target.account.providerID).compactAccountName
    }

    private func start() {
        guard environment.automaticUpdates, work == nil else { return }
        work = Task { [weak self] in
            while !Task.isCancelled, self?.nextEntry != nil {
                await self?.update()
                let delay: Duration = self?.presented == nil ? .milliseconds(500) : .milliseconds(200)
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            self?.hide(animated: true)
            self?.work = nil
        }
    }

    func update() async {
        guard nextEntry != nil else { return }
        let revision = exampleRevision
        var items: [MenuBarCalloutAnchor.Item] = []
        if presentationAllowed() { items = await placement?() ?? [] }
        // A playback action may have changed which queue or example owns this placement.
        guard !Task.isCancelled, exampleRevision == revision else {
            menuBarCalloutLog.debug("Discarded placement after cancellation or example change")
            return
        }
        // A close or withdrawal during placement may already be fading the old panel.
        guard nextEntry != nil else { return }
        if !items.isEmpty, !presentationAllowed() { items = [] }
        let mouse = NSEvent.mouseLocation
        let preferred = display ?? items.first(where: { $0.screen.contains(mouse) })?.display
        func target(for content: NotificationContent) -> NotificationContent.Target? {
            if isShowingExamples {
                return items.lazy.compactMap { $0.artwork?.exampleTarget(matching: content.target) }.first
                    ?? artwork?.exampleTarget(matching: content.target)
            }
            return content.target.map(resolveTarget)
        }
        func anchor(for entry: MenuBarCalloutQueue.Entry?) -> MenuBarCalloutAnchor? {
            guard let entry else { return nil }
            let content = entry.content
            let target = target(for: content)
            let fallback = MenuBarCalloutCopy(content: content, accountName: entry.accountName)
            let size = CalloutLayout.size(for: content.calloutText)
            let fallbackSize = CalloutLayout.size(for: fallback.text)
            if items.contains(where: { $0.artwork != nil }) {
                return .resolveSeparateItem(items: items, preferredDisplay: preferred, target: target,
                                            size: size, fallbackSize: fallbackSize)
            }
            guard let artwork else {
                menuBarCalloutLog.debug("Anchor unavailable: artwork is missing")
                return nil
            }
            return .resolve(items: items, preferredDisplay: preferred, artworkWidth: artwork.width,
                            meter: artwork.range(for: target), size: size, fallbackSize: fallbackSize,
                            fallbackAtLeadingEdge: !isShowingExamples && !artwork.meters.isEmpty)
        }
        let panelOnScreen = panel.map(environment.panelIsOnScreen) == true
        let pointerInside = panelOnScreen && lastAnchor?.frame.contains(mouse) == true
        let visible = anchor(for: nextEntry) != nil
        let uptime = environment.uptime()
        let entry: MenuBarCalloutQueue.Entry?
        if isShowingExamples {
            examples.update(at: uptime, visible: visible, hovered: false, panelOnScreen: panelOnScreen)
            completeExamplesIfNeeded()
            entry = examples.active
        } else {
            queue.expire(at: environment.date(), uptime: uptime)
            queue.update(at: uptime, visible: visible, hovered: pointerInside, panelOnScreen: panelOnScreen)
            entry = queue.active
        }
        menuBarCalloutLog.debug("Queue tick: examples=\(self.isShowingExamples, privacy: .public), anchor available=\(visible, privacy: .public), panel on screen=\(panelOnScreen, privacy: .public), active entry=\(entry != nil, privacy: .public)")
        guard let entry else {
            if panel != nil { hide(animated: visible) }
            return
        }
        guard let resolved = anchor(for: entry) else { suspendPresentation(); return }
        let content = entry.content
        let copy = MenuBarCalloutCopy(content: content, accountName: resolved.pointsToMeter ? nil : entry.accountName)
        caretX = resolved.caretX
        var onScreen = panelOnScreen
        if presented != content.identifier {
            show(content, copy: copy, anchor: resolved, firstPresentation: !entry.hasPresented)
            onScreen = panel.map(environment.panelIsOnScreen) == true
        } else if lastAnchor != resolved {
            if lastAnchor?.pointsToMeter != resolved.pointsToMeter,
               let host = panel?.contentView as? CalloutHostingView<CalloutView> {
                host.rootView = CalloutView(content: content, copy: copy, isExample: isShowingExamples, controller: self)
            }
            panel?.setFrame(resolved.windowFrame, display: true)
            lastAnchor = resolved
            display = resolved.display
            onScreen = panel.map(environment.panelIsOnScreen) == true
        } else if !panelOnScreen, let panel, !panel.isVisible {
            environment.orderPanel(panel)
            onScreen = environment.panelIsOnScreen(panel)
        }
        if isShowingExamples {
            examples.recordReadingSample(at: uptime, panelOnScreen: onScreen, hovered: false)
            if onScreen, examples.markPresented(content.identifier) { environment.announce(copy.announcement) }
        } else {
            queue.recordReadingSample(at: uptime, panelOnScreen: onScreen, hovered: resolved.frame.contains(mouse))
            if onScreen, queue.markPresented(content.identifier) { environment.announce(copy.announcement) }
        }
        let selection = onScreen && resolved.pointsToMeter ? target(for: content).map { MenuBarCalloutSelection(target: $0) } : nil
        if selection != meterSelection { meterSelection = selection }
    }

    private func presentationAllowed() -> Bool {
        let deliveryAllowed = isShowingExamples || mayDeliver()
        let sessionAllowed = deliveryAllowed && environment.sessionAllowsCallouts()
        menuBarCalloutLog.debug("Presentation gate: examples=\(self.isShowingExamples, privacy: .public), delivery allowed=\(deliveryAllowed, privacy: .public), session allowed=\(sessionAllowed, privacy: .public)")
        return sessionAllowed
    }

    private func hide(animated: Bool = false) {
        let closing = panel
        panel = nil
        presented = nil
        lastAnchor = nil
        display = nil
        if animated, closing == nil { return }

        fadingPanel?.orderOut(nil)
        fadingPanel = nil
        selectionFade?.cancel()
        selectionFade = nil
        guard let closing, animated, !environment.reduceMotion() else {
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

    func suspendPresentation() {
        queue.update(at: environment.uptime(), visible: false, hovered: false)
        examples.update(at: environment.uptime(), visible: false, hovered: false)
        hide()
    }

    private func show(_ content: NotificationContent, copy: MenuBarCalloutCopy,
                      anchor: MenuBarCalloutAnchor, firstPresentation: Bool) {
        panel?.orderOut(nil)
        fadingPanel?.orderOut(nil)
        fadingPanel = nil
        selectionFade?.cancel()
        selectionFade = nil
        let newPanel = CalloutPanel()
        let view = CalloutView(content: content, copy: copy, isExample: isShowingExamples, controller: self)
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
        if !firstPresentation || environment.reduceMotion() {
            environment.orderPanel(newPanel)
        } else {
            newPanel.alphaValue = 0
            // Slide from the bar by no more than the gap, without entering the menu bar.
            newPanel.setFrameOrigin(anchor.windowFrame.origin.applying(.init(translationX: 0, y: MenuBarCalloutAnchor.clearance)))
            environment.orderPanel(newPanel)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = PacemarkMotion.windowInDuration
                context.timingFunction = PacemarkMotion.windowCurve
                newPanel.animator().setFrameOrigin(anchor.windowFrame.origin)
                newPanel.animator().alphaValue = 1
            }
        }
        menuBarCalloutLog.info("Ordered panel: example=\(self.isShowingExamples, privacy: .public), meter anchored=\(anchor.pointsToMeter, privacy: .public), visible=\(newPanel.isVisible, privacy: .public), key=\(newPanel.isKeyWindow, privacy: .public), level=\(newPanel.level.rawValue, privacy: .public), collection behavior=\(newPanel.collectionBehavior.rawValue, privacy: .public)")
    }

    func liveSmokePresentation(identifier: String, settingsFrontmost: Bool) -> LiveSmoke.Presentation? {
        guard presented == identifier, let anchor = lastAnchor, let panel, panel.isVisible else { return nil }
        return .init(identifier: identifier, display: anchor.display, item: .init(anchor.itemFrame),
                     anchor: .init(anchor.frame), panel: .init(panel.frame),
                     caretX: anchor.frame.minX + anchor.caretX, settingsFrontmost: settingsFrontmost)
    }

    func dismiss(_ identifier: String) {
        guard presented == identifier else { return }
        if isShowingExamples {
            examples.dismiss(at: environment.uptime())
            exampleRevision += 1
            completeExamplesIfNeeded()
        } else {
            queue.dismiss(at: environment.uptime())
        }
        hide(animated: true)
    }

    private static func sessionAllowsCallouts() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let awakeDisplays = NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            guard let display = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID,
                  CGDisplayIsAsleep(display) == 0 else { return nil }
            return display
        }
        let onConsole = session?[kCGSessionOnConsoleKey as String] as? Bool == true
        let locked = session?["CGSSessionScreenIsLocked"] as? Bool == true
        let saverRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.ScreenSaver.Engine" && !$0.isTerminated
        }
        menuBarCalloutLog.debug("Session gate: on console=\(onConsole, privacy: .public), locked=\(locked, privacy: .public), awake displays=\(awakeDisplays.count, privacy: .public), saver running=\(saverRunning, privacy: .public)")
        guard onConsole, !locked, !awakeDisplays.isEmpty, !saverRunning else { return false }
        // Modern wallpaper savers can render without a separate ScreenSaverEngine app.
        let saverLevel = Int(CGWindowLevelForKey(.screenSaverWindow))
        let saverWindows = MenuBarPlacement.onScreenWindowBounds(whereLevel: { $0 >= saverLevel }) ?? []
        let saverCover = awakeDisplays.contains { display in
            let screen = CGDisplayBounds(display)
            return saverWindows.contains { MenuBarPlacement.coversMenuBar($0, on: screen) }
        }
        menuBarCalloutLog.debug("Session gate: saver covers display=\(saverCover, privacy: .public)")
        return !saverCover
    }

    private func observeSession() {
        guard sessionObservers.isEmpty else { return }
        let distributed = DistributedNotificationCenter.default()
        // Notifications hide immediately. Subsequent reads always use live state, so a
        // missed unlock, saver-stop or wake notification cannot strand the queue.
        for name in ["com.apple.screensaver.didstart", "com.apple.screenIsLocked"] {
            sessionObservers.append(distributed.publisher(for: .init(name)).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.suspendPresentation() })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            sessionObservers.append(workspace.publisher(for: name)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.suspendPresentation() })
        }
    }

    func prepareFixture(appearance: NSAppearance?) {
        fixtureAppearance = appearance
    }

    func fixtureIsVisible(on display: UInt32, pointsToMeter: Bool) -> Bool {
        self.display == display && lastAnchor?.pointsToMeter == pointsToMeter
            && panel?.isVisible == true && panel?.isKeyWindow == false
    }
}

final class CalloutPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        // The status-level window draws the shadow from its caret path.
        hasShadow = false
        hidesOnDeactivate = false
        // Do not carry an already-ordered callout into a native full-screen Space.
        collectionBehavior = [.fullScreenNone, .ignoresCycle, .transient]
        setAccessibilityRole(.window)
        setAccessibilityLabel("Pacemark Alert")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var isOnScreen: Bool {
        guard isVisible, alphaValue > 0, occlusionState.contains(.visible) else { return false }
        return isOnActiveSpace || MenuBarPlacement.isOnScreen(windowNumber: windowNumber)
    }
}

private final class CalloutHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum CalloutLayout {
    static let horizontalPadding: CGFloat = 10
    static let maximumWidth: CGFloat = 300
    static let minimumWidth: CGFloat = 2 * (CalloutOutline.cornerRadius + CalloutOutline.caretHalfWidth)

    @MainActor private static let font = NSFont.systemFont(ofSize: PDS.Typography.calloutSize)
    @MainActor private static let metrics = PDSOpticalLayout.TextMetrics(font: font)
    @MainActor static let verticalInsets = PDSOpticalLayout.insets(for: PDSOpticalLayout.Band(
        height: metrics.lineHeight,
        edges: [metrics.capRail(firstBaseline: metrics.baseline(in: metrics.lineHeight)),
                .textBaseline(metrics.baseline(in: metrics.lineHeight))]
    ), target: horizontalPadding)
    // Used by the pinned QA fixture; its body supplies the platform caret separately.
    @MainActor static var verticalPadding: CGFloat { verticalInsets.bottom }

    @MainActor
    static func size(for text: String) -> CGSize {
        let width = min(maximumWidth, max(minimumWidth, ceil(PDSFittedText(font: font).width(text)) + 2 * horizontalPadding))
        let contentWidth = width - 2 * horizontalPadding
        let textBounds = (text as NSString).boundingRect(
            with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]
        )
        let nativeLineHeight = font.ascender - font.descender + font.leading
        let lines = max(1, (textBounds.height / nativeLineHeight).rounded())
        return CGSize(
            width: width,
            height: lines * metrics.lineHeight + verticalInsets.top + verticalInsets.bottom + CalloutOutline.caretHeight
        )
    }
}

struct MenuBarCalloutCopy {
    let text: String
    let announcement: String

    init(content: NotificationContent, accountName: String? = nil) {
        let prefix: String
        if let accountName, let provider = content.target?.account.providerID {
            prefix = "\(provider.displayName) (\(accountName)): "
        } else {
            prefix = ""
        }
        text = prefix + content.calloutText
        announcement = prefix + content.calloutAnnouncement
    }
}

struct CalloutReading: View {
    let copy: MenuBarCalloutCopy

    init(content: NotificationContent) { copy = MenuBarCalloutCopy(content: content) }
    init(copy: MenuBarCalloutCopy) { self.copy = copy }

    var body: some View {
        Text(copy.text)
            .font(PDS.Typography.callout)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(copy.announcement)
    }
}

private struct CalloutView: View {
    let content: NotificationContent
    let copy: MenuBarCalloutCopy
    let isExample: Bool
    weak var controller: MenuBarCalloutController?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = CalloutOutline(caretX: controller?.caretX ?? 0)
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
            Color.clear.contentShape(shape)
                .onTapGesture(perform: dismiss)
                .accessibilityHidden(true)
            CalloutReading(copy: copy)
                .accessibilityIdentifier("callout.content")
                .accessibilityAction(named: isExample ? "Skip Example" : "Dismiss Alert", dismiss)
                .padding(.horizontal, CalloutLayout.horizontalPadding + MenuBarCalloutAnchor.horizontalMargin)
                .padding(.top, CalloutLayout.verticalInsets.top + CalloutOutline.caretHeight)
                .padding(.bottom, CalloutLayout.verticalInsets.bottom)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
        }
    }

    private func dismiss() {
        controller?.dismiss(content.identifier)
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

struct CalloutOutline: InsettableShape, Equatable {
    static let cornerRadius: CGFloat = 10
    static let caretHeight: CGFloat = 5
    static let caretHalfWidth: CGFloat = 8
    var caretX: CGFloat
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let gutter = MenuBarCalloutAnchor.horizontalMargin
        var bounds = rect.insetBy(dx: gutter + insetAmount, dy: insetAmount)
        bounds.size.height -= MenuBarCalloutAnchor.shadowDepth
        let r = Self.cornerRadius
        let top = rect.minY + Self.caretHeight + insetAmount
        let tip = min(rect.maxX - insetAmount, max(rect.minX + insetAmount, rect.minX + gutter + caretX))
        // At an edge the base clears the corner while the tip remains over the exact target.
        let w = Self.caretHalfWidth
        let base = min(bounds.maxX - r - w, max(bounds.minX + r + w, tip))
        let left = base - w
        let right = base + w
        let crest = bounds.minY
        return Path { path in
            path.move(to: CGPoint(x: bounds.minX + r, y: top))
            path.addLine(to: CGPoint(x: left, y: top))
            path.addCurve(to: CGPoint(x: tip, y: crest),
                          control1: CGPoint(x: (left + tip) / 2, y: top),
                          control2: CGPoint(x: max(min(left, tip), tip - w / 4), y: crest))
            path.addCurve(to: CGPoint(x: right, y: top),
                          control1: CGPoint(x: min(max(right, tip), tip + w / 4), y: crest),
                          control2: CGPoint(x: (right + tip) / 2, y: top))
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
