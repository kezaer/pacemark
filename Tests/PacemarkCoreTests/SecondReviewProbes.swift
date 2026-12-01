import Foundation
import Testing
@testable import PacemarkCore

// PR #11 fix round 3: Astra's re-check 2 probes on 03f7df7, ported as regression tests. They
// encode the round 3 decisions: hidden rows follow the recorder's own transitions (H2, M3);
// exclusions are versioned (M4); muting withdraws a delivered banner whole, never reposting
// (M6 decision). Round 3's own additions follow at the end.

@MainActor
@Suite(.serialized)
struct SecondReviewProbes {
    @Test func afterReset() async {
        let h = PaceCoachHarness(extraLabels: ["Work"])
        await h.read(at: 0) { $0.reading(weeklyUsed: 0) }
        await h.read(at: 20) { $0.reading(weeklyUsed: 100) }
        #expect(h.coach.pendingMembers.map(\.moment) == [.outOfQuotaEarly])
        h.at(hours: 168.01)
        h.scheduler.runAll()
        await h.coordinator.waitForPendingPosts()
        #expect(h.paceBanners.isEmpty)
    }

    @Test func cooldownHeldThrough4201() async throws {
        let h = PaceCoachHarness()
        await h.read(at: 0) { $0.reading(weeklyUsed: 0) }
        await h.read(at: 17) { $0.reading(weeklyUsed: 30.3) }
        h.poster.gate.suspendNextFetch()
        await h.readWithoutSettling(at: 18) { $0.reading(weeklyUsed: 30.9) }
        await h.poster.gate.waitUntilStarted()
        for i in 19...40 { await h.readWithoutSettling(at: Double(i)) { $0.reading(weeklyUsed: 30.9) } }
        for hour in [40.5,41,42.01] { await h.readWithoutSettling(at: hour) { $0.reading(weeklyUsed: 60) } }
        h.poster.gate.release()
        await h.coordinator.waitForPendingPosts()
        let record = try #require(h.record())
        #expect(record.veryFastDeliveries.sorted().map { Int($0.timeIntervalSince(PaceCoachHarness.start).rounded()) } == [64800,151236])
    }

    @Test func hiddenMergeOwner() async throws {
        let h = PaceCoachHarness(extraLabels: ["Work"])
        await h.read(1, at: 0) { $0.reading("b", weeklyUsed: 0) }
        await h.readSteadily(account: "a", usedPerDay: 30, from: 0, to: 30)
        let key = h.keys[0]
        let w = try #require(h.store.snapshot(for: key).windows.first)
        #expect(h.store.recentRateHint(for: key, window: w) != nil)
        let old = try #require(h.owner())
        await h.read(at: 30.5) { $0.reading("b", weeklyUsed: 39) }
        #expect(h.store.displayProjection(for: .codex).mergeMap[key] == h.keys[1])
        #expect(h.owner() != old)
        #expect(h.store.recentRateHints[key] == nil)
        await h.read(1, at: 31) { $0.reading("c", weeklyUsed: 1) }
        #expect(h.store.displayProjection(for: .codex).mergeMap.isEmpty)
        let shown = try #require(h.store.snapshot(for: key).windows.first)
        #expect(h.store.recentRateHint(for: key, window: shown) == nil)
        #expect(h.store.validRecentRateHints[key] == nil)
    }

    @Test func unboundAfterRelaunch() async {
        let h = PaceCoachHarness()
        let key = h.keys[0]
        h.store.setPaceAccount(key, included: false)
        await h.read(at: 0) { $0.reading("a", weeklyUsed: 0) }
        #expect(h.store.isPaceAccountIncluded(key))
        h.launch()
        #expect(h.store.isPaceAccountIncluded(key))
    }

    @Test(arguments: [3, 24]) func hiddenRefillWithCorrection(_ hours: Int) async throws {
        try await hiddenTransition(drop: true, correction: hours)
    }

    @Test func hiddenDeadlineOnly() async throws {
        try await hiddenTransition(drop: false, correction: 0)
    }

