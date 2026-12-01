import AppKit
import Foundation
import Testing
import UserNotifications
import PacemarkCore
@testable import Pacemark

/// P3/P4 package 2, app side: request mapping (levels, sound, categories, payload), the silent
/// foreground delegate, banner action routing (R8, §3.9), the R9 permission flow, the Settings
/// presentation of the Pace section and the render harness guards.
@MainActor
@Suite(.sharedAppState, .serialized)
struct PaceNotificationsAppTests {
    let now = Date(timeIntervalSince1970: 1_799_071_200)

    func member(_ moment: PaceCoachMoment, owner: String = "t:a", account: String = "primary") -> PaceCoachMember {
        PaceCoachContent.sampleMember(moment, account: AccountKey(providerID: .claude, accountID: AccountID(account)),
                                      now: now, owner: owner)
    }

    // MARK: Request mapping (§3.5, R2)

    @Test func warningsSoundAndPraiseIsSilentAndPassive() throws {
        let warning = try #require(PaceCoachContent.banner([member(.usingVeryFast)], now: now))
        let praise = try #require(PaceCoachContent.banner([member(.backOnPace)], now: now))
        let warningRequest = UserNotificationClient.request(for: warning)
        let praiseRequest = UserNotificationClient.request(for: praise)
        #expect(warningRequest.content.sound != nil)
        #expect(warningRequest.content.interruptionLevel == .active)
        #expect(warningRequest.content.categoryIdentifier == PaceBannerCategory.single)
        #expect(warningRequest.content.threadIdentifier == "pace")
        #expect(praiseRequest.content.sound == nil)
        #expect(praiseRequest.content.interruptionLevel == .passive)
        let payload = try #require(praiseRequest.content.userInfo[PaceBannerPayload.userInfoKey] as? String)
        #expect(PaceBannerPayload(userInfoValue: payload) == praise.payload)
    }

    @Test func remindersKeepTheirSoundAndNoActions() {
        let reminder = NotificationContent(identifier: "use-it-up.x", threadIdentifier: "codex.primary", title: "t", body: "b")
        let request = UserNotificationClient.request(for: reminder)
        #expect(request.content.sound != nil)
        #expect(request.content.interruptionLevel == .active)
        #expect(request.content.categoryIdentifier.isEmpty)
        #expect(request.content.userInfo.isEmpty)
    }

    @Test func theForegroundDelegateKeepsSilentBannersSilent() {
        #expect(NotificationPresentationDelegate.presentationOptions(playsSound: true) == [.banner, .list, .sound])
        #expect(NotificationPresentationDelegate.presentationOptions(playsSound: false) == [.banner, .list])
    }

    @Test func singleBannersMuteDirectlyAndGroupedOnesOfferAChooser() throws {
        let categories = NotificationPresentationDelegate.categories
        let single = try #require(categories.first { $0.identifier == PaceBannerCategory.single })
        let grouped = try #require(categories.first { $0.identifier == PaceBannerCategory.grouped })
        #expect(single.actions.map(\.title) == ["Mute Until Reset", "Adjust Pace Tolerance…", "Notification Settings…"])
        #expect(grouped.actions.map(\.title) == ["Mute Until Reset…", "Adjust Pace Tolerance…", "Notification Settings…"])
    }

    // MARK: Delegate relay (R8)

    @Test func aClickBeforeTheHandlerIsInstalledWaitsForIt() async {
        let delegate = NotificationPresentationDelegate()
        let payload = PaceBannerPayload(limits: [.init(owner: "t:a", windowID: "weekly", cycleIndex: 0)])
        delegate.receive(actionIdentifier: PaceBannerCategory.Action.mute,
                         userInfo: [PaceBannerPayload.userInfoKey: payload.userInfoValue])
        // A plain click and a dismissal are not routed.
        delegate.receive(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: [:])
        delegate.receive(actionIdentifier: UNNotificationDismissActionIdentifier, userInfo: [:])
        var received: [PaceBannerActionRequest] = []
        await confirmation { done in
            delegate.relay.setHandler { request in
                received.append(request)
                done()
            }
            for _ in 0..<50 where received.isEmpty { await Task.yield() }
        }
        #expect(received == [PaceBannerActionRequest(actionIdentifier: PaceBannerCategory.Action.mute, payload: payload)])
    }

