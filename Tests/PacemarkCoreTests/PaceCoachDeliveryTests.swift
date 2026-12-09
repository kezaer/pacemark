import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 package 2, R2: the delivery contract through a real `UsageStore` merge. Proposal →
/// submitted → accepted; recheck at flush; caps reserved on submit and committed on acceptance;
/// coalescing with an injected scheduler; grouping; mute; praise silent.
@MainActor
struct PaceCoachDeliveryTests {
    /// 30%/day from Monday 00:00: red fast is confirmed at hour 32 (e 0.19), so W1 posts there.
    func driveToVeryFast(_ harness: PaceCoachHarness, _ index: Int = 0, account: String = "a", through: Double = 33) async {
        await harness.readSteadily(index, account: account, usedPerDay: 30, from: 0, to: through)
    }

    private func confirmSlowBeforeHalfway(_ harness: PaceCoachHarness, cycle: Double = 0) async {
        let deadline = (cycle + 1) * PaceCoachHarness.week
        for hours in [0.0, 80, 81, 83] {
            await harness.read(at: cycle * 168 + hours) { $0.reading(weeklyUsed: 1, deadline: deadline) }
        }
        #expect(harness.record()?.tier?.confirmed == .red(.slow))
    }

    // P9
    @Test func underPacePostsAtHalfwayOncePerCycleAndSurvivesRelaunch() async {
        let harness = PaceCoachHarness(providerID: .antigravity, production: true) {
            $0.paceWarningsEnabled = false
            $0.useItUpRemindersEnabled = false
        }
        await confirmSlowBeforeHalfway(harness)
        #expect(harness.paceBanners.isEmpty)
        await harness.read(at: 84) { $0.reading(weeklyUsed: 1) }
        #expect(harness.paceBanners.map(\.calloutText) == ["Weekly: 99% left, half the week gone"])
        #expect(harness.record()?.cycleDeliveries[.usingVerySlowly]?.count == 1)
        harness.launch()
        await harness.read(at: 85) { $0.reading(weeklyUsed: 1) }
        #expect(harness.paceBanners.count == 1)
        await confirmSlowBeforeHalfway(harness, cycle: 1)
        await harness.read(at: 252) { $0.reading(weeklyUsed: 1, deadline: 2 * PaceCoachHarness.week) }
        #expect(harness.paceBanners.count == 2)
        #expect(harness.record()?.cycleDeliveries[.usingVerySlowly]?.count == 1)
    }

    @Test func underPaceRechecksTheSwitchMasterAndExclusionAtFlush() async {
        let changes: [(PaceCoachHarness) -> Void] = [
            { $0.store.setNotificationEnabled(.paceUnderPace, false) },
            { $0.store.setNotificationsEnabled(false) },
            { $0.store.setPaceAccount($0.keys[0], included: false) },
        ]
        for change in changes {
            let harness = PaceCoachHarness(extraLabels: ["Work"])
            await confirmSlowBeforeHalfway(harness)
            await harness.read(at: 84) { $0.reading(weeklyUsed: 1) }
            #expect(harness.coach.pendingMembers.map(\.moment) == [.usingVerySlowly])
            change(harness)
            harness.scheduler.runAll()
            await harness.coordinator.waitForPendingPosts()
            await harness.read(at: 85) { $0.reading(weeklyUsed: 1) }
            #expect(harness.coach.pendingMembers.isEmpty)
            #expect(harness.paceBanners.isEmpty)
        }
    }

    @Test func underPaceSkipsRollingWindows() async {
        let harness = PaceCoachHarness()
        for hours in [0.0, 80, 81, 84, 85] {
            await harness.read(at: hours) { $0.reading(weeklyUsed: 1, behavior: .rolling) }
        }
        #expect(harness.paceBanners.isEmpty)
        #expect(harness.record()?.tier == nil)
    }