    func hiddenTransition(drop: Bool, correction: Int) async throws {
        let rig = DefaultLoginRig(extraLabels: ["Extra"])
        let extra = rig.extras[0]
        extra.set(rig.reading("b", weeklyUsed: 10))
        await rig.read(rig.reading("a", weeklyUsed: 20))
        rig.advance(3600)
        await rig.read(rig.reading("a", weeklyUsed: 100))
        let owner = try #require(rig.store.historyOwner(for: rig.key))
        let key = HistorySeriesKey(owner: owner, windowID: "weekly")
        let coach = rig.coordinator.paceCoach
        let r = try #require(coach.ledger.record(for: key))
        let limit = PaceBannerPayload.Limit(owner: owner.raw, windowID: "weekly", cycleIndex: r.cycleIndex, lifetime: r.lifetime)
        #expect(coach.mute([limit], now: rig.clock.now()).count == 1)
        rig.advance(600)
        extra.set(rig.reading("a", weeklyUsed: 100))
        await rig.read(rig.reading("a", weeklyUsed: 100), inOrder: [extra.accountKey])
        #expect(rig.store.isMergedAway(rig.key))
        rig.advance(5 * 86400)
        let used: Double = drop ? 2 : 100
        func reading(_ offset: Int) -> UsageSnapshot { rig.reading("a", weeklyUsed: used, weeklyResetIn: Double(12 * 86400 + offset * 3600)) }
        await rig.read(reading(0), inOrder: [rig.key])
        #expect(rig.series()?.cycle.start == (drop ? .refill : .unknown))
        if correction != 0 {
            rig.advance(600)
            await rig.read(reading(correction), inOrder: [rig.key])
            #expect(rig.series()?.cycle.start == .unknown)
        }
        extra.set(rig.reading("c", weeklyUsed: 2))
        await rig.read(reading(correction), inOrder: [extra.accountKey])
        #expect(!rig.store.isMergedAway(rig.key))
        let current = try #require(coach.ledger.record(for: key))
        #expect(current.isMuted == !drop)
    }

    /// Revised for fix round 4: the first removal does not take; the second mute's sweep
    /// removes the banner, once, with no repost.
    @Test func rejectedReplacementThenSecondMute() async throws {
        let h = PaceCoachHarness(extraLabels: ["Work"])
        let banner = try await PaceCoachFixRoundTwoTests().groupedBanner(h)
        let payload = try #require(banner.payload)
        h.poster.setRemovalTakes(false)
        #expect(h.store.mutePaceLimits([payload.limits[0]]) == 1)
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.delivered.map(\.identifier) == [banner.identifier])
        h.poster.setRemovalTakes(true)
        #expect(h.store.mutePaceLimits([payload.limits[1]]) == 1)
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.withdrawn == [banner.identifier])
        #expect(h.poster.delivered.isEmpty)
    }

    @Test func twoPendingMutes() async throws {
        let h = PaceCoachHarness(extraLabels: ["Work"])
        let banner = try await PaceCoachFixRoundTwoTests().groupedBanner(h)
        let payload = try #require(banner.payload)
        #expect(h.store.mutePaceLimits([payload.limits[0]]) == 1)
        #expect(h.store.mutePaceLimits([payload.limits[1]]) == 1)
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.withdrawn == [banner.identifier])
        #expect(h.poster.delivered.isEmpty)
    }
}

@MainActor
@Suite(.serialized)
struct FollowOnReviewProbes {
    @Test func detachedAndLapsed() async {
        let r = DefaultLoginRig()
        await r.read(r.reading("a"))
        let loginTokens = r.store.paceAccountTokens(for: r.key)
        #expect(loginTokens[0].hasPrefix("id:"))
        r.advance(120)
        await r.read(r.signedOut)
        #expect(r.slot?.phase == .lapsed)
        #expect(r.store.paceAccountTokens(for: r.key) == loginTokens)
        r.advance(120)
        await r.read(r.reading(nil))
        #expect(r.slot?.phase == .detached)
        #expect(r.store.paceAccountTokens(for: r.key) == ["key:codex/primary"])
    }

