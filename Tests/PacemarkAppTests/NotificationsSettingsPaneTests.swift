import AppKit
import Foundation
import SwiftUI
import Testing
import PacemarkCore
@testable import Pacemark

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
        lateness: Int = 5
    ) -> NotificationsPanePresentation {
        NotificationsPanePresentation(store: store, latenessMinutes: lateness)
    }

    // MARK: R3, R6, R8, R9 default state

    @Test func defaultStateHasDeliveryOnThreeRulesAndNoReset() {
        let fixture = makeFixture()
        let state = presentation(fixture.store)

        #expect(state.useItUpEnabled)
        #expect(state.bankedResetsEnabled)
        #expect(state.showsReminderControls)
        #expect(state.reminderSummary == "3 reminders")
        #expect(fixture.store.reminderRules == ReminderRules.defaults)
        #expect(!state.showsResetToDefaults)
    }

    @Test func masterSwitchHidesDeliveryChoicesAndKeepsTheirValues() {
        let fixture = makeFixture()
        let store = fixture.store
        store.setPacePraiseEnabled(false)
        let enabled = presentation(store)
        #expect(enabled.cards == [.master, .accountActivity, .pace, .codex])
        #expect(enabled.showsReminderControls)
        #expect(enabled.showsScopeControls)
        #expect(enabled.showsAccountControls)

        store.setNotificationsEnabled(false)
        let disabled = presentation(store)
        #expect(disabled.cards == [.master])
        #expect(!disabled.showsReminderControls)
        #expect(!disabled.showsScopeControls)
        #expect(!disabled.showsAccountControls)
        let stored = Preferences(defaults: fixture.defaults)
        #expect(!stored.notificationsEnabled)
        #expect(stored.signOutNotificationsEnabled)
        #expect(stored.paceWarningsEnabled)
        #expect(!stored.pacePraiseEnabled)
        #expect(stored.useItUpRemindersEnabled)
        #expect(stored.bankedResetNotificationsEnabled)

        store.setNotificationsEnabled(true)
        #expect(presentation(store) == enabled)
    }

    @Test func addingARuleShowsResetAndResettingRestoresTheDefaultsAndHidesIt() {
        let fixture = makeFixture()
        fixture.store.addReminderRule()
        fixture.store.setReminderScope([.weekly, .billingPeriod, .fiveHour])
        #expect(fixture.store.reminderRules.count == 4)
        #expect(presentation(fixture.store).showsResetToDefaults)

        fixture.store.resetReminderSettingsToDefaults()
        #expect(fixture.store.reminderRules == ReminderRules.defaults)
        #expect(fixture.store.reminderScope == ReminderScope.defaults)
        #expect(!presentation(fixture.store).showsResetToDefaults)
    }

    @Test func removingEveryRuleShowsTheEmptyHelpLineAndTheSwitchStaysOn() {
        let fixture = makeFixture()
        for rule in fixture.store.reminderRules {
            fixture.store.removeReminderRule(id: rule.id)
        }

        let state = presentation(fixture.store)
        #expect(fixture.store.reminderRules.isEmpty)
        #expect(fixture.store.useItUpRemindersEnabled)
        #expect(state.showsReminderControls)
        #expect(state.rulesHelp == NotificationsPanePresentation.rulesHelpEmpty)
    }

    @Test func rulesHelpQuotesTheLatenessFigure() {
        let fixture = makeFixture()
        // R9: the figure is whatever the root binds from the slowest lane.
        #expect(presentation(fixture.store, lateness: 12).rulesHelp
            .hasSuffix("can land up to 12\u{00A0}minutes late."))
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
            latenessMinutes: 5,
            callouts: MenuBarCalloutController()
        )
        let minimum = NSHostingController(rootView: pane).sizeThatFits(in: .zero)
        #expect(minimum.height < SettingsView.minimumWindowHeight / 2)
    }
}
