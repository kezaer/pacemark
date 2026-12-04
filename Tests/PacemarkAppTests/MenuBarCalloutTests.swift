import AppKit
import PacemarkCore
import SwiftUI
import Testing
@testable import Pacemark

struct MenuBarCalloutTests {
    private let size = CGSize(width: 300, height: 60)

    // P7: the panel encloses the SwiftUI text when the copy grows beyond one line.
    @MainActor @Test func calloutAccommodatesWrappedCopy() {
        let standard = NotificationContent.unusedResetText(percent: 100, kind: .weekly)
        let long = NotificationContent.unusedResetText(
            percent: 100, kind: .other("Advanced workspace weekly quota with a shared reset")
        )
        #expect(CalloutLayout.size(for: long).height > CalloutLayout.size(for: standard).height)
        let content = NotificationContent(identifier: "test", threadIdentifier: "test", title: long, body: "")
        let panel = CalloutLayout.size(for: long)
        let innerWidth = panel.width - 2 * CalloutLayout.horizontalPadding
        let textSize = NSHostingController(rootView: CalloutReading(content: content))
            .sizeThatFits(in: CGSize(width: innerWidth, height: panel.height))
        #expect(textSize.width <= innerWidth)
        #expect(textSize.height <= panel.height - CalloutLayout.verticalInsets.top
            - CalloutLayout.verticalInsets.bottom - CalloutOutline.caretHeight)
    }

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

    // P8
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
        let narrow = item(itemX: 0, screenSize: CGSize(width: 42, height: 800), itemWidth: 40)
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

    // P8
    // P9
    @Test func aLiveAlertWithoutItsMeterAnchorsToThePacemarkItem() throws {
        let placement = item()
        let anchor = try #require(MenuBarCalloutAnchor.resolve(
            items: [placement], preferredDisplay: nil, artworkWidth: 0, meter: nil, size: size
        ))
        #expect(!anchor.pointsToMeter)
        #expect(anchor.frame.minX + anchor.caretX == placement.frame.midX)
    }

    // P9
    @Test func aMissingLimitInAVisibleStripPointsToTheStartOfItsArtwork() throws {
        let placement = item()
        let anchor = try #require(MenuBarCalloutAnchor.resolve(
            items: [placement], preferredDisplay: nil, artworkWidth: 80, meter: nil, size: size,
            fallbackAtLeadingEdge: true
        ))
        #expect(!anchor.pointsToMeter)
        #expect(anchor.frame.minX + anchor.caretX == placement.frame.midX - 40)
    }

    // P9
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

    @Test func exampleTargetsPreferTheProviderAndOnlyLimitExamplesCanUseAnotherProvider() {
        let claude = AccountKey(providerID: .claude, accountID: .primary)
        let codex = AccountKey(providerID: .codex, accountID: .primary)
        let codexWork = AccountKey(providerID: .codex, accountID: AccountID("work"))
        let weekly = WindowKind.weekly.persistentID
        let fiveHour = WindowKind.fiveHour.persistentID
        let codexSummary = MenuBarSummary(text: "35%", providerID: .codex, detail: nil, isNeutral: false)
        let claudeSummary = MenuBarSummary(text: "35%", providerID: .claude, detail: nil, isNeutral: false)
        let claudeWeekly = MenuBarMeter(summary: claudeSummary, fill: 0.35, sourceAccountKey: claude, sourceWindowID: weekly)
        let codexFiveHour = MenuBarMeter(summary: codexSummary, fill: 0.35, sourceAccountKey: codexWork, sourceWindowID: fiveHour)
        let codexWeekly = MenuBarMeter(summary: codexSummary, fill: 0.35, sourceAccountKey: codexWork, sourceWindowID: weekly)
        let artwork = MenuBarCalloutGeometry(width: 90, meters: [claudeWeekly, codexFiveHour, codexWeekly],
                                             ranges: [0..<30, 30..<60, 60..<90])
        #expect(artwork.exampleTarget(matching: .init(account: codex, windowID: weekly)) == .init(account: codexWork, windowID: weekly))
        #expect(artwork.exampleTarget(matching: .init(account: codex)) == .init(account: codexWork, windowID: fiveHour))
        #expect(artwork.exampleTarget(matching: .init(account: claude, windowID: fiveHour)) == .init(account: codexWork, windowID: fiveHour))
        #expect(artwork.exampleTarget(matching: .init(account: codex, windowID: "missing")) == nil)
        #expect(artwork.exampleTarget(matching: nil) == nil)

        let unownedWeekly = MenuBarMeter(summary: codexSummary, fill: 0.35, sourceWindowID: weekly)
        let claudeOnly = MenuBarCalloutGeometry(width: 60, meters: [unownedWeekly, claudeWeekly], ranges: [0..<30, 30..<60])
        #expect(claudeOnly.exampleTarget(matching: .init(account: codex, windowID: weekly)) == .init(account: claude, windowID: weekly))
        #expect(claudeOnly.exampleTarget(matching: .init(account: codex)) == nil)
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

    // P9
    @Test func aPaceBatchQueuesEachLimitWithItsOwnMeter() throws {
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
        #expect(queue.contents.compactMap { $0.payload?.limits.map(\.owner) } == [["claude"], ["codex"]])

        queue.update(at: 0, visible: true, hovered: false)
        let first = try #require(queue.active?.content)
        queue.remove([first.identifier], at: 1)
        queue.update(at: 1.2, visible: true, hovered: false)
        #expect(queue.active == nil)
        queue.update(at: 1.3, visible: true, hovered: false)
        #expect(queue.active?.content.target?.account.providerID == .codex)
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
        var notificationsEnabled = true
        var locked = false
        var saverRunning = false
        var hasAnchor = true
        var popoverOpen = false
        var reducedMotion = true
        var panelOnScreen = true
        var waitForPlacement = false
        var pendingPlacement: CheckedContinuation<[MenuBarCalloutAnchor.Item], Never>?
        var announcements: [String] = []
        var accountNames: [AccountKey: String] = [:]
        var usesSeparateItem = false
        var panels: [CalloutPanel] = []
        var entranceAlphas: [CGFloat] = []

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
                panelIsOnScreen: { [weak self] _ in self?.panelOnScreen == true },
                announce: { [weak self] in self?.announcements.append($0) },
                automaticUpdates: false
            ))
            controller.artwork = .init(width: 80, meters: [
                .init(summary: .init(text: "40%", providerID: .claude, detail: nil, isNeutral: false),
                      fill: 0.4, sourceAccountKey: account, sourceWindowID: WindowKind.weekly.persistentID)
            ], ranges: [3..<43])
            controller.configure(placement: { [weak self, weak controller] in
                guard let self else { return [] }
                if self.waitForPlacement {
                    return await withCheckedContinuation { self.pendingPlacement = $0 }
                }
                guard self.hasAnchor, !self.popoverOpen else { return [] }
                var item = self.item
                if self.usesSeparateItem { item.artwork = controller?.artwork }
                return [item]
            }, resolveTarget: { $0 }, resolveAccountName: { [weak self] in self?.accountNames[$0.account] },
               mayDeliver: { [weak self] in self?.notificationsEnabled == true })
            return controller
        }

        func warning(_ id: String, expiresAt: Date? = nil) -> NotificationContent {
            let windowID = WindowKind.weekly.persistentID
            return .init(identifier: id, threadIdentifier: "pace", title: id, body: "Details",
                         payload: .init(limits: [.init(owner: id, windowID: windowID, cycleIndex: 1)]),
                         target: .init(account: account, windowID: windowID), calloutText: "\(id), 2h left",
                         calloutExpiresAt: expiresAt)
        }

        func exampleAnnouncement(_ example: MenuBarCalloutExample) -> String {
            let announcement = example.content.calloutAnnouncement
            switch example {
            case .pace(_, kind: .fiveHour, limited: _, runOut: _): return "Claude (Main): \(announcement)"
            case .bankedReset, .resetOutcome: return "Codex (CLI): \(announcement)"
            default: return announcement
            }
        }

        func beginAwaitedPlacement(_ controller: MenuBarCalloutController) async -> Task<Void, Never> {
            waitForPlacement = true
            let updating = Task { await controller.update() }
            while pendingPlacement == nil { await Task.yield() }
            return updating
        }

        func resolvePlacement(_ items: [MenuBarCalloutAnchor.Item]) {
            pendingPlacement?.resume(returning: items)
            pendingPlacement = nil
            waitForPlacement = false
        }
    }

    // P9: no matching meter means the Pacemark anchor must name the exact source and limit.
    @Test(arguments: [false, true])
    func sharedLimitTermsRemainDistinctAtThePacemarkAnchor(separateItem: Bool) async {
        let rig = Rig()
        rig.usesSeparateItem = separateItem
        let work = AccountKey(providerID: .claude, accountID: AccountID("work"))
        let personal = AccountKey(providerID: .claude, accountID: AccountID("personal"))
        rig.accountNames = [work: "Work", personal: "Personal"]
        let controller = rig.makeController()
        let reading = "Weekly runs out in about 2h"
        let alerts = [work, personal].map { account in
            NotificationContent(identifier: account.description, threadIdentifier: "pace", title: reading, body: "",
                                target: .init(account: account, windowID: WindowKind.weekly.persistentID))
        }
        #expect(controller.postBatch(alerts))
        await controller.update()
        #expect(controller.meterSelection == nil)
        #expect(rig.announcements == ["Claude (Work): Weekly runs out in about 2 hours"])
        let expectedWidth = CalloutLayout.size(for: "Claude (Work): \(reading)").width
            + 2 * MenuBarCalloutAnchor.horizontalMargin
        #expect(rig.panels.first?.frame.width == expectedWidth)

        controller.dismiss(alerts[0].identifier)
        rig.uptime += 1
        await controller.update()
        #expect(controller.meterSelection == nil)
        #expect(rig.announcements.last == "Claude (Personal): Weekly runs out in about 2 hours")
        #expect(MenuBarCalloutCopy(content: alerts[0], accountName: "Work").text == "Claude (Work): \(reading)")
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
        #expect(await controller.queuedCallouts().map(\.identifier) == ["first", "second", "third"])
        rig.hasAnchor = true
        await controller.update()
        #expect(rig.announcements == ["first, 2 hours left"])
        #expect(controller.meterSelection?.target.account == rig.account)
        await controller.remove(identifiers: ["third"])
        #expect(await controller.queuedCallouts().map(\.identifier) == ["first", "second"])
        controller.clear()
        #expect(await controller.queuedCallouts().isEmpty)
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
        #expect(await controller.queuedCallouts().map(\.identifier) == ["still valid"])
        rig.locked = false
        await controller.update()
        #expect(rig.announcements == ["still valid, 2 hours left"])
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
        #expect(rig.announcements == ["first, 2 hours left"])
        #expect(controller.meterSelection != nil)
        controller.clear()
    }

    @Test func dismissalAdvancesTheQueueAndStaleClicksLeaveTheNextWarningVisible() async {
        let rig = Rig()
        let controller = rig.makeController()
        #expect(controller.postBatch([rig.warning("first"), rig.warning("second")]))
        await controller.update()
        controller.dismiss("first")
        #expect(controller.meterSelection == nil)
        rig.uptime += 1
        await controller.update()
        controller.dismiss("first")
        #expect(await controller.queuedCallouts().map(\.identifier) == ["second"])
        #expect(rig.announcements == ["first, 2 hours left", "second, 2 hours left"])
        controller.dismiss("second")
        #expect(controller.meterSelection == nil)
        #expect(await controller.queuedCallouts().isEmpty)
    }

    @Test(arguments: [false, true])
    func readingWaitsForThePanelAndPausesWhenItLeavesTheScreen(examples: Bool) async {
        let rig = Rig()
        let controller = rig.makeController()
        rig.panelOnScreen = false
        if examples {
            controller.startExamples()
        } else {
            #expect(await controller.post(rig.warning("first")))
        }
        await controller.update()
        #expect(!rig.panels.isEmpty)
        rig.uptime += 60
        await controller.update()
        #expect(rig.announcements.isEmpty)
        #expect(controller.meterSelection == nil)

        rig.panelOnScreen = true
        await controller.update()
        #expect(rig.announcements.count == 1)
        rig.uptime += 2
        await controller.update()
        rig.panelOnScreen = false
        rig.uptime += 60
        await controller.update()
        rig.panelOnScreen = true
        await controller.update()
        #expect(rig.announcements.count == 1)
        if examples {
            #expect(controller.isShowingExamples)
        } else {
            #expect(await controller.queuedCallouts().map(\.identifier) == ["first"])
        }

        rig.uptime += 7
        await controller.update()
        if examples {
            rig.uptime += 1
            await controller.update()
            #expect(rig.announcements.count == 2)
        } else {
            #expect(await controller.queuedCallouts().isEmpty)
        }
        controller.clear()
    }

    @Test func withdrawalDuringAnAwaitedPlacementDoesNotInterruptTheFade() async {
        let rig = Rig()
        let controller = rig.makeController()
        #expect(await controller.post(rig.warning("first")))
        await controller.update()
        rig.reducedMotion = false
        let updating = await rig.beginAwaitedPlacement(controller)
        await controller.remove(identifiers: ["first"])
        #expect(controller.meterSelection != nil)
        rig.resolvePlacement([])
        await updating.value
        #expect(controller.meterSelection != nil)
        // Same real-time fade as below; allow a loaded runner up to 10 s.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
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

    @Test func pacePostingUsesTheIndividualCalloutsAndRespectsTheMasterSwitch() async {
        let rig = Rig()
        let controller = rig.makeController()
        let first = rig.warning("first")
        let second = rig.warning("second")
        #expect(await controller.post(first))
        #expect(await controller.postPace(rig.warning("batch"), individual: [first, second]))
        #expect(await controller.queuedCallouts().map(\.identifier) == ["first", "second"])
        rig.notificationsEnabled = false
        controller.suspendLivePresentation()
        #expect(!(await controller.post(rig.warning("third"))))
        await controller.update()
        #expect(rig.announcements.isEmpty)
        #expect(await controller.queuedCallouts().map(\.identifier) == ["first", "second"])
    }

    @Test func examplesCoverShippedAlertsOncePerCopyVariant() {
        let contents = MenuBarCalloutExample.all.map(\.content)
        #expect(Set(contents.map(\.identifier)).count == contents.count)
        #expect(Set(contents.compactMap(\.calloutPaceMoment)) == Set(PaceCoachMoment.shipped))
        let underPace = contents.filter { $0.calloutPaceMoment == .usingVerySlowly }
        #expect(underPace.map(\.calloutText) == ["Weekly: 99% left, half the week gone"])
        #expect(underPace.map { MenuBarCalloutCopy(content: $0, accountName: "Work").text } ==
                ["Claude (Work): Weekly: 99% left, half the week gone"])
        #expect(contents.filter { $0.calloutPaceMoment == nil }.map(\.calloutText) == [
            NotificationContent.unusedResetText(percent: 50, kind: .weekly),
            NotificationContent.bankedResetText(count: 2),
            SignOutCallout.calloutText,
        ] + NotificationContent.ResetOutcome.allCases.map(\.text))
        #expect(contents.contains { $0.calloutText == "Used a reset" && $0.target?.account.providerID == .codex })
    }

    @Test func everyExampleAnnouncesOnceAndTheSequenceStopsWithoutChangingPersistentState() async {
        let rig = Rig()
        let controller = rig.makeController()
        let defaults = DemoMemoryDefaults()
        let coordinator = NotificationCoordinator(poster: controller, defaults: defaults)
        let store = UsageStore(providers: [], preferences: Preferences(defaults: defaults), notificationCoordinator: coordinator)
        store.setNotificationsEnabled(false)
        for choice in UsageStore.NotificationPreference.allCases { store.setNotificationEnabled(choice, false) }
        rig.notificationsEnabled = store.notificationsEnabled
        let before = defaults.dictionaryRepresentation() as NSDictionary
        let examples = MenuBarCalloutExample.all

        controller.startExamples()
        for (index, example) in examples.enumerated() {
            await controller.update()
            #expect(controller.isShowingExamples)
            #expect(rig.announcements.last == rig.exampleAnnouncement(example))
            rig.uptime += 2.9
            await controller.update()
            #expect(rig.announcements.count == index + 1)
            rig.uptime += 0.2
            await controller.update()
            rig.uptime += MenuBarCalloutQueue.gap + 0.1
        }

        #expect(!controller.isShowingExamples)
        #expect(rig.announcements == examples.map(rig.exampleAnnouncement))
        #expect(await controller.queuedCallouts().isEmpty)
        #expect(NSDictionary(dictionary: defaults.dictionaryRepresentation()).isEqual(before))
    }

    @Test func skippingAndStoppingExamplesPreservesTheQueuedLiveCallout() async {
        let rig = Rig()
        let controller = rig.makeController()
        let live = rig.warning("live")
        #expect(await controller.post(live))
        controller.startExamples()
        await controller.update()
        #expect(rig.announcements == ["Weekly runs out in about 1 day 22 hours"])
        #expect(controller.meterSelection?.target.account == rig.account)
        let first = MenuBarCalloutExample.weeklyFast.content.identifier
        controller.dismiss(first)
        rig.uptime += 1
        await controller.update()
        controller.dismiss(first)
        #expect(rig.announcements.last == "Claude (Main): 5 hours runs out in about 2 hours 10 minutes")
        #expect(controller.meterSelection == nil, "the fixture lacks a matching 5h meter")
        #expect(await controller.queuedCallouts().map(\.identifier) == [live.identifier])

        controller.stopExamples()
        await controller.update()
        #expect(!controller.isShowingExamples)
        #expect(rig.announcements.last == live.calloutAnnouncement)
    }

    @Test func aPresentedLiveCalloutResumesWithItsRemainingTimeAndDoesNotAnnounceAgain() async {
        let rig = Rig()
        let controller = rig.makeController()
        let live = rig.warning("live")
        #expect(await controller.post(live))
        await controller.update()
        rig.uptime += 3
        await controller.update()

        controller.startExamples()
        await controller.update()
        rig.uptime += 30
        controller.stopExamples()
        await controller.update()
        #expect(rig.panels.count == 3, "live, example, resumed live")
        #expect(rig.announcements == [live.calloutAnnouncement, MenuBarCalloutExample.weeklyFast.content.calloutAnnouncement])

        rig.uptime += 4.9
        await controller.update()
        #expect(controller.meterSelection?.target == live.target)
        #expect(await controller.queuedCallouts().map(\.identifier) == [live.identifier])
        rig.uptime += 0.2
        await controller.update()
        #expect(controller.meterSelection == nil)
        #expect(await controller.queuedCallouts().isEmpty)
    }

    @Test func aLiveCalloutPostedDuringExamplesPresentsAfterNaturalCompletion() async {
        let rig = Rig()
        let controller = rig.makeController()
        let live = rig.warning("live")
        controller.startExamples()
        await controller.update()
        #expect(await controller.post(live))
        for _ in MenuBarCalloutExample.all {
            rig.uptime += 3
            await controller.update()
            rig.uptime += MenuBarCalloutQueue.gap + 0.1
            if controller.isShowingExamples { await controller.update() }
        }

        #expect(!controller.isShowingExamples)
        #expect(rig.announcements == MenuBarCalloutExample.all.map(rig.exampleAnnouncement))
        #expect(await controller.queuedCallouts().map(\.identifier) == [live.identifier])
        await controller.update()
        #expect(rig.announcements.last == live.calloutAnnouncement)
    }

    @Test(arguments: [true, false])
    func stoppingExamplesInvalidatesAnInFlightPlacementForEitherMasterSetting(notificationsEnabled: Bool) async {
        let rig = Rig()
        let controller = rig.makeController()
        let live = rig.warning("live")
        #expect(await controller.post(live))
        await controller.update()
        controller.startExamples()
        await controller.update()
        rig.notificationsEnabled = notificationsEnabled
        let updating = await rig.beginAwaitedPlacement(controller)
        controller.stopExamples()
        rig.resolvePlacement([rig.item])
        await updating.value

        #expect(!controller.isShowingExamples)
        #expect(rig.panels.count == 2)
        #expect(controller.meterSelection == nil)
        #expect(await controller.queuedCallouts().map(\.identifier) == [live.identifier])
        await controller.update()
        #expect(rig.panels.count == (notificationsEnabled ? 3 : 2))
        #expect(rig.announcements == [live.calloutAnnouncement, MenuBarCalloutExample.weeklyFast.content.calloutAnnouncement])
    }

    @Test func skippingAnExampleInvalidatesAnInFlightPlacementEvenAfterTheGap() async {
        let rig = Rig()
        let controller = rig.makeController()
        controller.startExamples()
        await controller.update()
        let updating = await rig.beginAwaitedPlacement(controller)
        controller.dismiss(MenuBarCalloutExample.weeklyFast.content.identifier)
        rig.uptime += 1
        rig.resolvePlacement([rig.item])
        await updating.value

        #expect(controller.isShowingExamples)
        #expect(rig.panels.count == 1)
        #expect(controller.meterSelection == nil)
        await controller.update()
        #expect(rig.announcements.last == "Claude (Main): 5 hours runs out in about 2 hours 10 minutes")
    }

    @Test(arguments: [true, false])
    func theFinalExampleFadesOutWhenSkippedOrElapsed(skip: Bool) async throws {
        let rig = Rig()
        let controller = rig.makeController()
        let codex = AccountKey(providerID: .codex, accountID: .primary)
        controller.artwork = .init(width: 80, meters: [
            .init(summary: .init(text: "40%", providerID: .codex, detail: nil, isNeutral: false),
                  fill: 0.4, sourceAccountKey: codex, sourceWindowID: WindowKind.weekly.persistentID)
        ], ranges: [3..<43])
        controller.startExamples()
        for example in MenuBarCalloutExample.all.dropLast() {
            await controller.update()
            controller.dismiss(example.content.identifier)
            rig.uptime += 1
        }
        await controller.update()
        let final = try #require(MenuBarCalloutExample.all.last?.content)
        let finalPanel = try #require(rig.panels.last)
        #expect(rig.announcements.last == final.calloutAnnouncement)
        #expect(controller.meterSelection?.target.account == codex)

        rig.reducedMotion = false
        if skip {
            controller.dismiss(final.identifier)
        } else {
            rig.uptime += 3
            await controller.update()
        }
        #expect(!controller.isShowingExamples)
        #expect(finalPanel.ignoresMouseEvents)
        #expect(controller.meterSelection != nil)
        // The fade completes on real time; a loaded hosted runner can take longer than 2 s.
        // The loop exits as soon as the selection clears.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while controller.meterSelection != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.meterSelection == nil)
    }

    @Test func loopingExamplesRestartAndStillAllowStop() async {
        let rig = Rig()
        let controller = rig.makeController()
        controller.startExamples(loop: true)
        for example in MenuBarCalloutExample.all {
            await controller.update()
            controller.dismiss(example.content.identifier)
            rig.uptime += 1
        }
        await controller.update()
        #expect(controller.isShowingExamples)
        #expect(rig.announcements.count == MenuBarCalloutExample.all.count + 1)
        #expect(rig.announcements.last == rig.announcements.first)
        controller.stopExamples()
        await controller.update()
        #expect(!controller.isShowingExamples)
        #expect(controller.meterSelection == nil)
    }
}
