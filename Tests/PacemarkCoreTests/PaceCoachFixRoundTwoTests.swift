import Foundation
import Testing
@testable import PacemarkCore

/// PR #11 fix round 2 (P3-P4-pkg2-fix-round-2.md). Each test fails on 0a5383c.
@MainActor
@Suite(.serialized)
struct PaceCoachFixRoundTwoTests {
    let start = PaceCoachHarness.start
    let week: TimeInterval = 7 * 86_400

    // MARK: H1 the flush recomputes the moment against the current reading and clock

    @Test func aQueuedOutOfQuotaIsDroppedAfterAnUnattributableReadingWithQuotaLeft() async {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        await harness.read(0, at: 0) { $0.reading("a", weeklyUsed: 0) }
        await harness.read(0, at: 20) { $0.reading("a", weeklyUsed: 100, limited: true) }
        #expect(harness.coach.pendingMembers.map(\.moment) == [.outOfQuotaEarly])
        // A live 10%-used reading that names no login: not recorded, so nothing advanced.
        await harness.read(0, at: 20.005) { $0.reading("a", weeklyUsed: 10, identity: .some(nil)) }
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.isEmpty)
    }

    @Test func aQueuedOutOfQuotaIsDroppedWhenTheWaitCrossesNinetyPercent() async {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        await harness.read(0, at: 150) { $0.reading("a", weeklyUsed: 80) }
        // e = 0.89995 at hour 151.19: still early enough when proposed.
        await harness.read(0, at: 151.19) { $0.reading("a", weeklyUsed: 100, limited: true) }
        #expect(harness.coach.pendingMembers.map(\.moment) == [.outOfQuotaEarly])
        harness.at(hours: 151.21)
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.isEmpty, "e passed 0.90 during the coalescing wait")
    }

    @Test func theCopyIsWrittenFromTheCurrentReadingAtFlush() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        await harness.readSteadily(0, account: "a", usedPerDay: 30, from: 0, to: 32)
        // A later live reading that did not change the owed moment (still very fast).
        harness.at(hours: 32.01)
        harness.providers[0].set(harness.reading("a", weeklyUsed: 45))
        await harness.store.refreshAccount(harness.keys[0], origin: .fullRefresh)
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        let body = try #require(harness.paceBanners.first?.body)
        // 45% used at e = 0.19 runs out in about 1d 15h; the proposal's 40% would say ~2d.
        #expect(body.spaced.hasPrefix("At this rate it runs out in about 1 day 15 hours"))
    }

    // MARK: H2 cycle identity is the deadline, not the history series

    @Test func forgettingHistoryDoesNotStartANewQuotaCycle() async {
        let harness = PaceCoachHarness()
        await harness.read(at: 0) { $0.reading(weeklyUsed: 0) }
        await harness.read(at: 20) { $0.reading(weeklyUsed: 100, limited: true) }
        #expect(harness.paceBanners.count == 1)
        _ = await harness.store.forgetUsageHistory()
        await harness.read(at: 21) { $0.reading(weeklyUsed: 99) }
        await harness.read(at: 22) { $0.reading(weeklyUsed: 100, limited: true) }
        #expect(harness.paceBanners.count == 1, "the same deadline is the same cycle")
    }

    @Test func aHiddenRefillRecordedThenCorrectedLiftsTheMuteOnce() {
        let deadline = start.addingTimeInterval(week)
        var record = PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                          duration: week, now: start)
        record.cycleDeadline = deadline
        record.outOfQuotaDelivered = true
        record.mute = PaceCoachMute(cycleIndex: 0, deadline: deadline, mutedAt: start)
        // Fix round 3 (H2): the recorder's refill, then its correction 24 hours later.
        let refill = deadline.addingTimeInterval(week)
        PaceCoachRules.observeHidden(&record, reading: PaceCoachReading(
            observedAt: start.addingTimeInterval(week + 600), usedPercent: 2, deadline: refill, duration: week, newCycle: .refill))
        PaceCoachRules.observeHidden(&record, reading: PaceCoachReading(
            observedAt: start.addingTimeInterval(week + 1_200), usedPercent: 2, deadline: refill.addingTimeInterval(86_400),
            duration: week, newCycle: .unknown))
        #expect(!record.isMuted)
        #expect(record.cycleIndex == 1, "the correction is not another cycle")
        #expect(!record.outOfQuotaDelivered, "W3 is armed again for the new cycle")
        // A deadline that moved on by a week with no recorded refill never lifts a mute.
        var unknown = PaceCoachLimitRecord(key: record.key, duration: week, now: start)
        unknown.cycleDeadline = deadline
        unknown.mute = PaceCoachMute(cycleIndex: 0, deadline: deadline, mutedAt: start)
        PaceCoachRules.reconcile(&unknown, deadline: deadline.addingTimeInterval(week), duration: week, precision: .exact,
                                 sawExhaustion: false)
        #expect(unknown.isMuted && unknown.cycleIndex == 1)
    }

    @Test func aCorrectionIsNotANewCycleForTheCoach() {
        var record = PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                          duration: week, now: start)
        PaceCoachRules.advance(&record, with: PaceCoachReading(observedAt: start.addingTimeInterval(3_600), usedPercent: 10,
                                                               deadline: start.addingTimeInterval(week), duration: week),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        record.outOfQuotaDelivered = true
        PaceCoachRules.advance(&record, with: PaceCoachReading(observedAt: start.addingTimeInterval(7_200), usedPercent: 11,
                                                               deadline: start.addingTimeInterval(week + 3 * 3_600),
                                                               duration: week, newCycle: .unknown),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(record.cycleIndex == 0 && record.outOfQuotaDelivered)
        #expect(record.cycleDeadline == start.addingTimeInterval(week + 3 * 3_600))
    }

    // MARK: H3 cooldown origin and recheck

    @Test func aRejectedFirstVeryFastFreesTheSecondWithoutAnotherPoll() async {
        let harness = PaceCoachHarness()
        await harness.read(at: 0) { $0.reading(weeklyUsed: 0) }
        await harness.read(at: 17) { $0.reading(weeklyUsed: 30.3) }
        harness.poster.gate.suspendNextFetch()
        await harness.readWithoutSettling(at: 18) { $0.reading(weeklyUsed: 30.9) }
        await harness.poster.gate.waitUntilStarted()
        for hours in stride(from: 19.0, through: 40, by: 1) {
            await harness.readWithoutSettling(at: hours) { $0.reading(weeklyUsed: 30.9) }
        }
        await harness.readWithoutSettling(at: 40.5) { $0.reading(weeklyUsed: 60) }
        await harness.readWithoutSettling(at: 41) { $0.reading(weeklyUsed: 60) }
        let veryFast = { harness.poster.posted.filter { $0.title.hasSuffix("running out fast") }.count }
        #expect(veryFast() == 1)
        harness.poster.setAccepts(false)
        harness.poster.gate.release()
        await harness.coordinator.waitForPendingPosts()
        #expect(veryFast() == 2, "the held-back W1 is submitted as soon as the first is rejected")
    }

    // MARK: H4 hints are owner-checked on read

    @Test func aHintComputedForAnotherOwnerIsNeverShown() async throws {
        let harness = PaceCoachHarness()
        await harness.readSteadily(usedPerDay: 30, from: 0, to: 30)
        let key = harness.keys[0]
        let window = try #require(harness.store.snapshot(for: key).windows.first)
        #expect(harness.store.recentRateHint(for: key, window: window) != nil)
        harness.store.recentRateHintOwners[key] = HistoryOwner(raw: "t:someone-else")
        #expect(harness.store.recentRateHint(for: key, window: window) == nil)
        #expect(harness.store.validRecentRateHints[key] == nil)
    }

    @Test func aLiveMergeUnderAnotherOwnerDropsTheCachedHints() async {
        let harness = PaceCoachHarness()
        await harness.readSteadily(usedPerDay: 30, from: 0, to: 30)
        harness.store.recentRateHintOwners[harness.keys[0]] = HistoryOwner(raw: "t:old")
        harness.store.invalidateRecentRateHintsIfOwnerChanged(for: harness.keys[0])
        #expect(harness.store.recentRateHints[harness.keys[0]] == nil)
    }

    // MARK: M1 lifetimes in member ids

    /// M1, revised in fix round 4: member ids carry the record lifetime, and a delivered banner
    /// from an earlier lifetime of the same owner and window is stale (its record no longer
    /// exists), so the sweep removes it.
    @Test func aBannerFromAnEarlierLifetimeIsSweptAsStale() async throws {
        let poster = RecordingNotificationPoster()
        let coach = PaceCoachCoordinator(poster: poster)
        let owner = HistoryOwner(raw: "key:abc")
        coach.ledger.update(PaceCoachLimitRecord(key: HistorySeriesKey(owner: owner, windowID: "weekly"),
                                                 duration: week, now: start, lifetime: "new"))
        let old = PaceCoachContent.sampleMember(.usingVeryFast, now: start, owner: owner.raw)
        #expect(old.id.contains(".sample."), "the id carries the lifetime")
        let content = try #require(PaceCoachContent.banner([old], now: start))
        #expect(await poster.post(content))
        coach.reconcileQueuedPaceCallouts()
        await coach.waitForPendingPosts()
        #expect(poster.withdrawn == [content.identifier])
    }

    // MARK: M2 forward compatibility on save

    @Test func unknownCategoriesAndMomentsSurviveASave() throws {
        let storage = InMemoryPaceCoachLedgerStorage()
        let seed = PaceCoachLedger(storage: storage)
        seed.update(PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                         duration: week, now: start))
        let data = try #require(storage.read())
        var json = try #require(String(data: data, encoding: .utf8))
        json = json.replacingOccurrences(of: #""deliveries":{}"#, with: #""deliveries":{"F1":[0]}"#)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let today = PaceCoachCaps.dayKey(for: start, calendar: utc)
        json = json.replacingOccurrences(of: #""caps":{"counts":{},"day":"""#, with: #""caps":{"counts":{"info2":1},"day":"\#(today)""#)
        json = json.replacingOccurrences(of: #""caps":{"day":"","counts":{}}"#, with: #""caps":{"day":"\#(today)","counts":{"info2":1}}"#)
        #expect(json.contains("info2"))
        storage.write(Data(json.utf8))
        let ledger = PaceCoachLedger(storage: storage)
        ledger.noteAccepted(.warning, at: start, calendar: utc)
        let savedData = try #require(storage.read())
        let saved = try #require(String(data: savedData, encoding: .utf8))
        #expect(saved.contains(#""F1""#))
        #expect(saved.contains("info2"), "an unknown category of the same day is kept")
    }

    @Test func aMalformedCapsFieldNeitherHidesRecordsNorLocksTheLedger() throws {
        let storage = InMemoryPaceCoachLedgerStorage()
        let seed = PaceCoachLedger(storage: storage)
        seed.update(PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                         duration: week, now: start))
        let data = try #require(storage.read())
        var json = try #require(String(data: data, encoding: .utf8))
        json = json.replacingOccurrences(of: #""caps":{"#, with: #""caps":{"day":7,"#)
        storage.write(Data(json.utf8))
        let ledger = PaceCoachLedger(storage: storage)
        #expect(!ledger.isReadOnly)
        #expect(ledger.records.count == 1)
    }

    // MARK: M3 ever exhausted this cycle

    @Test func aSameCycleUnhideKeepsTheCyclesExhaustion() {
        let deadline = start.addingTimeInterval(week)
        var record = PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                          duration: week, now: start)
        PaceCoachRules.advance(&record, with: PaceCoachReading(observedAt: start.addingTimeInterval(3_600), usedPercent: 20,
                                                               deadline: deadline, duration: week),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        PaceCoachRules.advance(&record, with: PaceCoachReading(observedAt: start.addingTimeInterval(7_200), usedPercent: 100,
                                                               deadline: deadline, duration: week),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(record.exhaustedThisCycle)
        PaceCoachRules.reconcile(&record, deadline: deadline, duration: week, precision: .exact, sawExhaustion: false)
        // After the unhide the source reads 99%: the baseline alone would not know the cycle ran out.
        PaceCoachRules.advance(&record, with: PaceCoachReading(observedAt: start.addingTimeInterval(10_800), usedPercent: 99,
                                                               deadline: deadline, duration: week),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(record.tier?.exhaustionObserved == true, "the rebaselined state still knows the cycle ran out")
        var hidden = PaceCoachLimitRecord(key: record.key, duration: week, now: start)
        hidden.cycleDeadline = deadline
        PaceCoachRules.reconcile(&hidden, deadline: deadline, duration: week, precision: .exact, sawExhaustion: true)
        #expect(hidden.exhaustedThisCycle, "from the history summary")
    }

    // MARK: M4 exclusions by login

    @Test func togglingEitherVisibleRowPersistsAnExclusionForTheirSharedLogin() async throws {
        let rig = DefaultLoginRig(extraLabels: ["Work", "Studio"])
        for extra in rig.extras { extra.set(rig.reading("shared")) }
        await rig.read(rig.reading("personal"))

        let keys = rig.store.paceSelectableAccounts.map(\.key)
        let sharedKeys = rig.extras.map(\.accountKey)
        try #require(sharedKeys.allSatisfy(keys.contains))
        let token = try #require(rig.store.paceAccountTokens(for: sharedKeys[0]).first)
        try #require(rig.store.paceAccountTokens(for: sharedKeys[1]) == [token])

        for key in sharedKeys {
            let included = Set(keys.filter(rig.store.isPaceAccountIncluded))
            rig.store.setPaceAccountSelection(included.subtracting([key]), among: keys)
            #expect(Preferences(defaults: rig.defaults).paceExcludedAccounts == [token])
            #expect(sharedKeys.allSatisfy { !rig.store.isPaceAccountIncluded($0) })

            let remaining = Set(keys.filter(rig.store.isPaceAccountIncluded))
            rig.store.setPaceAccountSelection(remaining.union([key]), among: keys)
            #expect(Preferences(defaults: rig.defaults).paceExcludedAccounts.isEmpty)
            #expect(sharedKeys.allSatisfy(rig.store.isPaceAccountIncluded))
        }
    }

    @Test func anExclusionOfAnUnboundRowDoesNotReachItsLaterLogin() async {
        let harness = PaceCoachHarness()
        harness.store.setPaceAccount(harness.keys[0], included: false)
        #expect(!harness.store.isPaceAccountIncluded(harness.keys[0]))
        await harness.read(at: 0) { $0.reading("a", weeklyUsed: 0) }
        #expect(harness.store.isPaceAccountIncluded(harness.keys[0]))
    }

    @Test func theFirstBuildsSavedExclusionsAreMigrated() async throws {
        let harness = PaceCoachHarness()
        await harness.read(at: 0) { $0.reading("a", weeklyUsed: 0) }
        let legacy = try JSONEncoder().encode([harness.keys[0]])
        harness.defaults.set(legacy, forKey: "paceExcludedAccounts.v1")
        harness.launch()
        #expect(!harness.store.isPaceAccountIncluded(harness.keys[0]))
        #expect(harness.store.paceExcludedAccounts.allSatisfy { $0.hasPrefix("id:codex:") })
    }

    @Test func aDetachedSlotUsesItsRowKey() async {
        let harness = PaceCoachHarness()
        await harness.read(at: 0) { $0.reading("a", weeklyUsed: 0) }
        #expect(harness.store.paceAccountTokens(for: harness.keys[0]).first?.hasPrefix("id:") == true)
        await harness.read(at: 1) { $0.reading("a", weeklyUsed: 0, identity: .some(.absent)) }
        if harness.store.defaultLoginState?.slot(for: harness.keys[0])?.phase == .detached {
            #expect(harness.store.paceAccountTokens(for: harness.keys[0]) == ["key:codex/primary"])
        }
    }

    // MARK: M6 durable withdrawal

    func groupedBanner(_ harness: PaceCoachHarness) async throws -> NotificationContent {
        for hours in stride(from: 0.0, through: 32, by: 1) {
            for index in 0..<2 {
                await harness.read(index, at: hours) { $0.reading(index == 0 ? "a" : "w", weeklyUsed: hours / 24 * 30) }
            }
        }
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        let banner = try #require(harness.paceBanners.first)
        #expect(banner.payload?.limits.count == 2)
        return banner
    }

    @Test func aCoalescedBatchPostsTwoCalloutsAndMutingOneWithdrawsOnlyItsIdentifier() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        harness.poster.deliverPaceAsCallouts()
        _ = try await groupedBanner(harness)
        let notices = harness.poster.delivered.filter { $0.calloutPaceMoment != nil }
        #expect(notices.count == 2)
        let first = try #require(notices.first)
        let second = try #require(notices.last)
        let limit = try #require(first.payload?.limits.first)
        #expect(first.payload?.limits.count == 1)
        #expect(second.payload?.limits.count == 1)
        #expect(first.target?.account != second.target?.account)
        #expect(first.calloutExpiresAt == PaceCoachHarness.start.addingTimeInterval(PaceCoachHarness.week))
        #expect(harness.store.mutePaceLimits([limit]) == 1)
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.poster.delivered.filter { $0.calloutPaceMoment != nil }.map(\.identifier) == [second.identifier])
    }

    @Test func aFreshReadingThatClearsTheConditionWithdrawsAnUnseenCallout() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        harness.poster.deliverPaceAsCallouts()
        _ = try await groupedBanner(harness)
        let first = try #require(harness.poster.delivered.first { $0.target?.account == harness.keys[0] && $0.calloutPaceMoment != nil })
        let second = try #require(harness.poster.delivered.first { $0.target?.account == harness.keys[1] && $0.calloutPaceMoment != nil })
        await harness.read(0, at: 100) { $0.reading("a", weeklyUsed: 40) }
        #expect(harness.poster.withdrawn.contains(first.identifier))
        #expect(harness.poster.delivered.contains(second))
    }

    /// Fix round 3/4 (M6): muting one member after a relaunch withdraws the delivered banner
    /// whole; nothing is reposted.
    @Test func mutingOneMemberAfterARelaunchWithdrawsTheWholeBanner() async throws {
        let storage = InMemoryPaceCoachLedgerStorage()
        let harness = PaceCoachHarness(extraLabels: ["Work"], ledgerStorage: storage)
        let banner = try await groupedBanner(harness)
        let payload = try #require(banner.payload)
        let posted = harness.posted.count
        harness.launch()
        await harness.read(0, at: 33) { $0.reading("a", weeklyUsed: 41.25) }
        await harness.read(1, at: 33) { $0.reading("w", weeklyUsed: 41.25) }
        #expect(harness.store.mutePaceLimits([payload.limits[0]]) == 1)
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.poster.withdrawn == [banner.identifier])
        #expect(harness.poster.delivered.isEmpty)
        #expect(harness.posted.count == posted, "no replacement banner")
    }

    @Test func aRemovalThatDidNotTakeIsRetriedByTheNextSweep() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        let banner = try await groupedBanner(harness)
        let payload = try #require(banner.payload)
        harness.poster.setRemovalTakes(false)
        #expect(harness.store.mutePaceLimits([payload.limits[0]]) == 1)
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.poster.delivered.map(\.identifier) == [banner.identifier])
        harness.poster.setRemovalTakes(true)
        // Any evaluation pass sweeps again.
        await harness.read(0, at: 33) { $0.reading("a", weeklyUsed: 41.25) }
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.poster.withdrawn == [banner.identifier])
    }

    // MARK: P1 previous cycle

    @Test func aCycleThatEndsWithoutTierStateClearsThePreviousEnd() {
        var record = PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                          duration: week, now: start)
        record.previousCycle = PaceCoachCycleEnd(start: .refill, lastTier: .green, exhaustionObserved: true)
        record.cycleDeadline = start.addingTimeInterval(week)
        PaceCoachRules.advance(&record, with: PaceCoachReading(observedAt: start.addingTimeInterval(week + 1_800), usedPercent: 1,
                                                               deadline: start.addingTimeInterval(2 * week), duration: week,
                                                               newCycle: .refill),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(record.previousCycle == nil)
        record.previousCycle = PaceCoachCycleEnd(start: .refill, lastTier: .green, exhaustionObserved: false)
        PaceCoachRules.reconcile(&record, deadline: start.addingTimeInterval(3 * week), duration: week, precision: .exact,
                                 sawExhaustion: false)
        #expect(record.previousCycle == nil)
    }

    // MARK: Duration rounding

    @Test func durationsRoundOnceAndChooseTheirBandAfterRounding() {
        #expect(PaceCoachContent.compactEstimate(7 * 3_600 + 29 * 60 + 40) == "7h")
        #expect(PaceCoachContent.compactEstimate(58 * 60) == "1h")
        #expect(PaceCoachContent.compactEstimate(59 * 60 + 30) == "1h")
        #expect(PaceCoachContent.compactEstimate(5 * 3_600 + 58 * 60) == "6h")
    }
}