    /// M6 (fix round 4): an action carries macOS's request identifier for the clicked banner.
    @Test func anActionCarriesTheClickedBannersRequestIdentifier() async {
        let delegate = NotificationPresentationDelegate()
        var received: [PaceBannerActionRequest] = []
        delegate.relay.setHandler { received.append($0) }
        delegate.receive(actionIdentifier: PaceBannerCategory.Action.adjustLimits, userInfo: [:],
                         requestIdentifier: "pace.warning.abc")
        for _ in 0..<50 where received.isEmpty { await Task.yield() }
        #expect(received.map(\.requestIdentifier) == ["pace.warning.abc"])
    }

    /// M6 (fix round 4): every banner action, whatever it does, ends with a sweep of the
    /// delivered banners.
    @Test func everyBannerActionSweepsTheDeliveredBanners() async {
        let poster = SweepCountingPoster()
        let coordinator = NotificationCoordinator(poster: poster)
        let store = UsageStore(providers: [], preferences: Preferences(defaults: DemoMemoryDefaults()),
                               notificationCoordinator: coordinator)
        await coordinator.waitForPendingPosts()
        let atLaunch = poster.reads
        #expect(atLaunch == 1, "the launch sweep")
        let router = PaceBannerActionRouter(store: store, openSettings: { _, _ in }, chooseLimits: { _ in nil })
        router.handle(.init(actionIdentifier: PaceBannerCategory.Action.notificationSettings, payload: nil,
                            requestIdentifier: "pace.warning.abc"))
        await coordinator.waitForPendingPosts()
        #expect(poster.reads == atLaunch + 1)
    }

    // MARK: Action routing (§3.9)

    func store() -> UsageStore {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.alertStyle = .macOS
        return UsageStore(providers: [], preferences: preferences,
                          notificationCoordinator: NotificationCoordinator(poster: InertNotificationPoster()))
    }

    @Test func signOutActionRoutesToTheRightAccountAndSetupHandoff() async throws {
        let client = ScriptedNotificationClient(status: .authorized)
        let defaults = DemoMemoryDefaults()
        let coordinator = NotificationCoordinator(poster: client, defaults: defaults)
        let preferences = Preferences(defaults: defaults)
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        let account = ProviderAccount.builtIn(for: .antigravity)
        let provider = SignOutActionProvider()
        let store = UsageStore(providers: [provider], preferences: preferences, accounts: [account],
                               notificationCoordinator: coordinator)
        let key = account.key
        await store.refreshAll()
        await provider.fail(with: .antigravitySignedOutInT3)
        await store.refreshAll()
        await coordinator.waitForPendingPosts()
        let banner = try #require(client.posted.first { $0.categoryIdentifier == SignOutBanner.category })
        let request = UserNotificationClient.request(for: banner)
        let category = try #require(NotificationPresentationDelegate.categories.first { $0.identifier == SignOutBanner.category })
        #expect(category.actions.map(\.title) == ["Sign In"])
        var started: [AccountKey] = []
        let relaunched = UsageStore(
            providers: [provider], preferences: preferences, accounts: [account],
            notificationCoordinator: NotificationCoordinator(poster: client, defaults: defaults)
        )
        #expect(relaunched.snapshot(for: key).freshness == .pending)
        let router = PaceBannerActionRouter(store: relaunched, openSettings: { _, _ in }, chooseLimits: { _ in nil },
                                           recoverSignIn: { action, account, _ in
            #expect(action == .connectAntigravityInT3)
            #expect(SetupSessions.recoveryRoute(for: action) == .antigravitySignIn(.t3Managed))
            started.append(account.key)
        })
        let action = PaceBannerActionRequest(actionIdentifier: SignOutBanner.action, userInfo: request.content.userInfo,
                                             requestIdentifier: request.identifier)
        #expect(router.handle(action) == .startedSignIn(key))
        #expect(started == [key])
        await provider.fail(with: .antigravityTransientCapture)
        await relaunched.refreshAll()
        #expect(router.handle(action) == .startedSignIn(key))
        await provider.fail(with: .antigravitySignedOut)
        await relaunched.refreshAll()
        #expect(router.handle(action) == .startedSignIn(key))
        relaunched.setSignOutNotificationsEnabled(false)
        #expect(router.handle(action) == .ignored)
        #expect(started == [key, key, key])
    }

