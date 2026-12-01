import AppKit
import Foundation
import SwiftUI
import Testing
import PacemarkCore
@testable import Pacemark

/// U6 (2026-09-26 notifications plan): the Notifications pane's states and effects, driven
/// through its presentation and interaction seams with a `ScriptedNotificationClient` and
/// isolated defaults. Nothing here reaches `UNUserNotificationCenter` (KTD9).
@MainActor
@Suite(.sharedAppState, .serialized)
struct NotificationsSettingsPaneTests {
    private struct Fixture {
        let store: UsageStore
        let defaults: UserDefaults
    }

    private func makeFixture() -> Fixture {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        preferences.alertStyle = .macOS

        let store = UsageStore(
            providers: [
                DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot),
                DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: DemoFixture.codexSnapshot),
            ],
            preferences: preferences
        )
        return Fixture(store: store, defaults: defaults)
    }

    private func presentation(
        _ store: UsageStore,
        _ authorization: NotificationAuthorization?,
        lateness: Int = 5
    ) -> NotificationsPanePresentation {
        NotificationsPanePresentation(store: store, authorization: authorization, latenessMinutes: lateness)
    }

    // MARK: R3, R6, R8, R9 default state

    @Test func defaultStateHasDeliveryOnThreeRulesAndNoReset() {
        let fixture = makeFixture()
        let state = presentation(fixture.store, .notDetermined)

        #expect(state.useItUpEnabled)
        #expect(state.bankedResetsEnabled)
        #expect(state.switchesEnabled)
        #expect(state.showsReminderControls)
        #expect(state.reminderSummary == "3 reminders")
        #expect(fixture.store.reminderRules == ReminderRules.defaults)
        #expect(!state.showsResetToDefaults)
    }

    @Test(arguments: [NotificationAuthorization.notDetermined, .authorized, .denied, .unavailable])
    func theMasterCardComesBeforeThePreviewAndGatesEveryOtherCard(status: NotificationAuthorization) async {
        let fixture = makeFixture()
        let store = fixture.store
        store.setUseItUpRemindersEnabled(true)
        store.setBankedResetNotificationsEnabled(true)
        let permission = PacePermissionModel(client: ScriptedNotificationClient(status: status))
        let enabled = presentation(store, status)
        #expect(enabled.cards == [.master, .preview, .accountActivity, .pace, .codex])
        #expect(enabled.showsReminderControls)
        #expect(enabled.showsScopeControls)
        #expect(enabled.showsAccountControls)

        await NotificationsSettingsInteractions.setSwitch(.master, isOn: false, store: store, permission: permission)
        await permission.refresh(store: store)
        let disabled = presentation(store, permission.status)
        #expect(disabled.cards == [.master])
        #expect(disabled.callout == nil)
        #expect(!disabled.showsReminderControls)
        #expect(!disabled.showsScopeControls)
        #expect(!disabled.showsAccountControls)
        let stored = Preferences(defaults: fixture.defaults)
        #expect(!stored.notificationsEnabled)
        #expect(stored.signOutNotificationsEnabled)
        #expect(stored.paceWarningsEnabled)
        #expect(stored.pacePraiseEnabled)
        #expect(stored.useItUpRemindersEnabled)
        #expect(stored.bankedResetNotificationsEnabled)
    }

    @Test func signedOutPreviewUsesTheRecoveryBannerAndItsAction() {
        let preview = NotificationBannerPreview(store: makeFixture().store)
        let moment = NotificationPreviewMoment.initial(arguments: ["Pacemark", "--qa-preview-moment", "signedOut"])

        #expect(moment.title == "Signed out")
        #expect(moment.deliveryNote.contains("Sign In"))
        let content = preview.content(for: moment)
        #expect(content?.title == "Antigravity (Main) signed out")
        #expect(content?.body == ProviderSignInCopy.status(for: .antigravity))
        #expect(content?.categoryIdentifier == SignOutBanner.category)
    }

    @Test func addingARuleShowsResetAndResettingRestoresTheDefaultsAndHidesIt() {
        let fixture = makeFixture()
        fixture.store.addReminderRule()
        fixture.store.setReminderScope([.weekly, .billingPeriod, .fiveHour])
        #expect(fixture.store.reminderRules.count == 4)
        #expect(presentation(fixture.store, .authorized).showsResetToDefaults)

        fixture.store.resetReminderSettingsToDefaults()
        #expect(fixture.store.reminderRules == ReminderRules.defaults)
        #expect(fixture.store.reminderScope == ReminderScope.defaults)
        #expect(!presentation(fixture.store, .authorized).showsResetToDefaults)
    }

    @Test func removingEveryRuleShowsTheEmptyHelpLineAndTheSwitchStaysOn() async {
        let fixture = makeFixture()
        let permission = PacePermissionModel(client: ScriptedNotificationClient(status: .authorized))
        await NotificationsSettingsInteractions.setSwitch(
            .delivery(.useItUp), isOn: true, store: fixture.store, permission: permission
        )
        for rule in fixture.store.reminderRules {
            fixture.store.removeReminderRule(id: rule.id)
        }

        let state = presentation(fixture.store, .authorized)
        #expect(fixture.store.reminderRules.isEmpty)
        #expect(fixture.store.useItUpRemindersEnabled)
        #expect(state.showsReminderControls)
        #expect(state.rulesHelp == NotificationsPanePresentation.rulesHelpEmpty)
    }

    @Test func rulesHelpQuotesTheLatenessFigure() {
        let fixture = makeFixture()
        // R9: the figure is whatever the root binds from the slowest lane.
        #expect(presentation(fixture.store, .authorized, lateness: 12).rulesHelp
            .hasSuffix("can land up to 12\u{00A0}minutes late."))
    }

    // MARK: R17, R18, KTD11 permission

    @Test(arguments: [NotificationAuthorization.authorized, .denied, .notDetermined])
    func turningOnTheMasterRequestsUndecidedPermissionAndKeepsTheCardOn(outcome: NotificationAuthorization) async {
        let fixture = makeFixture()
        fixture.store.setNotificationsEnabled(false)
        let client = ScriptedNotificationClient(status: .notDetermined, requestOutcome: outcome)
        let permission = PacePermissionModel(client: client)
        // Exercise the actual status lookup even if Settings has not finished its first read.
        #expect(permission.status == nil)

        await NotificationsSettingsInteractions.setSwitch(.master, isOn: true, store: fixture.store, permission: permission)

        #expect(client.requestCount == 1)
        #expect(permission.status == outcome)
        #expect(fixture.store.notificationsEnabled)
        #expect(Preferences(defaults: fixture.defaults).notificationsEnabled)
        #expect(presentation(fixture.store, outcome).cards.first == .master)
        if outcome == .notDetermined {
            #expect(presentation(fixture.store, outcome).callout?.action == "Allow")
        }
    }

    @Test(arguments: [NotificationAuthorization.authorized, .denied, .unavailable])
    func turningTheMasterOnOrOffWithDecidedPermissionDoesNotPrompt(status: NotificationAuthorization) async {
        let store = makeFixture().store
        let client = ScriptedNotificationClient(status: status)
        let permission = PacePermissionModel(client: client)

        await NotificationsSettingsInteractions.setSwitch(.master, isOn: false, store: store, permission: permission)
        await NotificationsSettingsInteractions.setSwitch(.master, isOn: true, store: store, permission: permission)
        #expect(store.notificationsEnabled)
        #expect(permission.status == status)
        await NotificationsSettingsInteractions.setSwitch(.master, isOn: false, store: store, permission: permission)
        #expect(!store.notificationsEnabled)
        #expect(client.requestCount == 0)
    }

    @Test func anAlreadyEnabledMasterOffersAnExplicitPermissionRequest() async {
        let store = makeFixture().store
        let client = ScriptedNotificationClient(status: .notDetermined, requestOutcome: .authorized)
        let permission = PacePermissionModel(client: client)
        await permission.refresh(store: store)

        #expect(client.requestCount == 0)
        #expect(presentation(store, permission.status).callout?.action == "Allow")
        await permission.allowFromSettings(store: store)
        #expect(client.requestCount == 1)
        #expect(permission.status == .authorized)
        #expect(presentation(store, permission.status).callout == nil)
    }

    @Test func revokingAuthorizationSuspendsDeliveryChoicesAndOffersSystemSettings() async {
        let fixture = makeFixture()
        let store = fixture.store
        let client = ScriptedNotificationClient(status: .authorized)
        let permission = PacePermissionModel(client: client)
        await permission.refresh(store: store)
        #expect(permission.status == .authorized)

        client.status = .denied
        await permission.refresh(store: store)
        let denied = presentation(store, permission.status)
        #expect(denied.masterEnabled)
        #expect(!denied.switchesEnabled)
        #expect(!denied.signOutEnabled && !denied.useItUpEnabled && !denied.bankedResetsEnabled)
        let defaults = Preferences(defaults: fixture.defaults)
        #expect(!defaults.signOutNotificationsEnabled && !defaults.useItUpRemindersEnabled && !defaults.bankedResetNotificationsEnabled)
        #expect(denied.callout?.action == "Open System Settings…")
        permission.openSystemSettings()
        #expect(client.openSettingsCount == 1)
        #expect(client.requestCount == 0)

        client.status = .authorized
        await permission.refresh(store: store)
        let granted = presentation(store, permission.status)
        #expect(granted.callout == nil)
        #expect(granted.switchesEnabled)
        #expect(granted.signOutEnabled && granted.useItUpEnabled && granted.bankedResetsEnabled)
    }

    @Test func enablingSignOutsWhileUndecidedRevertsIfThePromptIsDenied() async {
        let fixture = makeFixture()
        let store = fixture.store
        store.setSignOutNotificationsEnabled(false)
        let client = ScriptedNotificationClient(status: .notDetermined, requestOutcome: .denied)
        let permission = PacePermissionModel(client: client)

        await NotificationsSettingsInteractions.setSwitch(.delivery(.signOut), isOn: true, store: store, permission: permission)

        #expect(permission.status == .denied)
        #expect(client.requestCount == 1)
        #expect(!store.signOutNotificationsEnabled)
        #expect(!Preferences(defaults: fixture.defaults).signOutNotificationsEnabled)
        client.status = .authorized
        await permission.refresh(store: store)
        #expect(!store.signOutNotificationsEnabled)
    }

    @Test func masterOffThenOnRevealsThePreviousDeliveryChoices() async {
        let store = makeFixture().store
        store.setPacePraiseEnabled(false)
        store.setUseItUpRemindersEnabled(true)
        store.setBankedResetNotificationsEnabled(true)
        let permission = PacePermissionModel(client: ScriptedNotificationClient(status: .authorized))
        let before = presentation(store, .authorized)

        await NotificationsSettingsInteractions.setSwitch(.master, isOn: false, store: store, permission: permission)
        #expect(presentation(store, permission.status).cards == [.master])
        await NotificationsSettingsInteractions.setSwitch(.master, isOn: true, store: store, permission: permission)
        #expect(presentation(store, permission.status) == before)
    }

    @Test func theInertClientShowsAnInstalledAppExplanationWithoutAnAction() async {
        let store = makeFixture().store
        let permission = PacePermissionModel(client: InertNotificationClient())
        await permission.refresh(store: store)
        let state = presentation(store, permission.status)
        #expect(state.callout == .unavailable)
        #expect(state.callout?.text == "Notifications need the installed Pacemark app.")
        #expect(state.callout?.action == nil)
        #expect(!state.switchesEnabled)
    }

    // MARK: R4, R6, KTD15 rule editing

    @Test func committingALeadTimeEditResortsTheListAndTypingAloneDoesNot() throws {
        let fixture = makeFixture()
        let sixHours = try #require(fixture.store.reminderRules.last)
        #expect(sixHours.unit == .hours)

        // Typing stays in the row's draft: nothing reaches the store until commit.
        let draft = "48"
        #expect(fixture.store.reminderRules == ReminderRules.defaults)

        let committed = ReminderRuleDraft.committed(sixHours, amountText: draft)
        fixture.store.commitReminderRule(committed)
        #expect(fixture.store.reminderRules.map(\.id) == [ReminderRules.defaults[0].id, sixHours.id, ReminderRules.defaults[1].id])
        #expect(fixture.store.reminderRules[1].amount == 48)
    }

    @Test func draftsClampOnCommit() {
        let rule = ReminderRule(amount: 6, unit: .hours, threshold: 25)
        #expect(ReminderRuleDraft.committed(rule, amountText: "0").amount == 1)
        #expect(ReminderRuleDraft.committed(rule, amountText: "49").amount == 48)
        #expect(ReminderRuleDraft.committed(rule, amountText: "").amount == 1)
        #expect(ReminderRuleDraft.committed(rule, amountText: "99999999999999999999").amount == 48)
        #expect(ReminderRuleDraft.committed(rule, amountText: " 12h").amount == 12)
        #expect(ReminderRuleDraft.committed(rule, thresholdText: "150").threshold == 100)
        #expect(ReminderRuleDraft.committed(rule, thresholdText: "0").threshold == 1)
        #expect(ReminderRuleDraft.committed(rule, thresholdText: "").threshold == 1)
        let days = ReminderRule(amount: 1, unit: .days, threshold: 50)
        #expect(ReminderRuleDraft.committed(days, amountText: "31").amount == 30)
        // A commit keeps the row's identity (KTD5: the ID names the row).
        #expect(ReminderRuleDraft.committed(rule, amountText: "3").id == rule.id)
    }

    @Test func steppersMoveByOneLeadUnitAndToTheNextFivePercent() {
        #expect(ReminderRuleDraft.steppedThreshold(25, up: true) == 30)
        #expect(ReminderRuleDraft.steppedThreshold(23, up: true) == 25)
        #expect(ReminderRuleDraft.steppedThreshold(23, up: false) == 20)
        #expect(ReminderRuleDraft.steppedThreshold(5, up: false) == 1)
        #expect(ReminderRuleDraft.steppedThreshold(1, up: true) == 5)
        #expect(ReminderRuleDraft.steppedThreshold(100, up: true) == 100)
        let hours = ReminderRule(amount: 48, unit: .hours, threshold: 25)
        #expect(ReminderRuleDraft.steppedAmount(hours, up: true) == 48)
        #expect(ReminderRuleDraft.steppedAmount(hours, up: false) == 47)
        let oneDay = ReminderRule(amount: 1, unit: .days, threshold: 50)
        #expect(ReminderRuleDraft.steppedAmount(oneDay, up: false) == 1)
    }

    @Test func eachRowNamesItsFieldsAndRemoveButtonForVoiceOver() {
        let first = ReminderRuleDraft.AccessibilityLabels(position: 1)
        let second = ReminderRuleDraft.AccessibilityLabels(position: 2)
        #expect(first.leadTime == "Lead time, reminder 1")
        #expect(first.threshold == "Percent left, reminder 1")
        #expect(first.unit == "Lead time unit, reminder 1")
        #expect(first.remove == "Remove reminder 1")
        #expect(second.remove == "Remove reminder 2")
        let all = [first, second].flatMap {
            [$0.leadTime, $0.leadTimeStepper, $0.unit, $0.threshold, $0.thresholdStepper, $0.remove]
        }
        #expect(Set(all).count == all.count)
    }

    // MARK: Sizing

    /// The `MenuBarPaneSizingTests` guard: a pane that demands height at a zero-width
    /// proposal pushes the split view past the 600pt window floor.
    @Test func theNotificationsPaneDemandsNoMinimumHeight() {
        let fixture = makeFixture()
        let pane = NotificationsSettingsPane(
            store: fixture.store,
            authorization: .denied,
            latenessMinutes: 5,
            onSetSwitch: { _, _ in },
            onOpenSystemSettings: {}
        )
        let minimum = NSHostingController(rootView: pane).sizeThatFits(in: .zero)
        #expect(minimum.height < SettingsView.minimumWindowHeight / 2)
    }
}