    @Test(arguments: [false,true]) func hiddenExhaustion(_ correction: Bool) async throws {
        let r = DefaultLoginRig(extraLabels: ["Extra"])
        let extra = r.extras[0]
        extra.set(r.reading("b", weeklyUsed: 10))
        await r.read(r.reading("a", weeklyUsed: 20))
        let owner = try #require(r.store.historyOwner(for: r.key))
        let key = HistorySeriesKey(owner: owner, windowID: "weekly")
        let coach = r.coordinator.paceCoach
        let initial = try #require(coach.ledger.record(for: key))
        #expect(!initial.exhaustedThisCycle)
        r.advance(600)
        extra.set(r.reading("a", weeklyUsed: 20))
        await r.read(r.reading("a", weeklyUsed: 20), inOrder: [extra.accountKey])
        #expect(r.store.isMergedAway(r.key))
        r.advance(600)
        await r.read(r.reading("a", weeklyUsed: 100), inOrder: [r.key])
        #expect(r.series()?.cycle.sawExhaustion == true)
        let deadline = Double(5 * 86400 + (correction ? 10800 : 0))
        r.advance(600)
        let reading = r.reading("a", weeklyUsed: 99, weeklyResetIn: deadline)
        await r.read(reading, inOrder: [r.key])
        if correction {
            #expect(r.series()?.cycle.start == .unknown)
            #expect(r.series()?.previous?.sawExhaustion == true)
        }
        extra.set(r.reading("b", weeklyUsed: 10))
        await r.read(reading, inOrder: [extra.accountKey])
        #expect(!r.store.isMergedAway(r.key))
        r.advance(600)
        await r.read(r.reading("a", weeklyUsed: 99, weeklyResetIn: deadline), inOrder: [r.key])
        let result = try #require(coach.ledger.record(for: key))
        #expect(result.cycleIndex == initial.cycleIndex)
        #expect(result.exhaustedThisCycle)
        #expect(result.tier?.exhaustionObserved == true)
    }

    @Test func multiWindowSkipKeepsMute() {
        let now = PaceCoachHarness.start
        let week = PaceCoachHarness.week
        let deadline = now.addingTimeInterval(week)
        var r = PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:test"), windowID: "weekly"), duration: week, now: now)
        r.cycleDeadline = deadline
        r.mute = PaceCoachMute(cycleIndex: 0, deadline: deadline, mutedAt: now)
        PaceCoachRules.reconcile(&r, deadline: deadline.addingTimeInterval(2*week), duration: week, precision: .exact, sawExhaustion: false)
        #expect(r.cycleIndex == 1 && r.isMuted)
    }
}

@MainActor
@Suite(.serialized)
struct LifetimeReviewProbes {
    /// Revised for fix round 4 (dev-lead rule): a banner whose member's record no longer exists
    /// (the account was purged and came back under a new lifetime) is stale and is removed.
    @Test func oldGroupIsRemovedOnceItsRecordsAreGone() async throws {
        let h = PaceCoachHarness(extraLabels: ["Work"], providerID: .opencode)
        let group = try await PaceCoachFixRoundTwoTests().groupedBanner(h)
        let key = h.keys[0]
        let owner = try #require(h.owner())
        let old = try #require(h.record())
        h.coach.purge(owner: owner)
        await h.read(at: 33) { $0.reading(weeklyUsed: 42) }
        await h.coordinator.waitForPendingPosts()
        let new = try #require(h.record())
        #expect(new.lifetime != old.lifetime)
        #expect(h.poster.withdrawn == [group.identifier])
        #expect(owner == HistoryOwner.accountKey(key))
    }

