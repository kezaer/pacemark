import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 package 2: the pure moment rules (§3.2, R3–R5) and the banner copy (§3.6, R3), both
/// directions, single and grouped.
@MainActor
struct PaceCoachRulesTests {
    let start = Date(timeIntervalSince1970: 1_798_934_400)
    let week: TimeInterval = 7 * 86_400
    let owner = HistoryOwner(raw: "t:test")

    func reading(_ hours: Double, used: Double, limited: Bool = false, gap: Bool = false,
                 newCycle: HistoryCycleStart? = nil, deadline: TimeInterval? = nil) -> PaceCoachReading {
        PaceCoachReading(observedAt: start.addingTimeInterval(hours * 3_600), usedPercent: used,
                         deadline: start.addingTimeInterval(deadline ?? week), duration: week, isLimited: limited,
                         breaksContinuity: gap, newCycle: newCycle)
    }

    func fresh() -> PaceCoachLimitRecord {
        PaceCoachLimitRecord(key: HistorySeriesKey(owner: owner, windowID: "weekly"), duration: week, now: start)
    }

    /// Hourly at `perDay` %/day from hour `from` through `to`.
    func drive(_ record: inout PaceCoachLimitRecord, perDay: Double, from: Double, to: Double, offset: Double = 0,
               tolerance: PaceTolerance = .default) {
        for hours in stride(from: from, through: to, by: 1) {
            PaceCoachRules.advance(&record, with: reading(hours, used: offset + hours / 24 * perDay), tolerance: tolerance,
                                   evaluationGap: 3 * 3_600)
        }
    }

    func moments(_ record: PaceCoachLimitRecord) -> [PaceCoachMoment] { record.owed.map(\.moment) }

    // MARK: W1

    @Test func veryFastIsOwedWhenRedFastIsConfirmedAfterTheGate() {
        var record = fresh()
        drive(&record, perDay: 26, from: 0, to: 31)
        #expect(moments(record).isEmpty)
        drive(&record, perDay: 26, from: 32, to: 32)
        #expect(moments(record) == [.usingVeryFast])
        #expect(record.owed.first?.stintStartedAt == record.tier?.stint?.startedAt)
    }

    @Test func aNarrowerBelowPaceBandCanTriggerTheFastCalloutEarlier() {
        let tolerance = PaceTolerance(below: .init(greenLimit: 3, yellowLimit: 5), above: .default)
        var fast = fresh()
        var slow = fresh()
        drive(&fast, perDay: 21.5, from: 0, to: 48, tolerance: tolerance)
        drive(&slow, perDay: 7, from: 0, to: 48, tolerance: tolerance)
        #expect(fast.tier?.confirmed == .red(.fast))
        #expect(moments(fast) == [.usingVeryFast])
        #expect(slow.tier?.confirmed == .yellow(.slow))
        #expect(moments(slow).isEmpty)
    }

    @Test func aRedStintAdoptedAtTheBaselineOwesNothing() {
        var record = fresh()
        drive(&record, perDay: 30, from: 40, to: 60)
        #expect(record.tier?.confirmed == .red(.fast))
        #expect(moments(record).isEmpty)
    }

