import AppKit
import PacemarkCore
import Testing
@testable import Pacemark

struct MenuBarCalloutTests {
    private let size = CGSize(width: 300, height: 60)

    private func item(
        id: UInt32 = 1, screenX: CGFloat = 0, screenY: CGFloat = 0, itemX: CGFloat = 920, notch: Bool = false,
        screenSize: CGSize = CGSize(width: 1_200, height: 800), itemWidth: CGFloat = 100, itemYOffset: CGFloat = 0
    ) -> MenuBarCalloutAnchor.Item {
        let screen = CGRect(origin: CGPoint(x: screenX, y: screenY), size: screenSize)
        let span = CGRect(x: screenX + (notch ? 700 : 0), y: screen.maxY - 32,
                          width: screen.width - (notch ? 700 : 0), height: 32)
        let frame = CGRect(x: screenX + itemX, y: span.minY + itemYOffset, width: itemWidth, height: 32)
        return .init(display: id, screen: screen, span: span, frame: frame)
    }

    @Test func caretTracksTheMeterInCenteredArtwork() throws {
        let placement = item()
        let anchor = try #require(MenuBarCalloutAnchor.resolve(
            items: [placement], preferredDisplay: nil, artworkWidth: 80, meter: 20..<40, size: size
        ))
        #expect(anchor.pointsToMeter)
        #expect(anchor.frame.minX + anchor.caretX == 960)
        #expect(anchor.frame.midX == 960)
        #expect(anchor.frame.maxY == placement.frame.minY - 6)
    }

    @Test func theClampedPanelKeepsItsCaretOverTheMeterOnThePreferredDisplay() throws {
        let second = item(id: 2, screenX: -1_200, screenY: -300, itemX: 1_091)
        let anchor = try #require(MenuBarCalloutAnchor.resolve(
            items: [item(), second], preferredDisplay: 2, artworkWidth: 80, meter: 68..<80, size: size
        ))
        #expect(anchor.display == 2)
        #expect(second.screen.contains(anchor.frame))
        #expect(anchor.frame.maxX == second.screen.maxX - 8)
        #expect(anchor.frame.minX + anchor.caretX == second.frame.midX + 34)
        #expect(anchor.frame.maxY == second.frame.minY - 6)
    }

    @Test func theCaretCanReachPastTheInsetBodyToAnEdgeMeter() throws {
        let anchor = try #require(MenuBarCalloutAnchor.resolve(
            items: [item(itemX: 0)], preferredDisplay: nil, artworkWidth: 100, meter: 0..<4, size: size
        ))
        #expect(anchor.frame.minX == 8)
        #expect(anchor.frame.minX + anchor.caretX == 2)
        #expect(anchor.windowFrame.minX == 0)
    }

    @Test func fractionalScreenEdgesDoNotDiscardAVisibleButton() throws {
        let placement = item(itemX: 1_101.5, itemYOffset: 1.5)
        let anchor = try #require(MenuBarCalloutAnchor.resolve(
            items: [placement], preferredDisplay: nil, artworkWidth: 100, meter: 96..<100, size: size
        ))
        #expect(anchor.pointsToMeter)
        #expect(placement.screen.contains(anchor.windowFrame))
        #expect(anchor.frame.minX + anchor.caretX == 1_199.5)
        #expect(MenuBarCalloutAnchor.resolve(items: [item(itemX: 1_103)], preferredDisplay: nil,
                                            artworkWidth: 100, meter: nil, size: size) == nil)
    }

    @Test func aScreenTooNarrowOrShortToFitTheCalloutHasNoAnchor() {
        let narrow = item(itemX: 0, screenSize: CGSize(width: 70, height: 800), itemWidth: 60)
        let short = item(itemX: 0, screenSize: CGSize(width: 1_200, height: 103))
        for placement in [narrow, short] {
            #expect(MenuBarCalloutAnchor.resolve(items: [placement], preferredDisplay: nil,
                                                artworkWidth: 30, meter: nil, size: size) == nil)
        }
    }

    @Test(arguments: [CGFloat(2), 314])
    func anEdgeCaretKeepsBothCurvesInsideThePanelWithoutBacktracking(tip: CGFloat) {
        let rect = CGRect(x: 0, y: 0, width: 316, height: 72)
        let shape = CalloutOutline(caretX: tip - MenuBarCalloutAnchor.horizontalMargin).inset(by: 0.25)
        let path = shape.path(in: rect).cgPath
        #expect(rect.contains(path.boundingBox))
        var current = CGPoint.zero
        var curves: [[CGFloat]] = []
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint, .addLineToPoint: current = element.points[0]
            case .addCurveToPoint:
                if curves.count < 2 {
                    curves.append([current.x, element.points[0].x, element.points[1].x, element.points[2].x])
                }
                current = element.points[2]
            default: break
            }
        }
        #expect(curves.count == 2)
        #expect(curves.first?.last == tip)
        for points in curves {
            #expect(points == points.sorted() || points == points.sorted(by: >))
        }
    }

    @Test func theNotchRejectsAHiddenItemAndKeepsAVisibleCopy() throws {
        let underNotch = item(id: 2, itemX: 610, notch: true)
        #expect(MenuBarCalloutAnchor.resolve(items: [underNotch], preferredDisplay: 2,
                                            artworkWidth: 80, meter: 0..<18, size: size) == nil)
        let anchor = try #require(MenuBarCalloutAnchor.resolve(
            items: [underNotch, item(notch: true)], preferredDisplay: 2, artworkWidth: 80, meter: 0..<18, size: size
        ))
        #expect(anchor.display == 1)
    }

    @Test func aMissingOrClippedMeterUsesTheItemCenter() throws {
        let placement = item(notch: true)
        for range: Range<CGFloat>? in [nil, 110..<120] {
            let anchor = try #require(MenuBarCalloutAnchor.resolve(
                items: [placement], preferredDisplay: nil, artworkWidth: 80, meter: range, size: size
            ))
            #expect(!anchor.pointsToMeter)
            #expect(anchor.frame.minX + anchor.caretX == placement.frame.midX)
        }
        #expect(MenuBarCalloutAnchor.resolve(items: [], preferredDisplay: nil, artworkWidth: 80,
                                            meter: nil, size: size) == nil)
    }

    @Test func aMissingLimitInAVisibleStripPointsToTheStartOfItsArtwork() throws {
        let placement = item()
        let anchor = try #require(MenuBarCalloutAnchor.resolve(
            items: [placement], preferredDisplay: nil, artworkWidth: 80, meter: nil, size: size,
            fallbackAtLeadingEdge: true
        ))
        #expect(!anchor.pointsToMeter)
        #expect(anchor.frame.minX + anchor.caretX == placement.frame.midX - 40)
    }

    @Test func theArtworkMustMatchBothAccountAndLimit() {
        let account = AccountKey(providerID: .claude, accountID: .primary)
        let weekly = WindowKind.weekly.persistentID
        let summary = MenuBarSummary(text: "35%", providerID: .claude, detail: nil, isNeutral: false)
        let meter = MenuBarMeter(summary: summary, fill: 0.35, sourceAccountKey: account, sourceWindowID: weekly)
        let artwork = MenuBarCalloutGeometry(width: 80, meters: [meter], ranges: [3..<43])
        #expect(artwork.range(for: .init(account: account, windowID: weekly)) == 3..<43)
        #expect(artwork.range(for: .init(account: account, windowID: WindowKind.fiveHour.persistentID)) == nil)
        #expect(artwork.range(for: .init(account: .init(providerID: .claude, accountID: AccountID("other")))) == nil)
    }

    @MainActor
    @Test func aTrailingPercentageAndTheSelectionLeaveTheGaugeAnchorInPlace() {
        let account = AccountKey(providerID: .claude, accountID: .primary)
        let summary = MenuBarSummary(text: "35%", providerID: .claude, detail: nil, isNeutral: false)
        let meter = MenuBarMeter(summary: summary, fill: 0.35, sourceAccountKey: account)
        let palette = MenuBarPalette(isDarkMenuBar: false)
        var tuning = MenuBarMeterTuning.defaults
        let gauge = MenuBarGaugeRenderer(palette: palette, tuning: tuning, heightLimit: 32).strip(meters: [meter])
        tuning.showNumber = true
        let selectedGaugeWithNumber = MenuBarGaugeRenderer(palette: palette, tuning: tuning, heightLimit: 32)
            .strip(meters: [meter], selection: .init(target: .init(account: account)))
        #expect(selectedGaugeWithNumber.image.size.width > gauge.image.size.width)
        #expect(selectedGaugeWithNumber.ranges == gauge.ranges)
    }

    private struct Clock {
        var now: TimeInterval = 0

        mutating func advance(_ seconds: TimeInterval) -> TimeInterval {
            now += seconds
            return now
        }
    }

    private func notice(_ id: String, title: String? = nil) -> NotificationContent {
        .init(identifier: id, threadIdentifier: "test", title: title ?? id, body: "Detail.")
    }

    @Test func hoverPausesTheTimerAndTheNextAlertGetsEightSeconds() {
        var queue = MenuBarCalloutQueue()
        var clock = Clock()
        queue.enqueue(notice("first"))
        queue.enqueue(notice("second"))
        queue.update(at: clock.now, visible: true, hovered: false)
        queue.update(at: clock.advance(3), visible: true, hovered: false)
        queue.update(at: clock.now, visible: true, hovered: true)
        queue.update(at: clock.advance(50), visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "first")
        queue.update(at: clock.advance(4), visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "first")
        queue.update(at: clock.advance(1), visible: true, hovered: false)
        #expect(queue.active == nil)
        queue.update(at: clock.advance(0.3), visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "second")
        queue.update(at: clock.advance(7), visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "second")
        queue.update(at: clock.advance(1), visible: true, hovered: false)
        #expect(queue.active == nil)
    }

    @Test func anUnavailableMenuBarDoesNotAgeAnAcceptedAlertOrSpendItsReadingTime() {
        var queue = MenuBarCalloutQueue()
        queue.enqueue(notice("held"))
        queue.update(at: 0, visible: false, hovered: false)
        queue.update(at: 12 * 3_600, visible: false, hovered: false)
        #expect(queue.active == nil)
        #expect(queue.next?.identifier == "held")
        queue.update(at: 50_000, visible: true, hovered: false)
        queue.update(at: 50_002, visible: true, hovered: false)
        queue.update(at: 50_002, visible: false, hovered: false)
        queue.enqueue(notice("later"))
        queue.update(at: 90_000, visible: false, hovered: false)
        queue.update(at: 90_000, visible: true, hovered: false)
        queue.update(at: 90_005, visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "held")
        queue.update(at: 90_006, visible: true, hovered: false)
        #expect(queue.active == nil)
        #expect(queue.next?.identifier == "later")
    }

    @Test func enteringDuringTheFinalTickPreventsDismissal() {
        var queue = MenuBarCalloutQueue()
        queue.enqueue(notice("held"))
        queue.update(at: 0, visible: true, hovered: false)
        queue.update(at: 7.9, visible: true, hovered: false)
        queue.update(at: 8.1, visible: true, hovered: true)
        #expect(queue.active?.content.identifier == "held")
        queue.update(at: 30, visible: true, hovered: false)
        queue.update(at: 30.2, visible: true, hovered: false)
        #expect(queue.active == nil)
    }

    @Test func duplicatesStayInPlaceAndWithdrawalsRemovePendingOrActiveAlerts() {
        var queue = MenuBarCalloutQueue()
        queue.enqueue(notice("first"))
        queue.enqueue(notice("second"))
        queue.enqueue(notice("first", title: "Replacement"))
        #expect(queue.contents.map(\.title) == ["Replacement", "second"])
        queue.update(at: 0, visible: true, hovered: false)
        queue.remove(["second"], at: 1)
        #expect(queue.contents.map(\.identifier) == ["first"])
        queue.remove(["first"], at: 1)
        #expect(queue.next == nil)
    }

    @Test func aPaceBatchQueuesEachLimitWithItsOwnMeterAndMuteTarget() throws {
        let date = Date(timeIntervalSince1970: 1_799_071_200)
        let members = [ProviderID.claude, .codex].map { provider in
            PaceCoachContent.sampleMember(.usingVeryFast, providerName: provider.displayName,
                                          account: .init(providerID: provider, accountID: .primary),
                                          now: date, owner: provider.raw)
        }
        let notices = PaceCoachContent.individualAlerts(Array(members.reversed()), now: date)
        var queue = MenuBarCalloutQueue()
        for notice in notices { queue.enqueue(notice) }
        #expect(queue.contents.map(\.title) == ["Claude Weekly is running out fast", "Codex Weekly is running out fast"])
        #expect(queue.contents.compactMap { $0.target?.account.providerID } == [.claude, .codex])
        #expect(queue.next?.target?.windowID == WindowKind.weekly.persistentID)
        #expect(queue.contents.map(\.offersCalloutMute) == [true, true])
        #expect(queue.contents.compactMap { $0.payload?.limits.map(\.owner) } == [["claude"], ["codex"]])

        queue.update(at: 0, visible: true, hovered: false)
        let first = try #require(queue.active?.content)
        queue.remove([first.identifier], at: 1)
        queue.update(at: 1.2, visible: true, hovered: false)
        #expect(queue.active == nil)
        queue.update(at: 1.3, visible: true, hovered: false)
        #expect(queue.active?.content.target?.account.providerID == .codex)
    }

    @MainActor
    @Test func defaultStyleNeverRequestsPermissionAndRestoresSuspendedChoices() async {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        #expect(preferences.alertStyle == .menuBar)
        let store = UsageStore(providers: [], preferences: preferences)
        let client = ScriptedNotificationClient(status: .notDetermined, requestOutcome: .denied)
        let permission = PacePermissionModel(client: client)
        await permission.refresh(store: store)
        await permission.allowFromSettings(store: store)
        await permission.allowFromPopover(store: store)
        await NotificationsSettingsInteractions.setSwitch(.delivery(.paceWarnings), isOn: false,
                                                          store: store, permission: permission)
        await NotificationsSettingsInteractions.setSwitch(.delivery(.paceWarnings), isOn: true,
                                                          store: store, permission: permission)
        #expect(client.requestCount == 0)
        #expect(!permission.showsPopoverRow(store: store))
        #expect(store.paceWarningsEnabled)
        store.setAlertStyle(.macOS)
        await permission.allowFromSettings(store: store)
        #expect(client.requestCount == 1)
        #expect(!store.paceWarningsEnabled)
        store.setAlertStyle(.menuBar)
        #expect(store.paceWarningsEnabled)
        #expect(preferences.alertStyle == .menuBar)
    }
}