    @Test func structurallyMalformedCapsAreWritable() throws {
        let s = InMemoryPaceCoachLedgerStorage()
        let initial = PaceCoachLedger(storage: s)
        let now = PaceCoachHarness.start
        let key = HistorySeriesKey(owner: .init(raw: "t:test"), windowID: "weekly")
        initial.update(PaceCoachLimitRecord(key: key, duration: PaceCoachHarness.week, now: now))
        let data = try #require(s.read())
        let object = try JSONSerialization.jsonObject(with: data)
        var json = try #require(object as? [String: Any])
        json["caps"] = "invalid"
        s.write(try JSONSerialization.data(withJSONObject: json))
        let loaded = PaceCoachLedger(storage: s)
        #expect(!loaded.isReadOnly && loaded.record(for: key) != nil)
        loaded.noteAccepted(.warning, at: now, calendar: Calendar(identifier: .gregorian))
        let reopened = PaceCoachLedger(storage: s)
        #expect(reopened.acceptedToday(.warning, now: now, calendar: Calendar(identifier: .gregorian)) == 1)
        #expect(reopened.record(for: key) != nil)
    }
}

@MainActor
@Suite(.serialized)
struct ExactWaitReviewProbes {
    @Test func flushAt45Seconds() async {
        let h = PaceCoachHarness(extraLabels: ["Work"])
        let threshold = 168.0 * 0.9
        await h.read(at: 150) { $0.reading(weeklyUsed: 80) }
        await h.read(at: threshold - 20.0 / 3600) { $0.reading(weeklyUsed: 100, limited: true) }
        #expect(h.scheduler.delays.last == 45)
        #expect(h.coach.pendingMembers.map(\.moment) == [.outOfQuotaEarly])
        h.at(hours: threshold + 25.0 / 3600)
        h.scheduler.runAll()
        await h.coordinator.waitForPendingPosts()
        #expect(h.paceBanners.isEmpty)
    }

    @Test func relaunchThenRejectedPartialMuteThenLastMute() async throws {
        let h = PaceCoachHarness(extraLabels: ["Work"])
        let banner = try await PaceCoachFixRoundTwoTests().groupedBanner(h)
        let payload = try #require(banner.payload)
        h.launch()
        await h.read(0, at: 33) { $0.reading("a", weeklyUsed: 41.25) }
        await h.read(1, at: 33) { $0.reading("w", weeklyUsed: 41.25) }
        await h.coordinator.waitForPendingPosts()
        h.poster.setRemovalTakes(false)
        #expect(h.store.mutePaceLimits([payload.limits[0]]) == 1)
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.delivered.map(\.identifier) == [banner.identifier])
        h.poster.setRemovalTakes(true)
        #expect(h.store.mutePaceLimits([payload.limits[1]]) == 1)
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.withdrawn == [banner.identifier])
        #expect(h.poster.delivered.isEmpty)
    }
}

@MainActor
@Suite(.serialized)
struct RoundThreeTests {
    let start = PaceCoachHarness.start

    @Test func theReminderSampleIsTheRuleAtItsThreshold() {
        let rule = ReminderRules.defaults[0]
        let content = NotificationContent.reminderSample(rule: rule, kind: .weekly,
                                                         account: AccountKey(providerID: .claude, accountID: .primary), now: start)
        #expect(content.title == "50% of Claude Weekly is still unused")
    }

    @Test func contextsAreDroppedWithTheirOwnerAndOnPruning() async throws {
        let harness = PaceCoachHarness()
        await harness.readSteadily(usedPerDay: 30, from: 0, to: 2)
        let owner = try #require(harness.owner())
        #expect(!harness.coach.contextKeys.isEmpty)
        harness.coach.purge(owner: owner)
        #expect(harness.coach.contextKeys.isEmpty)
        await harness.read(at: 3) { $0.reading(weeklyUsed: 4) }
        #expect(!harness.coach.contextKeys.isEmpty)
        // Thirty days on, another limit's evaluation prunes this one with its context.
        harness.coach.ledger.prune(now: start.addingTimeInterval(30 * 86_400))
        harness.coach.receive(account: harness.keys[0], inputs: [], context: .init(
            providerName: "Codex", accountLabel: nil, trackedAccounts: 1,
            settings: PaceCoachSettings(warningsEnabled: true, praiseEnabled: true, scope: [.weekly])
        ), now: start.addingTimeInterval(30 * 86_400))
        #expect(harness.coach.contextKeys.isEmpty)
    }