    @Test func veryFastRespectsItsCooldownAndTwoPerCycle() {
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 32)
        let owed = try! #require(record.owed.first)
        let now = start.addingTimeInterval(32 * 3_600)
        #expect(PaceCoachRules.isProposable(owed, in: record, now: now))
        PaceCoachRules.commitDelivery(&record, moment: .usingVeryFast, stint: owed.stintStartedAt, at: now)
        #expect(record.owed.isEmpty)
        // A second stint inside D/7 (one day) waits; after it, it may go; a third never does.
        let second = PaceCoachOwed(moment: .usingVeryFast, stintStartedAt: now.addingTimeInterval(3_600), evidenceAt: now)
        record.owed = [second]
        #expect(!PaceCoachRules.isProposable(second, in: record, now: now.addingTimeInterval(20 * 3_600)))
        #expect(PaceCoachRules.isProposable(second, in: record, now: now.addingTimeInterval(25 * 3_600)))
        record.veryFastDeliveries.append(now.addingTimeInterval(25 * 3_600))
        #expect(!PaceCoachRules.isProposable(second, in: record, now: now.addingTimeInterval(60 * 3_600)))
    }

    @Test func anOwedVeryFastExpiresWithItsStintOrAContinuityBreak() {
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 32)
        var gapped = record
        PaceCoachRules.advance(&gapped, with: reading(33, used: 41.25, gap: true), tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(moments(gapped).isEmpty)
        // An evaluation gap (a row that was merged away) counts as a break too.
        var resumed = record
        PaceCoachRules.advance(&resumed, with: reading(40, used: 50), tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(moments(resumed).isEmpty)
    }

    // MARK: W2

    @Test func underPaceUsesTheMetersSlowToleranceAndWaitsForConfirmation() {
        let narrowSlow = PaceTolerance(below: .init(greenLimit: 15, yellowLimit: 30),
                                       above: .init(greenLimit: 3, yellowLimit: 5))
        let wideSlow = PaceTolerance(below: narrowSlow.above, above: narrowSlow.below)
        let cases: [(PaceTolerance, [PaceCoachMoment])] = [(narrowSlow, [.usingVerySlowly]), (wideSlow, [])]
        for (tolerance, expected) in cases {
            var record = fresh()
            for hour in 83...86 {
                PaceCoachRules.advance(&record, with: reading(Double(hour), used: 45.5), tolerance: tolerance,
                                       evaluationGap: 10_800)
                if hour < 86 { #expect(moments(record).isEmpty) }
            }
            #expect(moments(record) == expected)
        }
    }

    @Test func underPaceBaselinesSilentlyOnFirstReadingNewCycleAndToleranceChange() {
        var record = fresh()
        PaceCoachRules.advance(&record, with: reading(85, used: 1), tolerance: .default, evaluationGap: 10_800)
        #expect(record.tier?.confirmed == .red(.slow))
        #expect(moments(record).isEmpty)

        PaceCoachRules.advance(&record, with: reading(86, used: 1),
                               tolerance: .init(greenLimit: 5, yellowLimit: 10), evaluationGap: 10_800)
        #expect(record.tier?.confirmed == .red(.slow))
        #expect(moments(record).isEmpty)

        PaceCoachRules.advance(&record, with: reading(255, used: 0, newCycle: .refill, deadline: 2 * week),
                               tolerance: .default, evaluationGap: 10_800)
        #expect(record.cycleIndex == 1)
        #expect(record.tier?.confirmed == .red(.slow))
        #expect(moments(record).isEmpty)
    }

    // MARK: W3

    @Test func outOfQuotaIsOwedOnceAndReplacesVeryFast() {
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 32)
        PaceCoachRules.advance(&record, with: reading(33, used: 100, limited: true), tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(moments(record) == [.outOfQuotaEarly])
        PaceCoachRules.commitDelivery(&record, moment: .outOfQuotaEarly, stint: nil, at: start)
        PaceCoachRules.advance(&record, with: reading(34, used: 100, limited: true), tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(moments(record).isEmpty)
        #expect(record.outOfQuotaDelivered)
    }

    @Test func outOfQuotaNeedsTenPercentOfTheWindowLeft() {
        var record = fresh()
        PaceCoachRules.advance(&record, with: reading(150, used: 85), tolerance: .default, evaluationGap: 3 * 3_600)
        PaceCoachRules.advance(&record, with: reading(152, used: 100), tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(moments(record).isEmpty, "e = 0.905")
        #expect(record.tier?.exhaustionObserved == true, "R3: exhaustion is recorded whether or not W3 is sent")
    }

    @Test func anOwedOutOfQuotaExpiresWhenTheLimitIsNoLongerExhausted() {
        var record = fresh()
        PaceCoachRules.advance(&record, with: reading(10, used: 20), tolerance: .default, evaluationGap: 3 * 3_600)
        PaceCoachRules.advance(&record, with: reading(11, used: 100), tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(moments(record) == [.outOfQuotaEarly])
        PaceCoachRules.advance(&record, with: reading(12, used: 99), tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(moments(record).isEmpty)
    }

    // MARK: P2

    @Test func backOnPaceNeedsARedStintThatRecoversIntoGreen() {
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 40)
        for hours in stride(from: 41.0, through: 80, by: 1) {
            PaceCoachRules.advance(&record, with: reading(hours, used: 50), tolerance: .default, evaluationGap: 3 * 3_600)
        }
        #expect(record.owed.map(\.moment) == [.usingVeryFast, .backOnPace].filter { $0 == .backOnPace })
        #expect(record.owed.first?.direction == .fast)
    }

    @Test func aYellowStintEarnsNoPraise() {
        var record = fresh()
        // 22%/day: yellow fast from about hour 22, never red, then idle back to green.
        drive(&record, perDay: 22, from: 0, to: 40)
        #expect(record.tier?.confirmed == .yellow(.fast))
        for hours in stride(from: 41.0, through: 70, by: 1) {
            PaceCoachRules.advance(&record, with: reading(hours, used: 36.7), tolerance: .default, evaluationGap: 3 * 3_600)
        }
        #expect(record.tier?.confirmed == .green)
        #expect(moments(record).isEmpty)
    }

    @Test func praiseExpiresSixHoursAfterItsEvidence() throws {
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 40)
        for hours in stride(from: 41.0, through: 80, by: 1) {
            PaceCoachRules.advance(&record, with: reading(hours, used: 50), tolerance: .default, evaluationGap: 3 * 3_600)
        }
        let owed = try #require(record.owed.first { $0.moment == .backOnPace })
        #expect(PaceCoachRules.isProposable(owed, in: record, now: owed.evidenceAt.addingTimeInterval(5 * 3_600)))
        #expect(!PaceCoachRules.isProposable(owed, in: record, now: owed.evidenceAt.addingTimeInterval(6 * 3_600)))
    }

    @Test func w3OutranksW1OutranksP2() {
        let now = start
        let owed = [
            PaceCoachOwed(moment: .backOnPace, stintStartedAt: now, evidenceAt: now),
            PaceCoachOwed(moment: .usingVeryFast, stintStartedAt: now, evidenceAt: now),
            PaceCoachOwed(moment: .outOfQuotaEarly, stintStartedAt: nil, evidenceAt: now),
        ]
        #expect(PaceCoachRules.strongest(owed)?.moment == .outOfQuotaEarly)
        #expect(PaceCoachRules.strongest(Array(owed.prefix(2)))?.moment == .usingVeryFast)
    }

    // MARK: Mute and cycles (R3)

    @Test func aMuteLiftsOnRefillButNotOnACorrection() {
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 32)
        record.mute = PaceCoachMute(cycleIndex: record.cycleIndex, deadline: record.cycleDeadline, mutedAt: start)
        #expect(record.isMuted)
        var corrected = record
        PaceCoachRules.advance(&corrected, with: reading(33, used: 41, newCycle: .unknown, deadline: week + 3 * 3_600),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(corrected.isMuted, "a correction before the muted deadline keeps the mute")
        var refilled = record
        PaceCoachRules.advance(&refilled, with: reading(168.5, used: 1, newCycle: .refill, deadline: 2 * week),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(!refilled.isMuted)
        var skipped = record
        PaceCoachRules.advance(&skipped, with: reading(3 * 168, used: 1, newCycle: .unknown, deadline: 4 * week),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(skipped.isMuted, "M2: a skipped cycle is not refill evidence")
    }

    @Test func aNewCycleClearsDeliveriesAndOwed() {
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 32)
        PaceCoachRules.commitDelivery(&record, moment: .usingVeryFast, stint: record.owed.first?.stintStartedAt, at: start)
        PaceCoachRules.advance(&record, with: reading(168.5, used: 1, newCycle: .refill, deadline: 2 * week),
                               tolerance: .default, evaluationGap: 3 * 3_600)
        #expect(record.cycleIndex == 1)
        #expect(record.veryFastDeliveries.isEmpty && record.deliveredInStint.isEmpty && record.owed.isEmpty)
    }

    @Test func aToleranceChangeNeverOwesAnything() {
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 20)
        for hours in stride(from: 21.0, through: 30, by: 1) {
            PaceCoachRules.advance(&record, with: reading(hours, used: hours / 24 * 30),
                                   tolerance: PaceTolerance(greenLimit: 1, yellowLimit: 2), evaluationGap: 3 * 3_600)
        }
        #expect(record.tier?.confirmed == .red(.fast))
        #expect(moments(record).isEmpty, "a slider change rebaselines silently")
    }

    // MARK: Ledger

    @Test func theLedgerRoundTripsEveryField() {
        let storage = InMemoryPaceCoachLedgerStorage()
        let ledger = PaceCoachLedger(storage: storage)
        var record = fresh()
        drive(&record, perDay: 30, from: 0, to: 33, tolerance: DemoFixture.asymmetricPaceSettings.tolerance)
        record.mute = PaceCoachMute(cycleIndex: 0, deadline: start, mutedAt: start)
        record.veryFastDeliveries = [start]
        record.deliveredInStint = [.backOnPace: start]
        record.owed.append(PaceCoachOwed(moment: .backOnPace, stintStartedAt: start, evidenceAt: start, direction: .slow))
        ledger.update(record)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        ledger.noteAccepted(.praise, at: start, calendar: calendar)
        let reloaded = PaceCoachLedger(storage: storage)
        #expect(reloaded.record(for: record.key) == record)
        #expect(reloaded.caps == ledger.caps)
    }

    @Test func theLedgerDropsRecordsNobodyEvaluatesAndUnknownOwners() {
        let ledger = PaceCoachLedger()
        ledger.update(fresh())
        ledger.prune(now: start.addingTimeInterval(13 * 86_400))
        #expect(ledger.records.count == 1)
        ledger.prune(now: start.addingTimeInterval(15 * 86_400))
        #expect(ledger.records.isEmpty)
        ledger.update(fresh())
        ledger.retain(owners: [HistoryOwner(raw: "t:other")])
        #expect(ledger.records.isEmpty)
    }
}

/// §3.6 as amended by R3: the copy, both directions, single and grouped.
struct PaceCoachContentTests {
    let now = Date(timeIntervalSince1970: 1_798_934_400 + 32 * 3_600)
    let start = Date(timeIntervalSince1970: 1_798_934_400)
    let utc = TimeZone(identifier: "UTC")!
    let posix = Locale(identifier: "en_US_POSIX")

    func member(
        _ moment: PaceCoachMoment, used: Double, limited: Bool = false, precision: ResetPrecision = .exact,
        kind: WindowKind = .weekly, account: String = "primary", label: String? = nil, direction: MenuBarPace.Direction? = nil,
        owner: String = "t:a", duration: TimeInterval = 7 * 86_400, elapsed: TimeInterval? = nil
    ) -> PaceCoachMember {
        let cycleStart = elapsed.map { now.addingTimeInterval(-$0) } ?? start
        let reading = PaceCoachReading(observedAt: now, usedPercent: used, deadline: cycleStart.addingTimeInterval(duration),
                                       duration: duration, resetPrecision: precision, isLimited: limited)
        return PaceCoachMember(
            ref: PaceLimitRef(slot: AccountKey(providerID: .claude, accountID: AccountID(account)), owner: HistoryOwner(raw: owner),
                              windowID: kind.persistentID),
            moment: moment, cycleIndex: 0, stintStartedAt: moment == .outOfQuotaEarly ? nil : start, evidenceAt: now,
            kind: kind, providerName: "Claude", accountLabel: label, reading: reading, direction: direction, revision: 0
        )
    }

    func banner(_ members: [PaceCoachMember]) -> NotificationContent {
        PaceCoachContent.banner(members, now: now, timeZone: utc, locale: posix)!
    }

    func plain(_ text: String) -> String { text.spaced }

    @Test func veryFastGivesTheProjectedRunOut() {
        let content = banner([member(.usingVeryFast, used: 40)])
        #expect(content.title == "Claude Weekly is running out fast")
        // 40% used at e = 0.19: 60% left lasts 1.5 × 32 h = 48 h, 88 h before the reset.
        #expect(content.body.spaced == "At this rate it runs out in about 2 days, about 3 days 16 hours before it resets.")
        #expect(content.level == .active)
    }

    // P9
    @Test func calloutsUsePopoverLimitNamesAndReadCompactTimesAloud() {
        let weekly = banner([member(.usingVeryFast, used: 41, label: "Work")])
        #expect(weekly.calloutText == "Weekly runs out in about 1d 22h")
        #expect(weekly.calloutAnnouncement == "Weekly runs out in about 1 day 22 hours")

        let session = banner([member(.usingVeryFast, used: 48, kind: .fiveHour, duration: 5 * 3_600, elapsed: 2 * 3_600)])
        #expect(session.calloutText == "5h runs out in about 2h 10m")
        #expect(session.calloutAnnouncement == "5 hours runs out in about 2 hours 10 minutes")

        let fable = banner([member(.usingVerySlowly, used: 1, kind: .other("Weekly (Fable)"), label: "Work",
                                   elapsed: 84 * 3_600)])
        #expect(fable.calloutText == "Fable: 99% left, half the week gone")
        #expect(banner([member(.backOnPace, used: 19)]).calloutText == "Weekly is back on pace")
        #expect(banner([member(.outOfQuotaEarly, used: 100, limited: true)]).calloutText == "Weekly limit reached")
        #expect(banner([member(.outOfQuotaEarly, used: 100)]).calloutText == "Weekly reports 0% left")
    }

    @Test func accountAlertsAndRemindersUseStandaloneCalloutReadings() {
        let claude = AccountKey(providerID: .claude, accountID: .primary)
        let codex = AccountKey(providerID: .codex, accountID: .primary)
        let signOut = SignOutCallout.content(for: claude, accountLabel: "Work", outcome: .claudeLoginRequired, episode: UUID())
        let banked = NotificationContent.bankedReset(.init(account: codex, count: 2, previousCount: 1), accountLabel: "Work")
        let reminder = NotificationContent.reminderSample(rule: .init(amount: 1, unit: .hours, threshold: 25),
                                                          kind: .fiveHour, account: claude, now: now)
        #expect(signOut.calloutText == "Signed out, sign in again")
        #expect(banked.calloutText == "Banked a reset, 2 now")
        #expect(reminder.calloutText == "25% of 5h is still unused")
        #expect(reminder.calloutAnnouncement == "25% of 5 hours is still unused")
    }

    @Test func outOfQuotaSaysLimitReachedOnlyWhenTheSourceSaysSo() {
        #expect(banner([member(.outOfQuotaEarly, used: 100, limited: true)]).title == "Claude Weekly: limit reached")
        #expect(banner([member(.outOfQuotaEarly, used: 100)]).title == "Claude Weekly reports 0% left")
        #expect(plain(banner([member(.outOfQuotaEarly, used: 100)]).body) == "It resets Sunday at 12:00 AM, in 5 days 16 hours.")
    }

    @Test func aDayOnlyDeadlineNamesTheDayWithoutAClock() {
        let content = banner([member(.outOfQuotaEarly, used: 100, precision: .day)])
        #expect(content.body == "It resets on Sunday.")
        let praise = banner([member(.backOnPace, used: 30, precision: .day, direction: .fast)])
        #expect(praise.body == "Usage slowed to an even rate. 70% left until it resets on Sunday.")
    }

    @Test func backOnPaceNamesTheDirectionAndIsSilent() {
        let fast = banner([member(.backOnPace, used: 19, direction: .fast)])
        #expect(fast.title == "Claude Weekly is back on pace")
        #expect(fast.body.spaced == "Usage slowed to an even rate. 81% left with 5 days 16 hours to go.")
        #expect(fast.level == .passive)
        let slow = banner([member(.backOnPace, used: 19, direction: .slow)])
        #expect(slow.body.spaced == "Usage caught up with an even rate. 81% left with 5 days 16 hours to go.")
    }

    @Test func aLabelNamesTheAccount() {
        #expect(banner([member(.usingVeryFast, used: 40, label: "Work")]).title == "Claude Weekly (Work) is running out fast")
    }

    @Test func groupedBannersMergePerAccountThenListThree() {
        let members = [
            member(.usingVeryFast, used: 40, kind: .weekly, account: "a", label: "Work", owner: "t:1"),
            member(.usingVeryFast, used: 40, kind: .fiveHour, account: "a", label: "Work", owner: "t:1"),
            member(.usingVeryFast, used: 40, kind: .weekly, account: "b", label: "Home", owner: "t:2"),
            member(.usingVeryFast, used: 40, kind: .weekly, account: "c", label: "Lab", owner: "t:3"),
            member(.usingVeryFast, used: 40, kind: .weekly, account: "d", label: "Ops", owner: "t:4"),
        ]
        let content = banner(members)
        #expect(content.title == "5 limits are running out fast")
        #expect(content.body.spaced == "Claude (Work): 5h runs out in about 2 days and Weekly runs out in about 2 days; Claude Weekly (Home) runs out in about 2 days; and 2 more.")
        #expect(content.payload?.limits.count == 5)
    }

    @Test func mixedWarningsSayWhichIsWhich() {
        let content = banner([
            member(.usingVeryFast, used: 40, kind: .weekly, account: "a", owner: "t:1"),
            member(.outOfQuotaEarly, used: 100, kind: .fiveHour, account: "b", owner: "t:2"),
        ])
        #expect(content.title == "2 limits need attention")
        #expect(plain(content.body) == "Claude Weekly runs out in about 2 days and Claude 5h reports 0% left until Sunday at 12:00 AM.")
        let praise = banner([
            member(.backOnPace, used: 20, account: "a", owner: "t:1"),
            member(.backOnPace, used: 20, account: "b", owner: "t:2"),
        ])
        #expect(praise.title == "2 limits are back on pace")
        #expect(praise.level == .passive)
    }

}