@MainActor
@Suite(.sharedAppState)
struct MenuBarCalloutControllerTests {
    @MainActor
    private final class Rig {
        let account = AccountKey(providerID: .claude, accountID: .primary)
        let display: UInt32 = 17
        var uptime: TimeInterval = 100
        var date = Date(timeIntervalSince1970: 2_000_000_000)
        var locked = false
        var saverRunning = false
        var hasAnchor = true
        var popoverOpen = false
        var reducedMotion = true
        var waitForPlacement = false
        var pendingPlacement: CheckedContinuation<[MenuBarCalloutAnchor.Item], Never>?
        var announcements: [String] = []
        var panels: [CalloutPanel] = []
        var entranceAlphas: [CGFloat] = []
        var opened: [UInt32] = []
        var muted: [PaceBannerPayload] = []

        var item: MenuBarCalloutAnchor.Item {
            let screen = CGRect(x: -1_000, y: 0, width: 1_000, height: 800)
            let span = CGRect(x: -1_000, y: 770, width: 1_000, height: 30)
            let frame = CGRect(x: -300, y: 770, width: 100, height: 30)
            return .init(display: display, screen: screen, span: span, frame: frame)
        }

        func makeController() -> MenuBarCalloutController {
            let controller = MenuBarCalloutController(environment: .init(
                uptime: { [weak self] in self?.uptime ?? 0 },
                date: { [weak self] in self?.date ?? .distantPast },
                sessionAllowsCallouts: { [weak self] in
                    guard let self else { return false }
                    return !self.locked && !self.saverRunning
                },
                reduceMotion: { [weak self] in self?.reducedMotion ?? true },
                orderPanel: { [weak self] panel in
                    // Exercise the real panel and hosting view without ordering a test window on a display.
                    self?.panels.append(panel)
                    self?.entranceAlphas.append(panel.alphaValue)
                },
                announce: { [weak self] in self?.announcements.append($0) },
                automaticUpdates: false
            ))
            controller.artwork = .init(width: 80, meters: [
                .init(summary: .init(text: "40%", providerID: .claude, detail: nil, isNeutral: false),
                      fill: 0.4, sourceAccountKey: account, sourceWindowID: WindowKind.weekly.persistentID)
            ], ranges: [3..<43])
            controller.configure(placement: { [weak self] in
                guard let self else { return [] }
                if self.waitForPlacement {
                    return await withCheckedContinuation { self.pendingPlacement = $0 }
                }
                return self.hasAnchor && !self.popoverOpen ? [self.item] : []
            }, resolveTarget: { $0 }, mayDeliver: { true }, openPopover: { [weak self] display in
                self?.opened.append(display)
            }, mute: { [weak self] payload in self?.muted.append(payload) })
            return controller
        }