    @Test func underPaceRechecksTheCurrentTierAtFlush() async {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        await confirmSlowBeforeHalfway(harness)
        await harness.read(at: 84) { $0.reading(weeklyUsed: 1) }
        #expect(harness.coach.pendingMembers.map(\.moment) == [.usingVerySlowly])
        await harness.read(at: 85) { $0.reading(weeklyUsed: 50) }
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.isEmpty)
        #expect(harness.record()?.underPaceDelivered == false)
    }

    @Test func underPaceSharesTheWarningCapAndOnlyCommitsOnAcceptance() async {
        let harness = PaceCoachHarness(accepts: false) { $0.useItUpRemindersEnabled = false }
        await confirmSlowBeforeHalfway(harness)
        for _ in 0..<3 {
            harness.coach.ledger.noteAccepted(.warning, at: harness.clock.now(), calendar: harness.utc)
        }
        await harness.read(at: 84) { $0.reading(weeklyUsed: 1) }
        #expect(harness.paceBanners.isEmpty)
        await harness.read(at: 96) { $0.reading(weeklyUsed: 1) }
        await harness.read(at: 97) { $0.reading(weeklyUsed: 1) }
        #expect(harness.paceBanners.count == 1)
        #expect(harness.record()?.underPaceDelivered == false)
        #expect(harness.coach.ledger.acceptedToday(.warning, now: harness.clock.now(), calendar: harness.utc) == 0)
        harness.poster.setAccepts(true)
        await harness.read(at: 98) { $0.reading(weeklyUsed: 1) }
        #expect(harness.record()?.underPaceDelivered == true)
        #expect(harness.coach.ledger.acceptedToday(.warning, now: harness.clock.now(), calendar: harness.utc) == 1)
    }

    @Test func anEarlierReminderSuppressesUnderPaceForTheCycle() async {
        let harness = PaceCoachHarness()
        harness.store.setReminderRules([.init(amount: 4, unit: .days, threshold: 50)])
        await confirmSlowBeforeHalfway(harness)
        await harness.read(at: 84) { $0.reading(weeklyUsed: 1) }
        #expect(harness.posted.count == 1)
        #expect(harness.posted.first?.identifier.hasPrefix("use-it-up.") == true)
        #expect(harness.record()?.underPaceDelivered == false)
    }

    @Test func aReminderDueOnTheSameReadingTakesPrecedence() async {
        let harness = PaceCoachHarness()
        for hours in [0.0, 95, 96] {
            await harness.read(at: hours) { $0.reading(weeklyUsed: 1) }
        }
        #expect(harness.posted.count == 1)
        #expect(harness.posted.first?.identifier.hasPrefix("use-it-up.") == true)
    }

    @Test func underPaceDefersAnImmediateReminderUntilAfterAcceptanceAndCooldown() async {
        let harness = PaceCoachHarness()
        for hours in [0.0, 94] {
            await harness.read(at: hours) { $0.reading(weeklyUsed: 1) }
        }
        harness.poster.gate.suspendNextFetch()
        await harness.readWithoutSettling(at: 95.5) { $0.reading(weeklyUsed: 1) }
        await harness.poster.gate.waitUntilStarted()
        await harness.readWithoutSettling(at: 96) { $0.reading(weeklyUsed: 1) }
        #expect(harness.posted.map(\.calloutPaceMoment) == [.usingVerySlowly])
        #expect(harness.record()?.underPaceDelivered == false)
        harness.poster.gate.release()
        await harness.coordinator.waitForPendingPosts()
        await harness.read(at: 96.75) { $0.reading(weeklyUsed: 1) }
        #expect(harness.posted.count == 1)
        await harness.read(at: 97) { $0.reading(weeklyUsed: 1) }
        #expect(harness.posted.count == 2)
        #expect(harness.posted.last?.identifier.hasPrefix("use-it-up.") == true)
    }

    @Test func veryFastPostsOnceWithSoundOnThePaceThread() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 60)
        let banners = harness.paceBanners
        #expect(banners.count == 1)
        let banner = try #require(banners.first)
        #expect(banner.title == "ChatGPT Weekly is running out fast")
        #expect(banner.body.hasPrefix("At this rate it runs out in about "))
        #expect(banner.level == .active)
        #expect(banner.threadIdentifier == "pace")
        #expect(harness.record()?.veryFastDeliveries.count == 1)
        // Accepted at hour 32, Monday 08:00 UTC.
        #expect(harness.coach.ledger.caps == PaceCoachCaps(day: "2027-01-04", counts: [.warning: 1]))
    }

    @Test func aHiddenPopoverWindowStillPostsItsPaceWarning() async {
        let harness = PaceCoachHarness()
        let key = AccountKey(providerID: .codex, accountID: .primary)
        harness.store.setPopoverWindowShown(false, for: key, windowID: "weekly")
        await driveToVeryFast(harness)

        #expect(harness.store.hiddenPopoverWindowIDs(for: key) == ["weekly"])
        #expect(harness.paceBanners.map(\.title) == ["ChatGPT Weekly is running out fast"])
    }

    @Test func aRejectedBannerCommitsNothingAndStaysOwed() async throws {
        let harness = PaceCoachHarness(accepts: false)
        await driveToVeryFast(harness)
        #expect(harness.paceBanners.count == 2, "proposed at hour 32 and again at 33 while owed")
        let record = try #require(harness.record())
        #expect(record.veryFastDeliveries.isEmpty)
        #expect(record.owed.map(\.moment) == [.usingVeryFast])
        #expect(harness.coach.ledger.acceptedToday(.warning, now: harness.clock.now(), calendar: harness.utc) == 0)
        harness.poster.setAccepts(true)
        await harness.readSteadily(usedPerDay: 30, from: 34, to: 36)
        #expect(harness.paceBanners.count == 3)
        #expect(harness.record()?.veryFastDeliveries.count == 1)
        #expect(harness.record()?.owed.isEmpty == true)
    }

    @Test func aBannerInFlightIsNotProposedAgain() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 31)
        harness.poster.gate.suspendNextFetch()
        harness.at(hours: 32)
        harness.providers[0].set(harness.reading(weeklyUsed: 32 / 24 * 30))
        await harness.store.refreshAccount(harness.keys[0], origin: .fullRefresh)
        await harness.poster.gate.waitUntilStarted()
        harness.at(hours: 33)
        harness.providers[0].set(harness.reading(weeklyUsed: 33 / 24 * 30))
        await harness.store.refreshAccount(harness.keys[0], origin: .fullRefresh)
        harness.poster.gate.release()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.count == 1)
    }

    @Test func outOfQuotaFiresOncePerCycleAndOutranksVeryFast() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 40)
        #expect(harness.paceBanners.map(\.title) == ["ChatGPT Weekly is running out fast"])
        await harness.read(at: 41) { $0.reading(weeklyUsed: 100, limited: true) }
        await harness.read(at: 42) { $0.reading(weeklyUsed: 100, limited: true) }
        await harness.read(at: 43) { $0.reading(weeklyUsed: 100) }
        let titles = harness.paceBanners.map(\.title)
        #expect(titles == ["ChatGPT Weekly is running out fast", "ChatGPT Weekly: limit reached"])
        // ICU puts a narrow no-break space before "AM".
        #expect(harness.paceBanners.last?.body.spaced == "It resets Sunday at 12:00 AM, in 5 days 7 hours.")
        #expect(harness.record()?.outOfQuotaDelivered == true)
    }

    @Test func zeroLeftWithoutTheLimitFlagSaysReportsZero() async throws {
        let harness = PaceCoachHarness()
        await harness.read(at: 0) { $0.reading(weeklyUsed: 0) }
        await harness.read(at: 20) { $0.reading(weeklyUsed: 100) }
        #expect(harness.paceBanners.map(\.title) == ["ChatGPT Weekly reports 0% left"])
    }

    @Test func aBaselineThatIsAlreadyExhaustedOrRedStaysSilent() async throws {
        let harness = PaceCoachHarness()
        await harness.read(at: 30) { $0.reading(weeklyUsed: 100, limited: true) }
        await harness.read(at: 31) { $0.reading(weeklyUsed: 100, limited: true) }
        let red = PaceCoachHarness()
        await red.readSteadily(usedPerDay: 30, from: 40, to: 50)
        #expect(harness.paceBanners.isEmpty)
        #expect(red.paceBanners.isEmpty)
    }

    @Test func backOnPaceIsSilentAndFiresOncePerRedStint() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 40)
        // Idle at 50% until the even line catches up (green by hour ~70, confirmed an hour later).
        for hours in stride(from: 41.0, through: 90, by: 1) {
            await harness.read(at: hours) { $0.reading(weeklyUsed: 50) }
        }
        let praise = harness.paceBanners.filter { $0.level == .passive }
        #expect(praise.count == 1)
        #expect(praise.first?.title == "ChatGPT Weekly is back on pace")
        #expect(praise.first?.body.hasPrefix("Usage slowed to an even rate.") == true)
        #expect(harness.coach.ledger.acceptedToday(.praise, now: harness.clock.now(), calendar: harness.utc) == 1)
    }

    @Test func praiseIsDeferredWhenAWarningPostsInTheSameWave() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        // Account 0: very fast to hour 40, then idle until it is back on pace at hour 72.
        for hours in stride(from: 0.0, through: 59, by: 1) {
            await harness.read(0, at: hours) { $0.reading("a", weeklyUsed: min(hours, 40) / 24 * 30) }
            harness.scheduler.runAll()
            await harness.coordinator.waitForPendingPosts()
        }
        #expect(harness.paceBanners.count == 1)
        // Account 1 starts on pace at hour 60 and turns very fast by hour 71; nothing flushes.
        for hours in stride(from: 60.0, through: 72, by: 1) {
            await harness.read(0, at: hours) { $0.reading("a", weeklyUsed: 50) }
            await harness.read(1, at: hours) { $0.reading("w", weeklyUsed: 35.7 + (hours - 60) * 2.6) }
        }
        #expect(Set(harness.coach.pendingMembers.map(\.moment)) == [.usingVeryFast, .backOnPace])
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.count == 2)
        #expect(harness.paceBanners.last?.level == .active)
        // The praise stayed owed and goes out with the next wave.
        await harness.read(0, at: 73) { $0.reading("a", weeklyUsed: 50) }
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.count == 3)
        #expect(harness.paceBanners.last?.level == .passive)
    }

    @Test func dailyCapsHoldAcrossAccountsAndResetAtLocalMidnight() async throws {
        let harness = PaceCoachHarness()
        // Monday (hours 24–47): three warnings were already accepted, for other accounts.
        let monday = PaceCoachHarness.start.addingTimeInterval(30 * 3_600)
        for _ in 0..<3 { harness.coach.ledger.noteAccepted(.warning, at: monday, calendar: harness.utc) }
        await driveToVeryFast(harness, through: 47)
        #expect(harness.paceBanners.isEmpty, "the day's three warnings are spent")
        #expect(harness.record()?.owed.map(\.moment) == [.usingVeryFast], "a capped warning stays owed")
        // Tuesday 00:00 local (hour 48) is a new day: the owed W1 posts on the next reading.
        await harness.readSteadily(usedPerDay: 30, from: 48, to: 48)
        #expect(harness.paceBanners.count == 1)
    }

    @Test func capCapacityIsReservedWhileABannerIsInFlight() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        let monday = PaceCoachHarness.start.addingTimeInterval(30 * 3_600)
        for _ in 0..<2 { harness.coach.ledger.noteAccepted(.warning, at: monday, calendar: harness.utc) }
        // Both accounts reach red fast; each wave is flushed by hand.
        for hours in stride(from: 0.0, through: 31, by: 1) {
            for index in 0..<2 {
                await harness.read(index, at: hours) { $0.reading(index == 0 ? "a" : "w", weeklyUsed: hours / 24 * 30) }
            }
        }
        harness.scheduler.runAll()
        harness.poster.gate.suspendNextFetch()
        await harness.readWithoutSettling(0, at: 32) { $0.reading("a", weeklyUsed: 32.0 / 24 * 30) }
        harness.scheduler.runAll()
        await harness.poster.gate.waitUntilStarted()
        await harness.readWithoutSettling(1, at: 32.5) { $0.reading("w", weeklyUsed: 32.5 / 24 * 30) }
        await harness.readWithoutSettling(1, at: 33) { $0.reading("w", weeklyUsed: 33.0 / 24 * 30) }
        harness.scheduler.runAll()
        #expect(harness.paceBanners.count == 1, "the third warning slot is reserved by the banner in flight")
        harness.poster.gate.release()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.coach.ledger.acceptedToday(.warning, now: harness.clock.now(), calendar: harness.utc) == 3)
    }

    @Test func twoTrackedAccountsCoalesceFor45SecondsIntoOneBanner() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        for hours in stride(from: 0.0, through: 32, by: 1) {
            for index in 0..<2 {
                await harness.read(index, at: hours) { $0.reading(index == 0 ? "a" : "w", weeklyUsed: hours / 24 * 30) }
            }
        }
        #expect(harness.paceBanners.isEmpty, "nothing posts before the coalescing window ends")
        #expect(harness.scheduler.delays.allSatisfy { $0 == 45 })
        #expect(harness.coach.pendingMembers.count == 2)
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        let banner = try #require(harness.paceBanners.first)
        #expect(harness.paceBanners.count == 1)
        #expect(banner.title == "2 limits are running out fast")
        #expect(banner.body == "ChatGPT Weekly (Main) runs out in about 2\u{00A0}days and ChatGPT Weekly (Work) runs out in about 2\u{00A0}days.")
        #expect(banner.payload?.limits.count == 2)
    }

    @Test func oneTrackedAccountPostsWithoutWaiting() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 32)
        #expect(harness.scheduler.delays.isEmpty)
        #expect(harness.paceBanners.count == 1)
    }

    @Test func limitsOfOneAccountInOneWaveShareABanner() async throws {
        let harness = PaceCoachHarness { $0.reminderScope = Set(ReminderScope.allCases) }
        await harness.read(at: 0) { $0.reading(weeklyUsed: 0, fiveHourUsed: 0) }
        await harness.read(at: 0.5) { $0.reading(weeklyUsed: 1, fiveHourUsed: 5) }
        // Both limits are exhausted in the same poll.
        await harness.read(at: 1) { $0.reading(weeklyUsed: 100, limited: true, fiveHourUsed: 100) }
        let banner = try #require(harness.paceBanners.first)
        #expect(harness.paceBanners.count == 1)
        #expect(banner.title == "2 limits ran out")
        #expect(banner.body.replacingOccurrences(of: "\u{202F}", with: " ")
            == "ChatGPT: 5h is at its limit until today at 5:00 AM and Weekly is at its limit until Jan 10 at 12:00 AM.")
    }

    @Test func aLoginChangeDuringSubmissionCommitsToTheOriginalOwner() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 31)
        let ownerA = try #require(harness.owner())
        harness.poster.gate.suspendNextFetch()
        harness.at(hours: 32)
        harness.providers[0].set(harness.reading("a", weeklyUsed: 40))
        await harness.store.refreshAccount(harness.keys[0], origin: .fullRefresh)
        await harness.poster.gate.waitUntilStarted()
        // The default login becomes B while A's banner is in flight.
        await harness.readWithoutSettling(at: 32.5) { $0.reading("b", weeklyUsed: 5) }
        let ownerB = try #require(harness.owner())
        #expect(ownerA != ownerB)
        harness.poster.gate.release()
        await harness.coordinator.waitForPendingPosts()
        let recordA = try #require(harness.coach.ledger.record(for: HistorySeriesKey(owner: ownerA, windowID: "weekly")))
        #expect(recordA.veryFastDeliveries.count == 1)
        let recordB = harness.coach.ledger.record(for: HistorySeriesKey(owner: ownerB, windowID: "weekly"))
        #expect(recordB?.veryFastDeliveries.isEmpty == true)
    }

    @Test func aLoginChangeBeforeTheFlushDropsTheProposal() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        for hours in stride(from: 0.0, through: 32, by: 1) {
            await harness.read(0, at: hours) { $0.reading("a", weeklyUsed: hours / 24 * 30) }
        }
        #expect(harness.coach.pendingMembers.count == 1)
        await harness.read(0, at: 32.2) { $0.reading("b", weeklyUsed: 5) }
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.isEmpty)
    }

    @Test func aPreferenceChangeBeforeTheFlushDropsTheProposal() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        for hours in stride(from: 0.0, through: 32, by: 1) {
            await harness.read(0, at: hours) { $0.reading("a", weeklyUsed: hours / 24 * 30) }
        }
        harness.store.setPacePraiseEnabled(false)
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.isEmpty, "proposed under revision 0, flushed under revision 1")
        // Still owed: the next live reading proposes it again under the new revision.
        await harness.read(0, at: 33) { $0.reading("a", weeklyUsed: 33.0 / 24 * 30) }
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.count == 1)
    }

    @Test func turningWarningsOffStopsThem() async throws {
        let harness = PaceCoachHarness { $0.paceWarningsEnabled = false }
        await driveToVeryFast(harness, through: 40)
        #expect(harness.paceBanners.isEmpty)
        #expect(harness.record()?.owed.map(\.moment) == [.usingVeryFast], "decision state is kept while off")
    }

    @Test func anExcludedAccountGetsNoPaceBannersAndNoReminders() async throws {
        let harness = PaceCoachHarness { $0.useItUpRemindersEnabled = true }
        // Excluded once the row is bound to its login (fix round 2, M4: by the login's token).
        await harness.read(at: 0) { $0.reading(weeklyUsed: 0) }
        harness.store.setPaceAccount(harness.keys[0], included: false)
        await harness.readSteadily(usedPerDay: 30, from: 1, to: 40)
        await harness.read(at: 160) { $0.reading(weeklyUsed: 20) }
        #expect(harness.posted.isEmpty)
    }

    @Test func outOfScopeLimitsStaySilent() async throws {
        let harness = PaceCoachHarness { $0.reminderScope = [.billingPeriod] }
        await driveToVeryFast(harness, through: 40)
        #expect(harness.paceBanners.isEmpty)
    }

    @Test func muteUntilResetSilencesTheLimitUntilARefill() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 32)
        let payload = try #require(harness.paceBanners.first?.payload)
        #expect(harness.store.mutePaceLimits(payload.limits) == 1)
        await harness.read(at: 33) { $0.reading(weeklyUsed: 100, limited: true) }
        #expect(harness.paceBanners.count == 1, "W3 is muted")
        // The refill: a week on, the value drops and the deadline moves by one window.
        await harness.read(at: 168.5) { $0.reading(weeklyUsed: 0, deadline: 2 * PaceCoachHarness.week) }
        #expect(harness.record()?.isMuted == false)
        #expect(harness.record()?.mute == nil)
    }

    @Test func aStaleMuteActionIsRefused() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 32)
        let payload = try #require(harness.paceBanners.first?.payload)
        let limit = try #require(payload.limits.first)
        let stale = PaceBannerPayload.Limit(owner: limit.owner, windowID: limit.windowID, cycleIndex: limit.cycleIndex + 1)
        let stranger = PaceBannerPayload.Limit(owner: "t:unknown", windowID: limit.windowID, cycleIndex: limit.cycleIndex)
        #expect(harness.store.mutePaceLimits([stale, stranger]) == 0)
        // After a login change the payload's owner is no longer evaluable.
        await harness.read(at: 33) { $0.reading("b", weeklyUsed: 5) }
        #expect(harness.store.mutePaceLimits(payload.limits) == 0)
    }

    @Test func mutingOneLimitInAPaceBatchLeavesTheOtherLimitAvailable() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        for hours in stride(from: 0.0, through: 32, by: 1) {
            for index in 0..<2 {
                await harness.read(index, at: hours) { $0.reading(index == 0 ? "a" : "w", weeklyUsed: hours / 24 * 30) }
            }
        }
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        let payload = try #require(harness.paceBanners.first?.payload)
        #expect(payload.limits.count == 2)
        let first = try #require(payload.limits.first)
        #expect(harness.store.mutePaceLimits([first]) == 1)
        #expect(harness.store.mutePaceLimits(payload.limits) == 1)
    }

    @Test func praiseExpiresSixHoursAfterItsConfirmingReading() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 40)
        // Idle at 50%: back on pace is confirmed at hour 72 (Wednesday 00:00), when that day's
        // two notes of praise are already spent.
        let wednesday = PaceCoachHarness.start.addingTimeInterval(72 * 3_600)
        for _ in 0..<2 { harness.coach.ledger.noteAccepted(.praise, at: wednesday, calendar: harness.utc) }
        for hours in stride(from: 41.0, through: 73, by: 1) {
            await harness.read(at: hours) { $0.reading(weeklyUsed: 50) }
        }
        #expect(harness.record()?.owed.map(\.moment) == [.backOnPace])
        for hours in stride(from: 74.0, through: 97, by: 1) {
            await harness.read(at: hours) { $0.reading(weeklyUsed: 50) }
        }
        #expect(harness.record()?.owed.isEmpty == true, "expired six hours after hour 72")
        #expect(harness.paceBanners.filter { $0.level == .passive }.isEmpty, "Thursday's cap is free, but the praise expired")
    }

    @Test func anOwedWarningExpiresWhenItsEvidenceIsLost() async throws {
        let harness = PaceCoachHarness()
        let monday = PaceCoachHarness.start.addingTimeInterval(30 * 3_600)
        for _ in 0..<3 { harness.coach.ledger.noteAccepted(.warning, at: monday, calendar: harness.utc) }
        await driveToVeryFast(harness, through: 35)
        #expect(harness.record()?.owed.map(\.moment) == [.usingVeryFast])
        // The Mac sleeps over Monday night: the next reading is after a wake.
        harness.at(hours: 47)
        harness.store.systemDidWake()
        await harness.readSteadily(usedPerDay: 30, from: 48, to: 50)
        #expect(harness.record()?.owed.isEmpty == true)
        #expect(harness.paceBanners.isEmpty, "a warning whose stint continuity was lost is not sent late")
    }

    @Test func anInertPosterCommitsNothing() async throws {
        let harness = PaceCoachHarness(accepts: false)
        await driveToVeryFast(harness, through: 40)
        #expect(harness.record()?.veryFastDeliveries.isEmpty == true)
        #expect(harness.coach.ledger.caps.counts.values.allSatisfy { $0 == 0 })
    }

    @Test func removingTheAccountPurgesItsCoachState() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        for hours in stride(from: 0.0, through: 2, by: 1) {
            await harness.read(1, at: hours) { $0.reading("w", weeklyUsed: hours) }
        }
        let owner = try #require(harness.owner(1))
        #expect(harness.coach.ledger.records.keys.contains { $0.owner == owner })
        await harness.store.removeAccount(harness.keys[1])
        #expect(!harness.coach.ledger.records.keys.contains { $0.owner == owner })
    }

    @Test func decisionStateSurvivesARelaunch() async throws {
        let storage = InMemoryPaceCoachLedgerStorage()
        let harness = PaceCoachHarness(ledgerStorage: storage)
        await driveToVeryFast(harness, through: 32)
        let before = try #require(harness.record())
        harness.launch()
        #expect(harness.record() == before)
        // The same stint does not warn again after the relaunch.
        await harness.readSteadily(usedPerDay: 30, from: 33, to: 36)
        #expect(harness.paceBanners.count == 1)
    }
}
