import Foundation
import Testing
@testable import PacemarkCore

/// PR #11 fix round 1 (P3-P4-pkg2-fix-round-1.md). Each test fails on e4df6c3.
@MainActor
@Suite(.serialized)
struct PaceCoachFixRoundOneTests {
    func driveToVeryFast(_ harness: PaceCoachHarness, _ index: Int = 0, account: String = "a", through: Double = 33) async {
        await harness.readSteadily(index, account: account, usedPerDay: 30, from: 0, to: through)
    }

    // MARK: A1 durable production ledger

    @Test func theProductionCompositionKeepsDecisionStateAcrossARelaunch() async throws {
        let harness = PaceCoachHarness(production: true)
        await driveToVeryFast(harness, through: 32)
        #expect(harness.paceBanners.count == 1)
        let payload = try #require(harness.paceBanners.first?.payload)
        #expect(harness.store.mutePaceLimits(payload.limits) == 1)
        let before = try #require(harness.record())
        let caps = harness.coach.ledger.caps
        harness.launch()
        #expect(harness.coach.ledger.caps == caps, "the accepted warning still counts against today")
        let after = try #require(harness.record())
        #expect(after == before)
        #expect(after.isMuted && after.veryFastDeliveries.count == 1)
        #expect(harness.defaults.data(forKey: DefaultsPaceCoachLedgerStorage.key) != nil)
    }

    @Test func owedMomentsSurviveTheProductionRelaunch() async throws {
        let harness = PaceCoachHarness(accepts: false, production: true)
        await driveToVeryFast(harness, through: 32)
        harness.launch()
        #expect(harness.record()?.owed.map(\.moment) == [.usingVeryFast])
    }

    // MARK: A2 replay and unconfigured notification ledgers stay in memory

    @Test func eachReplayOwnsItsPreferencesAndLedgers() async throws {
        let scenario = PaceReplayScenario.fastThenRecoverWeek
        let script = PaceReplay.script(for: scenario)
        let runner = PaceReplay.Runner(scenario: scenario, script: script)
        let defaults = try #require(runner.store.preferences.defaults as? DemoMemoryDefaults)
        let account = AccountKey(providerID: .codex, accountID: AccountID("replay-isolation"))
        let now = PaceReplay.start
        let entry = UseItUpLedgerEntry(account: account, windowID: "weekly",
                                        deadline: now.addingTimeInterval(604_800), firedKeys: ["test"])

        let timeline = await runner.run()
        #expect(!timeline.banners.isEmpty)
        #expect(!runner.coordinator.paceCoach.ledger.records.isEmpty)
        runner.coordinator.restore(useItUp: [entry], bankedBaseline: 3, for: account, now: now)
        #expect(UseItUpLedger(defaults: defaults).entries().contains(entry))
        #expect(BankedResetNotificationBaseline(defaults: defaults).baselineCount(for: account) == 3)

        let fresh = PaceReplay.Runner(scenario: scenario, script: script)
        #expect(fresh.store.preferences.defaults is DemoMemoryDefaults)
        #expect(fresh.store.preferences.defaults !== defaults)
        let parked = fresh.coordinator.parkedState(for: account)
        #expect(parked.useItUp.isEmpty && parked.bankedBaseline == nil)
        #expect(fresh.coordinator.paceCoach.ledger.records.isEmpty)
        #expect(await fresh.run().text == timeline.text)
    }

    @Test func unconfiguredNotificationCoordinatorsOwnTheirLedgers() {
        let account = AccountKey(providerID: .codex, accountID: AccountID("coordinator-isolation"))
        let now = PaceReplay.start
        let entry = UseItUpLedgerEntry(account: account, windowID: "weekly",
                                        deadline: now.addingTimeInterval(604_800), firedKeys: ["test"])
        let coordinator = NotificationCoordinator(poster: InertNotificationPoster())
        coordinator.restore(useItUp: [entry], bankedBaseline: 3, for: account, now: now)
        coordinator.paceCoach.ledger.noteAccepted(.warning, at: now, calendar: .current)
        #expect(coordinator.parkedState(for: account).useItUp == [entry])
        #expect(coordinator.parkedState(for: account).bankedBaseline == 3)

        let fresh = NotificationCoordinator(poster: InertNotificationPoster())
        let parked = fresh.parkedState(for: account)
        #expect(parked.useItUp.isEmpty && parked.bankedBaseline == nil)
        #expect(fresh.paceCoach.ledger.acceptedToday(.warning, now: now, calendar: .current) == 0)
    }