        func warning(_ id: String, expiresAt: Date? = nil) -> NotificationContent {
            let windowID = WindowKind.weekly.persistentID
            return .init(identifier: id, threadIdentifier: "pace", title: id, body: "Details",
                         payload: .init(limits: [.init(owner: id, windowID: windowID, cycleIndex: 1)]),
                         target: .init(account: account, windowID: windowID), offersCalloutMute: true,
                         calloutExpiresAt: expiresAt)
        }
    }

    @Test func acceptedCalloutsWaitThroughLockSaverAndMissingAnchorUntilTheyCanPresent() async {
        let rig = Rig()
        let controller = rig.makeController()
        rig.locked = true
        #expect(await controller.post(rig.warning("first")))
        #expect(controller.postBatch([rig.warning("second"), rig.warning("third")]))
        #expect(!controller.postBatch([]))
        await controller.update()
        rig.uptime += 3_600
        rig.locked = false
        rig.saverRunning = true
        await controller.update()
        rig.uptime += 3_600
        rig.saverRunning = false
        rig.hasAnchor = false
        await controller.update()
        #expect(rig.panels.isEmpty)
        #expect(await controller.deliveredBanners().map(\.identifier) == ["first", "second", "third"])
        rig.hasAnchor = true
        await controller.update()
        #expect(rig.announcements == ["first. Details"])
        #expect(controller.meterSelection?.target.account == rig.account)
        await controller.remove(identifiers: ["third"])
        #expect(await controller.deliveredBanners().map(\.identifier) == ["first", "second"])
        controller.clear()
        #expect(await controller.deliveredBanners().isEmpty)
        #expect(controller.meterSelection == nil)
    }