    @Test func tokensFromTheSecondBuildAreKeptExactly() async {
        let harness = PaceCoachHarness()
        await harness.read(at: 0) { $0.reading("a", weeklyUsed: 0) }
        // The second build stored tokens under v1; a deliberate unbound-row key token stays.
        harness.defaults.removeObject(forKey: "paceExcludedAccounts.v2")
        harness.defaults.set(["key:codex/primary"], forKey: "paceExcludedAccounts.v1")
        harness.launch()
        #expect(harness.store.paceExcludedAccounts == ["key:codex/primary"])
        #expect(harness.defaults.object(forKey: "paceExcludedAccounts.v1") == nil)
        #expect(harness.store.isPaceAccountIncluded(harness.keys[0]), "a key token does not reach the bound login")
        harness.launch()
        #expect(harness.store.paceExcludedAccounts == ["key:codex/primary"], "the migration runs once")
    }

    @Test func durationsAndOverflowCountsNeverBreak() {
        #expect(!PaceCoachContent.estimate(46 * 3_600).contains(" "))
        #expect(!PaceCoachContent.list(["A", "B"], more: 2).hasSuffix("2 more"))
        #expect(PaceCoachContent.countdown(to: start.addingTimeInterval(2 * 86_400 + 5 * 3_600), now: start) == "2\u{00A0}days\u{00A0}5\u{00A0}hours")
    }
}

/// Astra's re-check 3 probes (WithdrawalProbe.swift), as tests of the single sweep (fix round 4).
@MainActor
@Suite(.serialized)
struct WithdrawalSweepProbes {
    /// (a) macOS removes asynchronously: a removal that has not taken is caught by the next read.
    @Test func anAsynchronousRemovalIsVerifiedByTheNextRead() async throws {
        let h = PaceCoachHarness()
        await h.readSteadily(usedPerDay: 30, from: 0, to: 33)
        let banner = try #require(h.paceBanners.first)
        h.poster.setRemovalTakes(false)
        #expect(h.store.mutePaceLimits(try #require(banner.payload).limits) == 1)
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.delivered.map(\.identifier) == [banner.identifier])
        h.poster.setRemovalTakes(true)
        h.store.reconcilePaceCallouts()
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.delivered.isEmpty)
    }

    /// (b) overlapping mutes after a failed first removal still end with the banner removed,
    /// once, and nothing reposted.
    @Test func overlappingMutesAfterAFailedRemovalStillWithdraw() async throws {
        let h = PaceCoachHarness(extraLabels: ["Work"])
        let banner = try await PaceCoachFixRoundTwoTests().groupedBanner(h)
        let payload = try #require(banner.payload)
        let posted = h.posted.count
        h.poster.setRemovalTakes(false)
        let mutedA = h.store.mutePaceLimits([payload.limits[0]])
        let mutedB = h.store.mutePaceLimits([payload.limits[1]])
        await h.coordinator.waitForPendingPosts()
        #expect(mutedA == 1 && mutedB == 1)
        h.poster.setRemovalTakes(true)
        #expect(h.store.mutePaceLimits(payload.limits) == 0, "already muted")
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.withdrawn == [banner.identifier])
        #expect(h.posted.count == posted)
    }

    /// (c) a banner accepted while its limit was being muted is removed right after acceptance.
    @Test func aBannerAcceptedDuringAMuteIsRemoved() async throws {
        let h = PaceCoachHarness()
        await h.readSteadily(usedPerDay: 30, from: 0, to: 33)
        let first = try #require(h.paceBanners.first)
        h.poster.gate.suspendNextFetch()
        await h.readWithoutSettling(at: 34) { $0.reading(weeklyUsed: 100, limited: true) }
        await h.poster.gate.waitUntilStarted()
        let second = try #require(h.paceBanners.last)
        #expect(first.identifier != second.identifier)
        #expect(h.store.mutePaceLimits(try #require(first.payload).limits) == 1)
        // The mute's sweeps finish while the post is still held, so only the sweep that follows
        // its acceptance can catch the second banner.
        for _ in 0..<500 where h.poster.withdrawn.isEmpty { await Task.yield() }
        for _ in 0..<100 { await Task.yield() }
        #expect(h.poster.withdrawn == [first.identifier])
        h.poster.gate.release()
        await h.coordinator.waitForPendingPosts()
        #expect(Set(h.poster.withdrawn) == [first.identifier, second.identifier])
        #expect(h.poster.delivered.isEmpty)
    }

    /// (d) withdrawal never depends on remembered banners: after many newer banners, a still-valid
    /// mute removes the old one.
    @Test func manyNewerBannersDoNotStopAWithdrawal() async throws {
        let h = PaceCoachHarness()
        await h.readSteadily(usedPerDay: 30, from: 0, to: 33)
        let old = try #require(h.paceBanners.first)
        for index in 0..<80 {
            let other = NotificationContent(identifier: "other-\(index)", threadIdentifier: "pace", title: "t", body: "b")
            #expect(await h.poster.post(other))
        }
        #expect(h.store.mutePaceLimits(try #require(old.payload).limits) == 1)
        await h.coordinator.waitForPendingPosts()
        #expect(h.poster.withdrawn == [old.identifier])
        #expect(h.poster.delivered.count == 80, "banners without a pace payload are never touched")
    }
}

