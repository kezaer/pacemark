import AppKit
import PacemarkCore
import Testing
@testable import Pacemark

struct MenuBarCalloutTests {
    private let size = CGSize(width: 300, height: 60)

    private func item(
        id: UInt32 = 1, screenX: CGFloat = 0, screenY: CGFloat = 0, itemX: CGFloat = 920, notch: Bool = false
    ) -> MenuBarCalloutAnchor.Item {
        let screen = CGRect(x: screenX, y: screenY, width: 1_200, height: 800)
        let span = CGRect(x: screenX + (notch ? 700 : 0), y: screen.maxY - 32,
                          width: notch ? 500 : 1_200, height: 32)
        let frame = CGRect(x: screenX + itemX, y: span.minY, width: 100, height: 32)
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
        _ = queue.update(at: clock.now, visible: true, hovered: false)
        _ = queue.update(at: clock.advance(3), visible: true, hovered: true)
        _ = queue.update(at: clock.advance(50), visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "first")
        _ = queue.update(at: clock.advance(4), visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "first")
        _ = queue.update(at: clock.advance(1), visible: true, hovered: false)
        #expect(queue.active == nil)
        _ = queue.update(at: clock.advance(0.3), visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "second")
        _ = queue.update(at: clock.advance(7), visible: true, hovered: false)
        #expect(queue.active?.content.identifier == "second")
        _ = queue.update(at: clock.advance(1), visible: true, hovered: false)
        #expect(queue.active == nil)
    }

    @Test func anUnavailableMenuBarHoldsAlertsThenDropsThem() {
        var queue = MenuBarCalloutQueue()
        var clock = Clock()
        queue.enqueue(notice("held"))
        #expect(queue.update(at: clock.now, visible: false, hovered: false) == 0)
        #expect(queue.active == nil)
        #expect(queue.update(at: clock.advance(29), visible: true, hovered: false) == 0)
        #expect(queue.active?.content.identifier == "held")
        #expect(queue.update(at: clock.advance(2), visible: false, hovered: false) == 0)
        queue.enqueue(notice("later"))
        #expect(queue.update(at: clock.advance(10), visible: false, hovered: false) == 0)
        #expect(queue.update(at: clock.advance(20), visible: false, hovered: false) == 1)
        #expect(queue.next?.identifier == "later")
        #expect(queue.update(at: clock.advance(10), visible: true, hovered: false) == 1)
        #expect(queue.next == nil)
    }

    @Test func duplicatesStayInPlaceAndWithdrawalsRemovePendingOrActiveAlerts() {
        var queue = MenuBarCalloutQueue()
        queue.enqueue(notice("first"))
        queue.enqueue(notice("second"))
        queue.enqueue(notice("first", title: "Replacement"))
        #expect(queue.contents.map(\.title) == ["Replacement", "second"])
        _ = queue.update(at: 0, visible: true, hovered: false)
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

        _ = queue.update(at: 0, visible: true, hovered: false)
        let first = try #require(queue.active?.content)
        queue.remove([first.identifier], at: 1)
        _ = queue.update(at: 1.2, visible: true, hovered: false)
        #expect(queue.active == nil)
        _ = queue.update(at: 1.3, visible: true, hovered: false)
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