    @Test func quotaExpiryWithdrawsOnlyTheExpiredCalloutWhileTheSessionIsLocked() async {
        let rig = Rig()
        let controller = rig.makeController()
        rig.locked = true
        #expect(controller.postBatch([
            rig.warning("resetting", expiresAt: rig.date.addingTimeInterval(10)), rig.warning("still valid")
        ]))
        rig.date = rig.date.addingTimeInterval(10)
        await controller.update()
        #expect(await controller.deliveredBanners().map(\.identifier) == ["still valid"])
        rig.locked = false
        await controller.update()
        #expect(rig.announcements == ["still valid. Details"])
        controller.clear()
    }

    @Test func aTransientAnchorLossAndAnOpenPopoverResumeWithoutAnimationOrAnnouncement() async {
        let rig = Rig()
        rig.reducedMotion = false
        let controller = rig.makeController()
        #expect(await controller.post(rig.warning("first")))
        await controller.update()
        rig.hasAnchor = false
        rig.uptime += 0.2
        await controller.update()
        #expect(controller.meterSelection == nil)
        rig.hasAnchor = true
        rig.uptime += 0.2
        await controller.update()
        rig.popoverOpen = true
        controller.suspendPresentation()
        await controller.update()
        rig.popoverOpen = false
        rig.uptime += 2
        await controller.update()
        #expect(rig.entranceAlphas == [0, 1, 1])
        #expect(rig.announcements == ["first. Details"])
        #expect(controller.meterSelection != nil)
        controller.clear()
    }

    @Test func staleActionsCannotAffectTheNextWarningAndOpeningHidesImmediately() async {
        let rig = Rig()
        let controller = rig.makeController()
        #expect(controller.postBatch([rig.warning("first"), rig.warning("second")]))
        await controller.update()
        controller.perform(.mute, for: "first")
        #expect(controller.meterSelection == nil)
        rig.uptime += 1
        await controller.update()
        for action: MenuBarCalloutController.Action in [.close, .open, .mute] {
            controller.perform(action, for: "first")
        }
        #expect(await controller.deliveredBanners().map(\.identifier) == ["second"])
        #expect(rig.muted.map { $0.limits.map(\.owner) } == [["first"]])
        #expect(rig.opened.isEmpty)
        rig.reducedMotion = false
        controller.perform(.open, for: "second")
        #expect(controller.meterSelection == nil)
        #expect(rig.opened == [rig.display])
        #expect(await controller.deliveredBanners().isEmpty)
    }

    @Test func withdrawalDuringAnAwaitedPlacementDoesNotInterruptTheFade() async {
        let rig = Rig()
        let controller = rig.makeController()
        #expect(await controller.post(rig.warning("first")))
        await controller.update()
        rig.reducedMotion = false
        rig.waitForPlacement = true
        let updating = Task { await controller.update() }
        while rig.pendingPlacement == nil { await Task.yield() }
        await controller.remove(identifiers: ["first"])
        #expect(controller.meterSelection != nil)
        rig.pendingPlacement?.resume(returning: [])
        rig.pendingPlacement = nil
        await updating.value
        #expect(controller.meterSelection != nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while controller.meterSelection != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.meterSelection == nil)
    }

    @Test func panelDoesNotAcceptFocusAndItsHostingViewDoesNotRetainTheController() async {
        let rig = Rig()
        var controller: MenuBarCalloutController? = rig.makeController()
        weak var weakController = controller
        #expect(await controller?.post(rig.warning("first")) == true)
        await controller?.update()
        let panel = rig.panels.first
        #expect(panel?.styleMask.contains(.nonactivatingPanel) == true)
        #expect(panel?.canBecomeKey == false)
        #expect(panel?.canBecomeMain == false)
        #expect(panel?.collectionBehavior.contains(.moveToActiveSpace) == false)
        controller = nil
        #expect(weakController == nil)
        #expect(panel?.contentView != nil)
    }

    @MainActor
    private final class SystemClient: NotificationClient {
        var posts: [NotificationContent] = []
        var removals: [[String]] = []
        var reads = 0

        func post(_ content: NotificationContent) async -> Bool { posts.append(content); return true }
        func deliveredBanners() async -> [DeliveredBanner] {
            reads += 1
            return posts.map { .init(identifier: $0.identifier, payload: $0.payload) }
        }
        func remove(identifiers: [String]) async { removals.append(identifiers) }
        func authorizationStatus() async -> NotificationAuthorization { .authorized }
        func requestAuthorization() async -> NotificationAuthorization { .authorized }
        func openSystemSettings() {}
    }

    @Test func alertPosterRoutesEachStyleAndLeavesAnUninstalledSystemClientUntouched() async {
        let rig = Rig()
        let controller = rig.makeController()
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        let system = SystemClient()
        var installed = false
        let poster = AlertPoster(preferences: preferences, callouts: controller, system: { installed ? system : nil })
        let first = rig.warning("first")
        let second = rig.warning("second")
        let group = rig.warning("system group")
        #expect(await poster.post(first))
        #expect(await poster.postPace(group, individual: [first, second]))
        #expect(await poster.deliveredBanners().map(\.identifier) == ["first", "second"])
        await poster.remove(identifiers: ["first"])
        #expect(system.posts.isEmpty && system.removals.isEmpty && system.reads == 0)
        preferences.alertStyle = .macOS
        #expect(!(await poster.post(first)))
        #expect(!(await poster.postPace(group, individual: [first, second])))
        installed = true
        #expect(await poster.post(first))
        #expect(await poster.postPace(group, individual: [first, second]))
        #expect(system.posts == [first, group])
        #expect(await poster.deliveredBanners().map(\.identifier) == ["second", "first", "system group"])
        await poster.removeCallouts(identifiers: ["second"])
        #expect(system.removals.isEmpty)
        await poster.remove(identifiers: ["first"])
        #expect(system.removals == [["first"]])
        preferences.notificationsEnabled = false
        for style in AlertStyle.allCases {
            preferences.alertStyle = style
            #expect(!(await poster.post(first)))
            #expect(!(await poster.postPace(group, individual: [first, second])))
        }
        #expect(system.posts == [first, group])
        #expect(await controller.deliveredBanners().isEmpty)
    }
}