    // MARK: A3 flush rechecks the current state

    func pendingW3(_ harness: PaceCoachHarness) async {
        await harness.read(0, at: 0) { $0.reading("a", weeklyUsed: 0) }
        await harness.read(0, at: 20) { $0.reading("a", weeklyUsed: 100, limited: true) }
    }

    @Test func aFailedPollBeforeTheFlushDropsTheProposal() async {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        await pendingW3(harness)
        #expect(harness.coach.pendingMembers.map(\.moment) == [.outOfQuotaEarly])
        harness.at(hours: 20.005)
        harness.providers[0].set(.stale(for: .codex, reason: .transient("blip")))
        await harness.store.refreshAccount(harness.keys[0], origin: .fullRefresh)
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.isEmpty, "a stale window is not current evidence")
    }

    @Test func theBannerNamesTheRowAsTheDisplayNamesItAtSubmission() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        await pendingW3(harness)
        harness.store.renameAccount(harness.keys[0], to: "Renamed")
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.first?.title == "ChatGPT Weekly (Renamed): limit reached")
    }

    @Test func aDisabledSurfaceOrARemovedRowDropsTheProposal() async {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        await harness.read(1, at: 0) { $0.reading("w", weeklyUsed: 0) }
        await harness.read(1, at: 20) { $0.reading("w", weeklyUsed: 100, limited: true) }
        _ = await harness.store.removeAccount(harness.keys[1])
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.isEmpty)
    }

    // MARK: A4 a hidden row's refill is applied once

    @Test func aRefillWhileMergedAwayUnmutesAndRearmsW3() async throws {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        let extra = rig.extras[0]
        // The built-in reads "a" and runs out; the extra reads "b".
        extra.set(rig.reading("b", weeklyUsed: 10))
        await rig.read(rig.reading("a", weeklyUsed: 20))
        rig.advance(3_600)
        await rig.read(rig.reading("a", weeklyUsed: 100))
        let owner = try #require(rig.store.historyOwner(for: rig.key))
        let key = HistorySeriesKey(owner: owner, windowID: "weekly")
        let coach = rig.coordinator.paceCoach
        let record = try #require(coach.ledger.record(for: key))
        let limit = PaceBannerPayload.Limit(owner: owner.raw, windowID: "weekly", cycleIndex: record.cycleIndex,
                                            lifetime: record.lifetime)
        #expect(coach.mute([limit], now: rig.clock.now()).count == 1)
        // The extra switches to "a": one row shows, the built-in is merged away.
        rig.advance(600)
        extra.set(rig.reading("a", weeklyUsed: 100))
        await rig.read(rig.reading("a", weeklyUsed: 100), inOrder: [extra.accountKey])
        #expect(rig.store.displayProjection(for: .codex).mergeMap == [rig.key: extra.accountKey])
        // The week refills while the built-in is hidden: recorded in its own history.
        rig.advance(5 * 86_400)
        let refill = rig.reading("a", weeklyUsed: 1, weeklyResetIn: 12 * 86_400)
        extra.set(refill)
        await rig.read(refill, inOrder: [rig.key, extra.accountKey])
        #expect(rig.series()?.cycle.start == .refill)
        // Fix round 3 (H2): the recorder's refill is applied to the hidden row's record as it is
        // recorded, so the mute lifts then, exactly once.
        #expect(coach.ledger.record(for: key)?.isMuted == false)
        // The extra moves to "c": the merge ends and the built-in is reconciled.
        rig.advance(600)
        extra.set(rig.reading("c", weeklyUsed: 5))
        await rig.read(rig.reading("a", weeklyUsed: 1, weeklyResetIn: 12 * 86_400), inOrder: [extra.accountKey])
        #expect(rig.store.displayProjection(for: .codex).mergeMap.isEmpty)
        let reconciled = try #require(coach.ledger.record(for: key))
        #expect(!reconciled.isMuted)
        #expect(reconciled.cycleIndex > record.cycleIndex)
        #expect(!reconciled.outOfQuotaDelivered)
        // The next readings baseline, then a fresh exhaustion is a new W3.
        for step in 1...2 {
            rig.advance(3_600)
            await rig.read(rig.reading("a", weeklyUsed: Double(step), weeklyResetIn: 12 * 86_400))
        }
        rig.advance(3_600)
        await rig.read(rig.reading("a", weeklyUsed: 100, weeklyResetIn: 12 * 86_400))
        #expect(coach.ledger.record(for: key)?.owed.map(\.moment).contains(.outOfQuotaEarly) == true
                || coach.ledger.record(for: key)?.outOfQuotaDelivered == true)
    }

    @Test func reconcilingTheSameCycleTwiceChangesNothing() {
        let week: TimeInterval = 7 * 86_400
        let deadline = Date(timeIntervalSince1970: 1_000_000)
        var record = PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                          duration: week, now: Date(timeIntervalSince1970: 0))
        record.cycleDeadline = deadline
        record.mute = PaceCoachMute(cycleIndex: 0, deadline: deadline, mutedAt: .distantPast)
        PaceCoachRules.reconcile(&record, deadline: deadline, duration: week, precision: .exact, sawExhaustion: false)
        #expect(record.cycleIndex == 0 && record.isMuted)
        let next = deadline.addingTimeInterval(week)
        PaceCoachRules.reconcile(&record, deadline: next, duration: week, precision: .exact, sawExhaustion: false)
        PaceCoachRules.reconcile(&record, deadline: next, duration: week, precision: .exact, sawExhaustion: false)
        // Fix round 3 (H2): a deadline difference alone is an unknown cycle, applied once, and
        // never lifts a mute; only the recorder's refill does.
        #expect(record.cycleIndex == 1 && record.isMuted)
    }

    // MARK: A5 account lifetime

    @Test func removingAKeyOwnedAccountPurgesItsCoachRecordAndHints() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"], providerID: .opencode)
        await harness.readSteadily(1, account: "w", usedPerDay: 30, from: 0, to: 30)
        let owner = HistoryOwner.accountKey(harness.keys[1])
        #expect(harness.coach.ledger.records.keys.contains { $0.owner == owner })
        #expect(harness.store.recentRateHints[harness.keys[1]] != nil)
        _ = await harness.store.removeAccount(harness.keys[1])
        #expect(!harness.coach.ledger.records.keys.contains { $0.owner == owner })
        #expect(harness.store.recentRateHints[harness.keys[1]] == nil)
    }

    @Test func aPayloadFromAnEarlierRecordLifetimeIsRefused() async throws {
        let harness = PaceCoachHarness()
        await driveToVeryFast(harness, through: 32)
        let payload = try #require(harness.paceBanners.first?.payload)
        let owner = try #require(harness.owner())
        harness.coach.purge(owner: owner)
        await harness.read(at: 33) { $0.reading(weeklyUsed: 41.25) }
        #expect(harness.record()?.cycleIndex == payload.limits.first?.cycleIndex, "same owner, window and cycle number")
        #expect(harness.store.mutePaceLimits(payload.limits) == 0)
    }

    // MARK: A6 W1 allowance under overlapping submissions

    @Test func aSecondVeryFastInsideTheCooldownWaitsForTheFirstToSettle() async {
        let harness = PaceCoachHarness()
        await harness.read(at: 0) { $0.reading(weeklyUsed: 0) }
        // Just past red (−20.2 points) at hours 17–18: the first W1 is submitted and held.
        await harness.read(at: 17) { $0.reading(weeklyUsed: 30.3) }
        harness.poster.gate.suspendNextFetch()
        await harness.readWithoutSettling(at: 18) { $0.reading(weeklyUsed: 30.9) }
        await harness.poster.gate.waitUntilStarted()
        // Idle back to green (confirmed at hour 40), then a second red stint confirmed at hour
        // 41, 23 hours after the first W1 and inside its 24-hour cooldown.
        for hours in stride(from: 19.0, through: 40, by: 1) {
            await harness.readWithoutSettling(at: hours) { $0.reading(weeklyUsed: 30.9) }
        }
        await harness.readWithoutSettling(at: 40.5) { $0.reading(weeklyUsed: 60) }
        await harness.readWithoutSettling(at: 41) { $0.reading(weeklyUsed: 60) }
        #expect(harness.record()?.owed.map(\.moment) == [.usingVeryFast], "the second stint's W1 is owed")
        let veryFast = { harness.poster.posted.filter { $0.title.hasSuffix("running out fast") }.count }
        #expect(veryFast() == 1, "the in-flight W1 reserves the limit's cooldown")
        harness.poster.gate.release()
        await harness.coordinator.waitForPendingPosts()
        await harness.read(at: 41.5) { $0.reading(weeklyUsed: 60) }
        #expect(veryFast() == 1, "still inside the cooldown from hour 18")
        // H3 (fix round 2): the cooldown runs from the first W1's submission at hour 18, not from
        // when the slow poster answered, so the second stint's W1 goes at hour 42.
        await harness.read(at: 42) { $0.reading(weeklyUsed: 60) }
        #expect(veryFast() == 2)
    }

    // MARK: M1 W3 re-arming

    @Test func aRejectedOutOfQuotaIsDeliveredOnTheNextFreshExhaustion() async {
        let harness = PaceCoachHarness(accepts: false)
        await harness.read(at: 0) { $0.reading(weeklyUsed: 0) }
        await harness.read(at: 20) { $0.reading(weeklyUsed: 100) }
        await harness.read(at: 21) { $0.reading(weeklyUsed: 99) }
        harness.poster.setAccepts(true)
        await harness.read(at: 22) { $0.reading(weeklyUsed: 100) }
        #expect(harness.record()?.outOfQuotaDelivered == true)
    }

    @Test func aToleranceChangeDoesNotRecreateOutOfQuota() async {
        let harness = PaceCoachHarness(accepts: false)
        await harness.read(at: 0) { $0.reading(weeklyUsed: 0) }
        await harness.read(at: 20) { $0.reading(weeklyUsed: 100) }
        var settings = harness.store.paceSettings
        settings.setLimits(.init(greenLimit: 5, yellowLimit: 15), for: .fast)
        harness.store.setPaceSettings(settings)
        await harness.read(at: 21) { $0.reading(weeklyUsed: 100) }
        harness.poster.setAccepts(true)
        await harness.read(at: 22) { $0.reading(weeklyUsed: 100) }
        #expect(harness.record()?.outOfQuotaDelivered == false)
        #expect(harness.record()?.owed.isEmpty == true)
    }

    // MARK: M2 mute survives corrections

    @Test func aMuteSurvivesAnUnknownCorrection() {
        var record = PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                          duration: 7 * 86_400, now: Date(timeIntervalSince1970: 0))
        record.mute = PaceCoachMute(cycleIndex: 0, deadline: Date(timeIntervalSince1970: 100), mutedAt: .distantPast)
        PaceCoachRules.beginCycle(&record, start: .unknown)
        #expect(record.isMuted)
        PaceCoachRules.beginCycle(&record, start: .refill)
        #expect(!record.isMuted)
    }

    // MARK: M3 same-side recovery

    let start = Date(timeIntervalSince1970: 1_798_934_400)

    func advance(_ record: inout PaceCoachLimitRecord, _ hours: Double, used: Double) {
        PaceCoachRules.advance(&record, with: PaceCoachReading(
            observedAt: start.addingTimeInterval(hours * 3_600), usedPercent: used,
            deadline: start.addingTimeInterval(7 * 86_400), duration: 7 * 86_400
        ), tolerance: .default, evaluationGap: 3 * 3_600)
    }

    func fresh() -> PaceCoachLimitRecord {
        PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                             duration: 7 * 86_400, now: start)
    }

    @Test func aFastStintThatLandsOnTheSlowSideEarnsNoPraise() {
        var record = fresh()
        for hours in stride(from: 0.0, through: 40, by: 1) { advance(&record, hours, used: hours / 24 * 30) }
        // Unread for 60 hours; the next readings are green on the slow side (+4.5).
        advance(&record, 100, used: 55)
        advance(&record, 101, used: 55.6)
        #expect(record.tier?.confirmed == .green)
        #expect(record.owed.isEmpty)
    }

    @Test func aSlowStintThatLandsOnTheFastSideEarnsNoPraise() {
        var record = fresh()
        for hours in stride(from: 0.0, through: 72, by: 1) { advance(&record, hours, used: hours / 24 * 2) }
        #expect(record.tier?.confirmed == .red(.slow))
        advance(&record, 100, used: 63.5)
        advance(&record, 101, used: 64.1)
        #expect(record.tier?.confirmed == .green)
        #expect(record.owed.isEmpty)
    }

    // MARK: M4 recent rate

    @Test func pollsBeforeTheSpanDoNotQualifyTheRecentRate() {
        let now = start.addingTimeInterval(4 * 86_400)
        let t = now.historySeconds
        var series = HistorySeries(
            owner: HistoryOwner(raw: "t:r"), windowID: "weekly",
            cycle: HistoryCycle(deadline: t + 3 * 86_400, duration: 7 * 86_400, firstObserved: t - 4 * 86_400,
                                start: .firstObservation, behavior: .scheduled, precision: .exact)
        )
        series.tail = [
            HistoryPlateau(firstSeen: t - 26 * 3_600, lastSeen: t - Int64(24.5 * 3_600), tenths: 100, livePolls: 10,
                           afterGap: false, limited: false),
            HistoryPlateau(firstSeen: t - 3_600, lastSeen: t, tenths: 400, livePolls: 2, afterGap: false, limited: false),
        ]
        #expect(PaceRecentRate.hint(for: series, now: now)?.basis == .sinceReset)
    }

    @Test func aReadingWithoutAttributableEvidenceClearsTheHints() async {
        let harness = PaceCoachHarness()
        await harness.readSteadily(usedPerDay: 30, from: 0, to: 30)
        #expect(harness.store.recentRateHints[harness.keys[0]] != nil)
        await harness.read(at: 31) { $0.reading(weeklyUsed: 38.75, identity: .some(.absent)) }
        #expect(harness.store.recentRateHints[harness.keys[0]] == nil)
    }

    // MARK: M6 withdraw and rebuild

    /// Fix round 3/4 (M6): muting any member withdraws the banner whole, with no replacement and
    /// no cap spent.
    @Test func mutingOneMemberWithdrawsTheWholeBanner() async throws {
        let harness = PaceCoachHarness(extraLabels: ["Work"])
        for hours in stride(from: 0.0, through: 32, by: 1) {
            for index in 0..<2 {
                await harness.read(index, at: hours) { $0.reading(index == 0 ? "a" : "w", weeklyUsed: hours / 24 * 30) }
            }
        }
        harness.scheduler.runAll()
        await harness.coordinator.waitForPendingPosts()
        let banner = try #require(harness.paceBanners.first)
        let payload = try #require(banner.payload)
        let caps = harness.coach.ledger.caps
        #expect(harness.store.mutePaceLimits([payload.limits[0]]) == 1)
        await harness.coordinator.waitForPendingPosts()
        #expect(harness.paceBanners.count == 1, "nothing is reposted")
        #expect(harness.poster.withdrawn == [banner.identifier])
        #expect(harness.coach.ledger.caps == caps)
    }

    // MARK: N1 forward-compatible ledger

    @Test func anUnknownLedgerVersionIsNeverOverwritten() {
        let storage = InMemoryPaceCoachLedgerStorage()
        let future = Data(#"{"version":2,"records":[],"somethingNew":true}"#.utf8)
        storage.write(future)
        let ledger = PaceCoachLedger(storage: storage)
        #expect(ledger.isReadOnly)
        ledger.update(PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly"),
                                           duration: 7 * 86_400, now: start))
        #expect(storage.read() == future)
    }

    @Test func oneUnreadableRecordDoesNotWipeTheLedger() throws {
        let storage = InMemoryPaceCoachLedgerStorage()
        let ledger = PaceCoachLedger(storage: storage)
        ledger.update(PaceCoachLimitRecord(key: HistorySeriesKey(owner: HistoryOwner(raw: "t:good"), windowID: "weekly"),
                                           duration: 7 * 86_400, now: start))
        let data = try #require(storage.read())
        var json = try #require(String(data: data, encoding: .utf8))
        json = json.replacingOccurrences(of: #""records":["#, with: #""records":[{"owner":7},"#)
        json = json.replacingOccurrences(of: #""counts":{"#, with: #""counts":{"futureCategory":4,"#)
        storage.write(Data(json.utf8))
        let reloaded = PaceCoachLedger(storage: storage)
        #expect(!reloaded.isReadOnly)
        #expect(reloaded.records.count == 1)
    }

    @Test func anAcceptanceIsOnePersistedUpdate() async throws {
        final class CountingStorage: PaceCoachLedgerStoring, @unchecked Sendable {
            let inner = InMemoryPaceCoachLedgerStorage()
            var writes = 0
            func read() -> Data? { inner.read() }
            func write(_ data: Data) { writes += 1; inner.write(data) }
        }
        let storage = CountingStorage()
        let ledger = PaceCoachLedger(storage: storage)
        let key = HistorySeriesKey(owner: HistoryOwner(raw: "t:x"), windowID: "weekly")
        let record = PaceCoachLimitRecord(key: key, duration: 7 * 86_400, now: start)
        ledger.update(record)
        let before = storage.writes
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        ledger.commitAcceptance(
            .warning, at: start, calendar: calendar,
            deliveries: [(key, record.lifetime, { PaceCoachRules.commitDelivery(&$0, moment: .usingVeryFast, stint: nil, at: self.start) })]
        )
        #expect(storage.writes == before + 1)
        #expect(ledger.record(for: key)?.veryFastDeliveries == [start])
        #expect(ledger.caps.counts[.warning] == 1)
    }

    // MARK: N2, N3

    @Test func categoriesCapsAndLevelsAreSeparate() {
        #expect(PaceCoachCategory.info.dailyCap == 2)
        #expect(PaceCoachMoment.usingVeryFast.level == .active)
        #expect(PaceCoachMoment.backOnPace.level == .passive)
        let settings = PaceCoachSettings(warningsEnabled: false, praiseEnabled: true, scope: [.weekly])
        #expect(!settings.isEnabled(.outOfQuotaEarly) && settings.isEnabled(.backOnPace))
    }

    @Test func aCycleEndIsRecordedWithItsExhaustion() {
        var record = fresh()
        advance(&record, 10, used: 20)
        advance(&record, 11, used: 100)
        PaceCoachRules.advance(&record, with: PaceCoachReading(
            observedAt: start.addingTimeInterval(170 * 3_600), usedPercent: 1,
            deadline: start.addingTimeInterval(14 * 86_400), duration: 7 * 86_400, newCycle: .refill
        ), tolerance: .default, evaluationGap: 3 * 86_400)
        #expect(record.previousCycle == PaceCoachCycleEnd(start: .refill, lastTier: .yellow(.fast), exhaustionObserved: true))
    }

    // MARK: N4 accounts by identity

    @Test func anExclusionFollowsTheLoginAcrossDefaultLoginChanges() async {
        let harness = PaceCoachHarness()
        await harness.read(at: 0) { $0.reading("a", weeklyUsed: 0) }
        harness.store.setPaceAccount(harness.keys[0], included: false)
        #expect(!harness.store.isPaceAccountIncluded(harness.keys[0]))
        await harness.read(at: 1) { $0.reading("b", weeklyUsed: 0) }
        #expect(harness.store.isPaceAccountIncluded(harness.keys[0]), "login B was never excluded")
        await harness.read(at: 2) { $0.reading("a", weeklyUsed: 1) }
        #expect(!harness.store.isPaceAccountIncluded(harness.keys[0]))
    }

    @Test func theAccountsPickerListsOnlyDisplayedRows() async {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        rig.extras[0].set(rig.reading("gmail", weeklyUsed: 31))
        await rig.read(rig.reading("work", weeklyUsed: 90))
        rig.advance(120)
        await rig.read(rig.reading("gmail", weeklyUsed: 32))
        let keys = rig.store.paceSelectableAccounts.map(\.key)
        #expect(keys == [rig.extras[0].accountKey], "the merged-away built-in and the remembered row are not listed")
        rig.store.setPaceAccount(rig.extras[0].accountKey, included: false)
        #expect(!rig.store.isPaceAccountIncluded(rig.key), "the merged pair is one login")
    }

    // MARK: Copy (M5, V9, V10, L5)

    @Test func durationsRoundBySize() {
        #expect(PaceCoachContent.compactEstimate(12 * 60) == "10m")
        #expect(PaceCoachContent.compactEstimate(85 * 60 + 40) == "1h\u{00A0}25m")
        #expect(PaceCoachContent.compactEstimate(5 * 3_600 + 58 * 60) == "6h")
        #expect(PaceCoachContent.compactEstimate(7 * 3_600 + 29 * 60) == "7h")
        #expect(PaceCoachContent.compactEstimate(46 * 3_600 + 10 * 60) == "1d\u{00A0}22h")
        #expect(PaceCoachContent.list(["A", "B"], more: 0) == "A and B")
        #expect(PaceCoachContent.list(["A", "B", "C"], more: 2) == "A, B, C and 2\u{00A0}more")
    }

    @Test func aMixedAuthorityGroupNeverClaimsEveryMemberReportsZero() throws {
        let now = start
        let limited = PaceCoachContent.sampleMember(.outOfQuotaEarly, account: AccountKey(providerID: .claude, accountID: .primary),
                                                    now: now, limited: true, owner: "t:1")
        let zero = PaceCoachContent.sampleMember(.outOfQuotaEarly, providerName: "Codex",
                                                 account: AccountKey(providerID: .codex, accountID: .primary),
                                                 now: now, limited: false, owner: "t:2")
        let content = try #require(PaceCoachContent.banner([limited, zero], now: now, timeZone: TimeZone(identifier: "UTC")!))
        #expect(content.title == "2 limits ran out or report 0% left")
        #expect(content.body.contains("Claude Weekly is at its limit until"))
        #expect(content.body.contains("Codex Weekly reports 0% left until"))
    }
}