/// Astra's re-check 4 probe (PostAndUpgradeProbe.swift): an accepted non-pace notice also
/// sweeps, so a pace removal that failed while it was in flight is retried on acceptance.
@MainActor
@Suite(.serialized)
struct NonPaceAcceptanceSweepProbes {
    @Test func anAcceptedBankedResetNoticeRetriesAFailedWithdrawal() async throws {
        let h = PaceCoachHarness { $0.bankedResetNotificationsEnabled = true }
        await h.readSteadily(usedPerDay: 30, from: 0, to: 33)
        let warning = try #require(h.paceBanners.first)
        func withBanked(_ count: Int) -> UsageSnapshot {
            let reading = h.reading(weeklyUsed: 42)
            return UsageSnapshot(providerID: reading.providerID, windows: reading.windows, planLabel: reading.planLabel,
                                 bankedResets: count, capturedAt: reading.capturedAt, freshness: .live, identity: reading.identity)
        }
        await h.read(at: 34) { _ in withBanked(1) }
        h.poster.gate.suspendNextFetch()
        await h.readWithoutSettling(at: 35) { _ in withBanked(2) }
        await h.poster.gate.waitUntilStarted()
        #expect(h.poster.posted.last?.identifier == "codex-banked.primary.2")
        await h.coach.waitForPendingPosts()
        h.poster.setRemovalTakes(false)
        #expect(h.store.mutePaceLimits(try #require(warning.payload).limits) == 1)
        await h.coach.waitForPendingPosts()
        #expect(h.poster.delivered.contains(warning))
        h.poster.setRemovalTakes(true)
        h.poster.gate.release()
        await h.coordinator.waitForPendingPosts()
        await h.coach.waitForPendingPosts()
        #expect(h.poster.delivered.contains { $0.identifier == "codex-banked.primary.2" })
        #expect(!h.poster.delivered.contains(warning))
    }

    @Test func anAcceptedUseItUpReminderRetriesAFailedWithdrawal() async throws {
        let h = PaceCoachHarness { $0.useItUpRemindersEnabled = true }
        await h.readSteadily(usedPerDay: 30, from: 0, to: 33)
        let warning = try #require(h.paceBanners.first)
        h.poster.gate.suspendNextFetch()
        await h.readWithoutSettling(at: 167) { $0.reading(weeklyUsed: 42) }
        await h.poster.gate.waitUntilStarted()
        #expect(h.poster.posted.last?.identifier.hasPrefix("use-it-up.") == true)
        await h.coach.waitForPendingPosts()
        h.poster.setRemovalTakes(false)
        #expect(h.store.mutePaceLimits(try #require(warning.payload).limits) == 1)
        await h.coach.waitForPendingPosts()
        h.poster.setRemovalTakes(true)
        h.poster.gate.release()
        await h.coordinator.waitForPendingPosts()
        await h.coach.waitForPendingPosts()
        #expect(h.poster.delivered.contains { $0.identifier.hasPrefix("use-it-up.") })
        #expect(!h.poster.delivered.contains(warning))
    }
}
