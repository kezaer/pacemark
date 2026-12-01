import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 package 2, R9: activation and migration, the permission switches, the merged-away
/// rule and the recent-rate hint (R6).
@MainActor
struct PaceCoachActivationTests {
    // MARK: Activation (R9, `paceCoachMigration.v1`)

    @Test func aNewInstallActivatesWithEveryPaceSwitchOn() {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        #expect(!preferences.isPaceCoachActivated)
        #expect(preferences.activatePaceCoach())
        #expect(preferences.isPaceCoachActivated)
        #expect(defaults.object(forKey: "paceWarningsEnabled") as? Bool == true)
        #expect(defaults.object(forKey: "pacePraiseEnabled") as? Bool == true)
        #expect(preferences.useItUpRemindersEnabled && preferences.bankedResetNotificationsEnabled)
        #expect(defaults.object(forKey: "useItUpRemindersEnabled") == nil)
        #expect(defaults.object(forKey: "bankedResetNotificationsEnabled") == nil)
        #expect(!preferences.activatePaceCoach(), "activation runs once")
    }

    @Test func anUpgraderKeepsExplicitOffsAndItsReminderSettings() {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        preferences.pacePraiseEnabled = false
        preferences.useItUpRemindersEnabled = false
        preferences.bankedResetNotificationsEnabled = false
        let rules = [ReminderRule(amount: 3, unit: .hours, threshold: 40)]
        preferences.reminderRules = rules
        preferences.reminderScope = [.fiveHour]
        preferences.activatePaceCoach()
        #expect(preferences.paceWarningsEnabled)
        #expect(!preferences.pacePraiseEnabled)
        #expect(!preferences.useItUpRemindersEnabled)
        #expect(!preferences.bankedResetNotificationsEnabled)
        #expect(preferences.reminderRules == rules)
        #expect(preferences.reminderScope == [.fiveHour])
    }

    @Test func theStoreActivatesTheCoachAtLaunch() {
        let defaults = DemoMemoryDefaults()
        let store = UsageStore(providers: [], preferences: Preferences(defaults: defaults))
        #expect(store.paceWarningsEnabled && store.pacePraiseEnabled)
        #expect(Preferences(defaults: defaults).isPaceCoachActivated)
    }

    @Test func theFirstActivationBaselinesExistingStatesSilently() async {
        // An upgrader whose weekly limit is already red fast and another already exhausted.
        let harness = PaceCoachHarness()
        await harness.readSteadily(usedPerDay: 30, from: 40, to: 50)
        let exhausted = PaceCoachHarness()
        await exhausted.read(at: 40) { $0.reading(weeklyUsed: 100, limited: true) }
        await exhausted.read(at: 41) { $0.reading(weeklyUsed: 100, limited: true) }
        #expect(harness.paceBanners.isEmpty && exhausted.paceBanners.isEmpty)
    }

    // MARK: Permission (R9)

    @Test func aDenialRemembersActiveDeliveryChoicesAcrossRelaunch() {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        preferences.alertStyle = .macOS
        preferences.pacePraiseEnabled = false
        let store = UsageStore(providers: [], preferences: preferences)
        store.suspendNotificationsForDenial()
        store.suspendNotificationsForDenial()
        #expect(UsageStore.NotificationPreference.allCases.allSatisfy { !store.isNotificationEnabled($0) })
        // Relaunch: still off, and the suspension is remembered.
        let relaunched = UsageStore(providers: [], preferences: Preferences(defaults: defaults))
        #expect(UsageStore.NotificationPreference.allCases.allSatisfy { !relaunched.isNotificationEnabled($0) })
        #expect(relaunched.restoreNotificationsAfterGrant())
        #expect(relaunched.paceWarningsEnabled)
        #expect(relaunched.signOutNotificationsEnabled)
        #expect(relaunched.useItUpRemindersEnabled)
        #expect(relaunched.bankedResetNotificationsEnabled)
        #expect(!relaunched.pacePraiseEnabled, "praise was off before the denial")
        #expect(!relaunched.restoreNotificationsAfterGrant(), "restored once")
    }

    @Test func thePermissionRowIsHandledOnce() {
        let defaults = DemoMemoryDefaults()
        let store = UsageStore(providers: [], preferences: Preferences(defaults: defaults))
        #expect(!store.pacePermissionRowHandled)
        store.markPacePermissionRowHandled()
        #expect(UsageStore(providers: [], preferences: Preferences(defaults: defaults)).pacePermissionRowHandled)
    }

    @Test func everyPaceSettingBumpsTheRevision() {
        let store = UsageStore(providers: [], preferences: Preferences(defaults: DemoMemoryDefaults()))
        var last = store.pacePreferenceRevision
        func bumped() -> Bool {
            defer { last = store.pacePreferenceRevision }
            return store.pacePreferenceRevision != last
        }
        store.setPaceWarningsEnabled(false)
        #expect(bumped())
        store.setPacePraiseEnabled(false)
        #expect(bumped())
        store.setReminderScope([.fiveHour])
        #expect(bumped())
        store.setPaceAccount(AccountKey(providerID: .codex, accountID: .primary), included: false)
        #expect(bumped())
        store.setPaceTolerance(PaceTolerance(greenLimit: 5, yellowLimit: 15))
        #expect(bumped())
        store.setPaceTolerance(PaceTolerance(greenLimit: 5, yellowLimit: 15))
        #expect(!bumped(), "no change, no bump")
    }