    @Test(arguments: [false, true])
    func builtInOpenCodeBannerPresentsAStandaloneConfirmation(accepts: Bool) async throws {
        let client = ScriptedNotificationClient(status: .authorized)
        let notifications = NotificationCoordinator(poster: client)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .opencodeSubscription)
        let provider = SignOutActionProvider(id: .opencode)
        let account = ProviderAccount.builtIn(for: .opencode)
        let store = UsageStore(providers: [provider], preferences: preferences, accounts: [account],
                               notificationCoordinator: notifications)
        await store.refreshAll()
        await provider.fail(with: .opencodeSignedOut)
        await store.refreshAll()
        await notifications.waitForPendingPosts()
        let banner = try #require(client.posted.first { $0.categoryIdentifier == SignOutBanner.category })
        let center = BuiltInSignInConfirmation.shared
        center.reset()
        defer { center.reset() }
        var prompts: [SetupHandoffPurpose] = []
        let setup = SetupSessionCoordinator(
            prepare: { _, _, _ in .failure(.stagingFailed) },
            open: { _ in .failure(.terminalRejected) },
            accountExists: { $0 == account.key }, requestRefresh: { _ in }
        )
        let router = PaceBannerActionRouter(
            store: store, openSettings: { _, _ in }, chooseLimits: { _ in nil },
            presentStandaloneSignInConfirmation: {
                prompts.append($0)
                return accepts
            }
        )
        let action = PaceBannerActionRequest(actionIdentifier: SignOutBanner.action, payload: nil,
                                             requestIdentifier: banner.identifier)
        SetupSessions.withCoordinator(setup) {
            #expect(router.handle(action) == .startedSignIn(account.key))
            #expect(prompts == [.setup])
            #expect(center.pending == nil)
            #expect(setup.state(for: account.key) == (accepts ? .preparing : .idle))
            setup.forceCancel(account.key)
        }
    }

    @Test func settingsActionsOpenTheirPanes() {
        var opened: [(SettingsPane, String?)] = []
        let router = PaceBannerActionRouter(store: store(), openSettings: { opened.append(($0, $1)) }, chooseLimits: { _ in nil })
        #expect(router.handle(.init(actionIdentifier: PaceBannerCategory.Action.adjustLimits, payload: nil))
                == .openedSettings(.general, anchor: "general.paceTolerance"))
        #expect(router.handle(.init(actionIdentifier: PaceBannerCategory.Action.notificationSettings, payload: nil))
                == .openedSettings(.notifications, anchor: nil))
        #expect(opened.map(\.0) == [.general, .notifications])
        #expect(router.handle(.init(actionIdentifier: "other", payload: nil)) == .ignored)
    }

    @Test func aMuteForALimitNobodyOwnsMutesNothing() {
        let router = PaceBannerActionRouter(store: store(), openSettings: { _, _ in }, chooseLimits: { _ in
            Issue.record("no chooser for nothing to choose")
            return nil
        })
        let payload = PaceBannerPayload(limits: [.init(owner: "t:gone", windowID: "weekly", cycleIndex: 0),
                                                 .init(owner: "t:gone2", windowID: "weekly", cycleIndex: 0)])
        #expect(router.handle(.init(actionIdentifier: PaceBannerCategory.Action.mute, payload: payload)) == .muted(0))
        #expect(router.handle(.init(actionIdentifier: PaceBannerCategory.Action.chooseMute, payload: payload)) == .muted(0))
        #expect(router.handle(.init(actionIdentifier: PaceBannerCategory.Action.mute, payload: nil)) == .ignored)
    }

    // MARK: Permission (R9)

    @Test func thePopoverRowShowsOnlyWhileUndecidedAndIsUsedOnce() async {
        let store = store()
        let client = ScriptedNotificationClient(status: .notDetermined, requestOutcome: .authorized)
        let model = PacePermissionModel(client: client)
        #expect(!model.showsPopoverRow(store: store), "unknown until the first read; never asks at launch")
        await model.refresh(store: store)
        #expect(client.requestCount == 0)
        #expect(model.showsPopoverRow(store: store))
        await model.allowFromPopover(store: store)
        #expect(client.requestCount == 1)
        #expect(model.status == .authorized)
        #expect(!model.showsPopoverRow(store: store))
        #expect(store.pacePermissionRowHandled)
    }

    @Test func aDeniedRowSuspendsDeliveryChoicesAndARegrantRestoresThem() async {
        let store = store()
        let client = ScriptedNotificationClient(status: .notDetermined, requestOutcome: .denied)
        let model = PacePermissionModel(client: client)
        await model.refresh(store: store)
        await model.allowFromPopover(store: store)
        #expect(UsageStore.NotificationPreference.allCases.allSatisfy { !store.isNotificationEnabled($0) })
        #expect(!model.showsPopoverRow(store: store))
        client.status = .authorized
        await model.refresh(store: store)
        #expect(store.paceWarningsEnabled && store.pacePraiseEnabled)
        #expect(store.useItUpRemindersEnabled && store.signOutNotificationsEnabled && store.bankedResetNotificationsEnabled)
    }

    @Test func popoverPermissionIncludesSignOutsAndObeysTheMasterSwitch() async {
        let store = store()
        let model = PacePermissionModel(client: ScriptedNotificationClient(status: .notDetermined))
        await model.refresh(store: store)
        store.setPaceWarningsEnabled(false)
        store.setPacePraiseEnabled(false)
        store.setUseItUpRemindersEnabled(false)
        store.setBankedResetNotificationsEnabled(false)
        #expect(model.showsPopoverRow(store: store), "Sign-outs alone need permission")
        store.setNotificationsEnabled(false)
        #expect(!model.showsPopoverRow(store: store))
        store.setNotificationsEnabled(true)
        store.setSignOutNotificationsEnabled(false)
        #expect(!model.showsPopoverRow(store: store))
        store.setUseItUpRemindersEnabled(true)
        #expect(model.showsPopoverRow(store: store), "Unused-reset reminders alone need permission")
        store.setUseItUpRemindersEnabled(false)
        store.setBankedResetNotificationsEnabled(true)
        #expect(model.showsPopoverRow(store: store), "Banked resets alone need permission")
        let decided = PacePermissionModel(client: ScriptedNotificationClient(status: .authorized))
        await decided.refresh(store: self.store())
        #expect(!decided.showsPopoverRow(store: self.store()))
    }

    @Test func thePopoverAndSettingsShareOneSerializedRequest() async {
        let client = GatedPermissionClient(hold: .request)
        let model = PacePermissionModel(client: client)
        let store = store()
        store.setNotificationsEnabled(false)

        let enable = Task {
            await NotificationsSettingsInteractions.setSwitch(.master, isOn: true, store: store, permission: model)
        }
        await client.waitUntilHeld()
        let allow = Task { await model.allowFromPopover(store: store) }
        // The popover marks the row and enters the request before yielding the main actor.
        while !store.pacePermissionRowHandled { await Task.yield() }
        client.release()
        await enable.value
        await allow.value

        #expect(store.notificationsEnabled)
        #expect(model.status == .authorized)
        #expect(client.requestCount == 1)
    }

    @Test func aReadStartedBeforeARequestCannotOverwriteTheGrant() async {
        let client = GatedPermissionClient(hold: .status)
        let model = PacePermissionModel(client: client)
        let store = store()
        let refresh = Task { await model.refresh(store: store) }
        await client.waitUntilHeld()

        await model.allowFromSettings(store: store)
        #expect(model.status == .authorized)
        client.release()
        await refresh.value

        #expect(model.status == .authorized)
        #expect(client.requestCount == 1)
    }

    // MARK: Settings › Notifications › Pace (§3.7)

    @Test func thePaceSectionShowsOnlyShippedMomentsAndItsScope() {
        let store = store()
        let state = NotificationsPanePresentation(store: store, authorization: .authorized, latenessMinutes: 5)
        #expect(state.paceWarningsEnabled && state.pacePraiseEnabled)
        #expect(state.showsScopeControls)
        #expect(state.useItUpEnabled)
        #expect(state.reminderSummary == "3 reminders")
        #expect(state.accountsSummary == "All accounts")
        #expect(NotificationsPanePresentation.paceWarningsHelp == "Using very fast, or out of quota early.")
        #expect(!NotificationsPanePresentation.paceWarningsHelp.contains("slowly"), "W2 ships later")
        #expect(NotificationsPanePresentation.billingPeriodChip == "Billing periods")
        #expect(NotificationsPanePresentation.appliesToHelp.contains("Grok, Cursor, Copilot, and OpenCode"))
        store.setPaceWarningsEnabled(false)
        store.setPacePraiseEnabled(false)
        store.setUseItUpRemindersEnabled(false)
        #expect(!NotificationsPanePresentation(store: store, authorization: .authorized, latenessMinutes: 5).showsScopeControls)
        #expect(!NotificationsPanePresentation(store: store, authorization: .denied, latenessMinutes: 5).switchesEnabled)
    }

    @Test func theMasterCardShowsThePermissionActionForEachState() {
        let store = store()
        func state(_ status: NotificationAuthorization?) -> NotificationsPanePresentation {
            NotificationsPanePresentation(store: store, authorization: status, latenessMinutes: 5)
        }
        #expect(state(.notDetermined).callout == .undecided)
        #expect(state(.notDetermined).callout?.action == "Allow")
        #expect(state(.denied).callout == .denied)
        #expect(state(.unavailable).callout == .unavailable)
        #expect(state(.authorized).callout == nil)
        #expect(state(.denied).callout?.action == "Open System Settings…")
        #expect(state(.unavailable).callout?.action == nil)
        #expect(state(nil).callout == nil)
    }

    @Test func resetToDefaultsResetsTheRulesAndKeepsAppliesTo() {
        let store = store()
        store.addReminderRule()
        store.setReminderScope([.fiveHour])
        #expect(NotificationsPanePresentation(store: store, authorization: .authorized, latenessMinutes: 5).showsResetToDefaults)
        store.resetReminderRulesToDefaults()
        #expect(store.reminderRules == ReminderRules.defaults)
        #expect(store.reminderScope == [.fiveHour], "V8: Applies to is shared with the pace moments")
        #expect(!NotificationsPanePresentation(store: store, authorization: .authorized, latenessMinutes: 5).showsResetToDefaults)
    }

    @Test func notNowHidesThePopoverRowUntilTheNextLaunch() async {
        let store = store()
        let client = ScriptedNotificationClient(status: .notDetermined)
        let model = PacePermissionModel(client: client)
        await model.refresh(store: store)
        model.dismissForThisLaunch()
        #expect(!model.showsPopoverRow(store: store))
        #expect(client.requestCount == 0, "never asks by itself")
        #expect(!store.pacePermissionRowHandled)
        let relaunched = PacePermissionModel(client: client)
        await relaunched.refresh(store: store)
        #expect(relaunched.showsPopoverRow(store: store))
    }

    @Test func aDenialAtSettingsOpenDisablesPaceAndResetNotifications() async {
        let store = store()
        let model = PacePermissionModel(client: ScriptedNotificationClient(status: .denied))
        await model.refresh(store: store)
        #expect(model.status == .denied)
        #expect(UsageStore.NotificationPreference.allCases.allSatisfy { !store.isNotificationEnabled($0) })
    }

    // MARK: Guards and harness (KTD9, R9)

    @Test func renderingNotificationsIsInertAndIsolated() {
        let arguments = ["Pacemark", NotificationRenderHarness.flag, "/tmp/out"]
        #expect(AppComposition.usesInertNotificationClient(arguments: arguments, environment: [:]))
        #expect(AppComposition.usesIsolatedServices(arguments: arguments, environment: [:]))
        #expect(AppComposition.qaNotificationClient(arguments: ["Pacemark", "--qa-notification-status", "denied"]) == nil,
                "a QA status needs a demo launch")
        #expect(AppComposition.qaNotificationClient(arguments: ["Pacemark", "--demo", "--qa-notification-status", "denied"])?.status
                == .denied)
    }

    @Test func theRenderHarnessCoversEveryShippedMomentSingleAndGrouped() {
        let variants = NotificationRenderHarness.variants()
        #expect(Set(variants.map(\.id)).count == variants.count)
        // L1: each shipped moment has its own single and grouped variants.
        for prefix in ["W1-", "W3-", "P2-"] {
            let own = variants.filter { $0.id.hasPrefix(prefix) }
            #expect(own.contains { $0.content.categoryIdentifier == PaceBannerCategory.single }, "\(prefix)")
            #expect(own.contains { $0.content.categoryIdentifier == PaceBannerCategory.grouped }, "\(prefix)")
        }
        #expect(variants.contains { $0.id == "P2-from-slow" && $0.content.body.hasPrefix("Usage caught up") })
        #expect(variants.contains { $0.content.categoryIdentifier == PaceBannerCategory.grouped })
        #expect(variants.contains { $0.content.level == .passive })
        #expect(variants.contains { $0.content.body.hasPrefix("It resets on ") })
        #expect(variants.allSatisfy { !$0.content.title.contains("!") && !$0.content.body.contains("!") })
    }

    // MARK: Fix round 2

    /// L1: the bundled app's factory keeps the coach's decision state in the launch defaults.
    @Test func theAppFactoryPersistsTheCoachLedger() {
        let defaults = DemoMemoryDefaults()
        let coordinator = AppComposition.makeNotificationCoordinator(poster: InertNotificationPoster(), defaults: defaults)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        coordinator.paceCoach.ledger.noteAccepted(.warning, at: now, calendar: calendar)
        #expect(defaults.data(forKey: DefaultsPaceCoachLedgerStorage.key) != nil)
        let reopened = AppComposition.makeNotificationCoordinator(poster: InertNotificationPoster(), defaults: defaults)
        #expect(reopened.paceCoach.ledger.acceptedToday(.warning, now: now, calendar: calendar) == 1)
    }

    /// M7: two accounts with the same title stay two items in the shared pop-up.
    @Test func equalTitledAccountsStaySeparateItems() {
        let menu = SettingsPopUpMenu.makeMenu(items: [
            .init(id: "codex/a", title: "Codex (Work)", isOn: true),
            .init(id: "codex/b", title: "Codex (Work)", isOn: false),
        ], summary: "1 of 2 accounts")
        let entries = menu.items.filter { !$0.isHidden }
        #expect(entries.count == 2)
        #expect(entries.map { $0.representedObject as? String } == ["codex/a", "codex/b"])
        #expect(entries.map(\.state) == [.on, .off])
    }

    // MARK: Fix round 3

    /// VN3: the longest grouped body stays within four lines at a banner's text width,
    /// without truncation, and the all-limited title does not repeat "limit".
    @Test func theWorstCaseGroupedBannerFitsFourLines() throws {
        let variant = try #require(NotificationRenderHarness.variants().first { $0.id == "W1-grouped-worst-case" })
        #expect(variant.content.body.contains("more"))
        // A macOS banner's text column is about 290 pt wide at the 13 pt system font.
        let font = NSFont.systemFont(ofSize: 13)
        let rect = (variant.content.body as NSString).boundingRect(
            with: NSSize(width: 290, height: 1_000), options: [.usesLineFragmentOrigin], attributes: [.font: font]
        )
        let lines = Int((rect.height / ceil(font.ascender - font.descender + font.leading)).rounded(.up))
        #expect(lines <= 4, "\(lines) lines: \(variant.content.body)")
        let ranOut = try #require(NotificationRenderHarness.variants().first { $0.id == "W3-grouped-one-account" })
        #expect(ranOut.content.title == "2 limits ran out")
    }
}

