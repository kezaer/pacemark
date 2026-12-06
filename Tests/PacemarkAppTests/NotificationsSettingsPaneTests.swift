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

    private func makeFixture(defaults: UserDefaults = DemoMemoryDefaults()) -> Fixture {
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

    @Test(arguments: [
        (DemoFixture.MultiAccountScenario.grokBuildBrandX, "X", MenuBarGlyphKind.xSubscription),
        (.grokBuildBrandGrok, "Grok Build", .providerMark(.grok)),
    ])
    func grokSubscriptionPresentationFollowsTheReadingAcrossSurfaces(
        _ sample: (DemoFixture.MultiAccountScenario, String, MenuBarGlyphKind)
    ) async throws {
        let (scenario, name, glyph) = sample
        let fixture = DemoFixture.multiFixture(for: scenario)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let store = UsageStore(providers: fixture.providers, preferences: preferences, accounts: fixture.accounts,
                               now: { DemoFixture.now })
        await store.refreshAll()
        let key = ProviderAccount.builtIn(for: .grok).key
        let presentation = store.subscriptionPresentation(for: .grok)
        let row = try #require(store.summaryCandidates(at: DemoFixture.now).first { $0.key == key })
        #expect(row.provider == presentation)
        #expect(presentation.name == name)
        #expect(presentation.glyph == glyph)
        let accounts = NotificationsPanePresentation.paceAccounts(store)
        #expect(accounts.first { $0.key == key }?.title.hasPrefix("\(name) (") == true)
        #expect(NotificationsPanePresentation.appliesToHelp(providerName: store.subscriptionName(for:)).contains(name))
        let renderer = MenuBarGaugeRenderer(palette: MenuBarPalette(isDarkMenuBar: false), tuning: .defaults)
        let artwork = MenuBarStatusArtwork(store: store, renderer: renderer, presentation: .full, date: DemoFixture.now)
        #expect(artwork.accessibilityLabel.contains("\(name) \(WindowKind.weekly.menuBarTerm)"))
        #expect(store.menuBarMeters.first { $0.sourceAccountKey == key }?.glyph == glyph)
        let event = NotificationContent(identifier: "fixture", threadIdentifier: "fixture", title: "Weekly resets soon",
                                        body: "", target: .init(account: key, windowID: WindowKind.weekly.persistentID))
        let callout = MenuBarCalloutCopy(content: event, accountName: "Main", providerName: store.subscriptionName(for:))
        #expect(callout.text == "\(name) (Main): Weekly resets soon")
        #expect(callout.announcement.hasPrefix("\(name) (Main): "))
        if glyph == .xSubscription {
            #expect(BrandIconImage.image(for: glyph, scheme: .light)?.isTemplate == true)
            #expect(BrandIconImage.image(for: glyph, scheme: .dark)?.isTemplate == true)
        }
    }

    // MARK: R3, R6, R8, R9 default state

    @Test func defaultStateHasDeliveryOnThreeRulesAndNoReset() {
        let fixture = makeFixture()
        let state = presentation(fixture.store)

        #expect(state.useItUpEnabled)
        #expect(state.paceUnderPaceEnabled)
        #expect(state.bankedResetsEnabled)
        #expect(state.showsReminderControls)
        #expect(state.reminderSummary == "3 reminders")
        #expect(fixture.store.reminderRules == ReminderRules.defaults)
        #expect(!state.showsResetToDefaults)
    }

    @Test func masterSwitchHidesDeliveryChoicesAndKeepsTheirValues() {
        let fixture = makeFixture()
        let store = fixture.store
        store.setNotificationEnabled(.paceUnderPace, false)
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
        #expect(!stored.paceUnderPaceEnabled)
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

    @Test(arguments: [
        (5, 5, "All accounts"), (3, 5, "3 of 5 accounts"), (1, 5, "1 of 5 accounts"),
        (0, 5, "None"), (0, 0, "None"),
    ]) func accountSummary(includedCount: Int, accountCount: Int, title: String) {
        #expect(NotificationsPanePresentation.accountsSummary(includedCount: includedCount, accountCount: accountCount) == title)
    }

    @Test func accountCheckboxChangesPersistAndBulkActionsKeepOtherExclusions() {
        let fixture = makeFixture()
        let store = fixture.store
        let claude = AccountKey(providerID: .claude, accountID: .primary)
        let codex = AccountKey(providerID: .codex, accountID: .primary)
        let hidden = AccountKey(providerID: .grok, accountID: .primary)
        store.setPaceAccount(hidden, included: false)

        let pane = NotificationsSettingsPane(store: store, latenessMinutes: 5, callouts: MenuBarCalloutController())
        let picker = pane.accountsPicker
        let claudeToggle = picker.selectionBinding(for: claude)
        let codexToggle = picker.selectionBinding(for: codex)
        #expect(picker.summary == "All accounts")

        claudeToggle.wrappedValue = false
        #expect(picker.summary == "1 of 2 accounts")
        #expect(codexToggle.wrappedValue)
        #expect(!makeFixture(defaults: fixture.defaults).store.isPaceAccountIncluded(claude))

        picker.setAll(false)
        #expect(picker.summary == "None")
        #expect(!codexToggle.wrappedValue)
        #expect(!makeFixture(defaults: fixture.defaults).store.isPaceAccountIncluded(codex))

        picker.setAll(true)
        #expect(picker.summary == "All accounts")
        let reloaded = makeFixture(defaults: fixture.defaults).store
        #expect(reloaded.isPaceAccountIncluded(claude))
        #expect(reloaded.isPaceAccountIncluded(codex))
        #expect(!reloaded.isPaceAccountIncluded(hidden))
    }

    @Test func checkboxPopoverUsesChoiceIDsAndLeavesOtherSelectionsAlone() {
        var selection: Set<Int> = [1, 3]
        let picker = PDSCheckboxPopover(
            "Choices", choices: [.init(id: 1, title: "Work"), .init(id: 2, title: "Work")],
            selection: Binding(get: { selection }, set: { selection = $0 }),
            summary: { "\($0) of \($1)" }
        )

        #expect(picker.summary == "1 of 2")
        picker.selectionBinding(for: 2).wrappedValue = true
        #expect(selection == [1, 2, 3])
        picker.setAll(false)
        #expect(selection == [3])
        picker.setAll(true)
        #expect(selection == [1, 2, 3])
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

    // P7: the same proposal moves the heading and the threshold control together.
    @Test(arguments: [CGFloat(1), 2], [CGFloat(1), 1.3])
    func reminderTracksFitSettingsAndSwitchAtTheDevicePixel(scale: CGFloat, textScale: CGFloat) throws {
        let columns = ReminderEditorFit.columns(scale: scale, textScale: textScale)
        let breakpoint = columns.minimumWidth(for: .inline)
        for step in [-1, 0, 1] {
            let plan = columns.resolve(width: breakpoint + CGFloat(step) / scale)
            let lead = try #require(plan[.lead])
            let threshold = try #require(plan[.threshold])
            #expect(plan.hasStackedTracks == (step < 0))
            #expect(threshold.x == (step < 0 ? lead.x : lead.width + columns.spacing))
            #expect(threshold.x + threshold.width <= plan.width)
        }
        for width in [SettingsView.minimumWindowWidth, SettingsView.windowWidth] {
            // Settings sidebar, pane padding, and card padding precede the disclosure's well.
            let available = width - 216 - PDS.Metrics.dividerSlot - 2 * PDS.Space.xl
                - 2 * PDS.Metrics.cardHorizontalInset - PDS.Space.l - ReminderEditorFit.removeTrackWidth
            #expect(columns.resolve(width: available).width <= available)
        }
    }

    @Test func repeatAccountNamesUseDistinctHomesAndKeepTheirFullText() throws {
        let first = try #require(CanonicalHomePath(trustedCanonical: "/fixture/team-alpha/codex"))
        let second = try #require(CanonicalHomePath(trustedCanonical: "/fixture/team-beta/codex"))
        let email = "personal.long-demo-name-with-workspace-suffix@example.test"
        let accounts = [
            ProviderAccount(borrowing: .init(path: first, source: .t3Instance(instanceID: "one", displayName: "200")),
                            providerID: .codex, label: "200"),
            ProviderAccount(borrowing: .init(path: second, source: .t3Instance(instanceID: "two", displayName: "200")),
                            providerID: .codex, label: "200"),
            ProviderAccount(id: .init("claude-one"), providerID: .claude, label: email),
            ProviderAccount(id: .init("claude-two"), providerID: .claude, label: email),
        ]
        let choices = NotificationsPanePresentation.accountChoices(accounts, name: \.label)
        #expect(choices.map(\.key) == accounts.map(\.key))
        #expect(Set(choices.map(\.title)).count == accounts.count)
        #expect(choices[0].title == "Codex (200) · T3 Code: /fixture/team-alpha/codex")
        #expect(choices[1].title == "Codex (200) · T3 Code: /fixture/team-beta/codex")
        #expect(choices[2...].allSatisfy { $0.title.contains(email) })
    }

    // P17: cap rail and final control box use the same inset as the card's sides.
    @Test(arguments: [CGFloat(1), 2]) func activityCardOpticalInsets(scale: CGFloat) {
        let rhythm = NotificationCardFit.accountActivity
        let header = NotificationCardFit.header
        let top = (rhythm.headerHeight - header.height) / 2 + header.top
        let bottom = rhythm.bottomInset + NotificationCardFit.controlRow.bottomClearance
        #expect(abs(top - PDS.Metrics.cardHorizontalInset) <= 1 / scale)
        #expect(abs(bottom - PDS.Metrics.cardHorizontalInset) <= 1 / scale)
        #expect(abs(top - bottom) <= 1 / scale)
    }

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