    // MARK: Merged-away rows (fix round 7)

    /// The built-in reads "gmail" too once the default login moves there, so the one-row merge
    /// shows "Account 2" and hides the built-in. Both record; only the shown row is evaluated.
    @Test func aMergedAwayRowRecordsButIsNeverEvaluated() async throws {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        let extra = rig.extras[0]
        extra.set(rig.reading("gmail", weeklyUsed: 31))
        await rig.read(rig.reading("work", weeklyUsed: 90))
        rig.advance(120)
        await rig.read(rig.reading("gmail", weeklyUsed: 32))
        #expect(rig.store.displayProjection(for: .codex).mergeMap == [rig.key: extra.accountKey])
        // Very fast on both rows for a day and a half: only the shown row may warn.
        for step in 1...36 {
            rig.advance(3_600)
            let used = min(100, 32 + Double(step) * 1.6)
            extra.set(rig.reading("gmail", weeklyUsed: used))
            await rig.read(rig.reading("gmail", weeklyUsed: used))
        }
        let builtInOwner = try #require(rig.store.historyOwner(for: rig.key))
        let shownOwner = try #require(rig.store.historyOwner(for: extra.accountKey))
        let records = rig.coordinator.paceCoach.ledger.records
        #expect(!records.keys.contains { $0.owner == builtInOwner }, "the merged-away row was never evaluated")
        #expect(records.keys.contains { $0.owner == shownOwner })
        #expect(rig.series()?.totalLivePolls ?? 0 > 30, "it still records its own readings")
        let pace = rig.poster.posted.filter { $0.threadIdentifier == "pace" }
        #expect(pace.count <= 1)
        #expect(pace.allSatisfy { $0.title.contains("Account 2") || !$0.title.contains("(") })
        #expect(rig.coordinator.paceCoach.liveState?().owners[rig.key] == nil)
    }

    // MARK: Recent-rate hint (R6)

    @Test func theHintUsesTheLastHourOrTheCycleAverage() async {
        let harness = PaceCoachHarness()
        // 30%/day, hourly: the last 24 hours on a weekly window need 6 polls and 5 quanta.
        await harness.readSteadily(usedPerDay: 30, from: 0, to: 30)
        let window = harness.store.snapshot(for: harness.keys[0]).windows[0]
        #expect(harness.store.recentRateHint(for: harness.keys[0], window: window) == "30% used over the last 24 hours")
        // Hours 1–20 only: the trailing day is not covered yet, so the basis is since reset.
        let early = PaceCoachHarness()
        await early.readSteadily(usedPerDay: 30, from: 0, to: 20)
        let earlyWindow = early.store.snapshot(for: early.keys[0]).windows[0]
        #expect(early.store.recentRateHint(for: early.keys[0], window: earlyWindow) == "Averaging 30% a day since reset")
    }

    @Test func theHintNeedsEnoughMovementAndKnownResolution() async {
        let harness = PaceCoachHarness()
        // 3%/day (whole-percent source): 3 points over 24 hours is under 5 quanta.
        await harness.readSteadily(usedPerDay: 3, from: 0, to: 30)
        let window = harness.store.snapshot(for: harness.keys[0]).windows[0]
        #expect(harness.store.recentRateHint(for: harness.keys[0], window: window)?.hasSuffix("since reset") == true)
    }

    @Test func aRollingWindowGetsNoHint() {
        let now = Date(timeIntervalSince1970: 1_798_934_400)
        var series = HistorySeries(
            owner: HistoryOwner(raw: "t:r"), windowID: "fiveHour",
            cycle: HistoryCycle(deadline: now.historySeconds + 3_600, duration: 5 * 3_600, firstObserved: now.historySeconds - 7_200,
                                start: .firstObservation, behavior: .rolling, precision: .exact)
        )
        series.tail = [HistoryPlateau(firstSeen: now.historySeconds - 60, lastSeen: now.historySeconds, tenths: 300,
                                      livePolls: 2, afterGap: false, limited: false)]
        #expect(PaceRecentRate.hint(for: series, now: now) == nil)
        let window = UsageWindow(kind: .fiveHour, utilization: 30, resetSchedule: .scheduled(now), behavior: .rolling)
        let store = UsageStore(providers: [], preferences: Preferences(defaults: DemoMemoryDefaults()))
        store.recentRateHints = [AccountKey(providerID: .opencode, accountID: .primary): ["fiveHour": "x"]]
        #expect(store.recentRateHint(for: AccountKey(providerID: .opencode, accountID: .primary), window: window) == nil)
    }

    @Test func forgetHistoryClearsTheHints() async {
        let harness = PaceCoachHarness()
        await harness.readSteadily(usedPerDay: 30, from: 0, to: 30)
        #expect(!harness.store.recentRateHints.isEmpty)
        _ = await harness.store.forgetUsageHistory()
        #expect(harness.store.recentRateHints.isEmpty)
    }
}