/// Counts the sweep's reads of the delivered banners.
private final class SweepCountingPoster: NotificationPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var _reads = 0
    var reads: Int { lock.withLock { _reads } }
    func post(_ content: NotificationContent) async -> Bool { false }
    func deliveredBanners() async -> [DeliveredBanner] {
        lock.withLock { _reads += 1 }
        return []
    }
}


private actor SignOutActionProvider: UsageProvider {
    let id: ProviderID
    let displayName: String
    private var snapshot: UsageSnapshot

    init(id: ProviderID = .antigravity) {
        self.id = id
        self.displayName = id.displayName
        self.snapshot = DemoFixture.loadingSnapshot(for: id, at: DemoFixture.now)
    }

    func fail(with outcome: ProviderSetupOutcome) {
        snapshot = .stale(for: id, reason: .providerSetup(outcome))
    }

    func fetchSnapshot() async -> UsageSnapshot { snapshot }
}


/// Hold the first call at the selected seam. Status reads keep returning the old value
/// so a second underlying request is detectable even if it runs just after the release.
@MainActor
private final class GatedPermissionClient: NotificationAuthorizing {
    enum Call { case status, request }

    private let heldCall: Call
    private var held: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    private var statusReadCount = 0
    private(set) var requestCount = 0

    init(hold: Call) { heldCall = hold }

    func authorizationStatus() async -> NotificationAuthorization {
        statusReadCount += 1
        if heldCall == .status && statusReadCount == 1 { await pause() }
        return .notDetermined
    }

    func requestAuthorization() async -> NotificationAuthorization {
        requestCount += 1
        if heldCall == .request && requestCount == 1 { await pause() }
        return .authorized
    }

    func openSystemSettings() {}

    func waitUntilHeld() async {
        if held != nil { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }

    private func pause() async {
        await withCheckedContinuation { continuation in
            held = continuation
            arrival?.resume()
            arrival = nil
        }
    }
}
