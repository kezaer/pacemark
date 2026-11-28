import Foundation
import Testing
@testable import PacemarkCore

// PR #9 fix round 7 (dev-lead decision): history handover is removed. Every engine row records
// its own live readings, a merged-away built-in included, and no history ever moves between
// rows. Astra's KTD11 repros from re-checks 5 and 6 (StaggeredAccountMergeReview,
// MixedDeadlineAccountMergeReview, SixthEdgeReview) are kept as regressions: each row keeps
// exactly its own readings.

@MainActor
struct UsageHistoryRoundSevenStoreTests {
    /// Both added accounts read the old cycle at 90%; `first` records the refill three times over
    /// 120 s, the built-in reads it once later; then `second` switches login, so the one-row
    /// merge forms with `first` shown. `refill` is what `first` reads on each of its polls.
    func staggeredMerge(refill: (DefaultLoginRig, Int) -> UsageSnapshot, builtInRefill: (DefaultLoginRig) -> UsageSnapshot)
        async throws -> (rig: DefaultLoginRig, rich: HistorySeries, late: HistorySeries) {
        let rig = DefaultLoginRig(extraLabels: ["copy-1", "copy-2"])
        let first = rig.extras[0], second = rig.extras[1]
        let original = rig.reading("a", weeklyUsed: 90, weeklyResetIn: 600)
        first.set(original)
        second.set(original)
        await rig.read(original, inOrder: [first.accountKey, second.accountKey, rig.key])
        #expect(rig.store.displayProjection(for: .codex).mergeMap.isEmpty)
        rig.advance(600)
        for poll in 0..<3 {
            rig.advance(60)
            first.set(refill(rig, poll))
            await rig.store.refreshAccount(first.accountKey, origin: .fullRefresh)
        }
        rig.advance(180)
        await rig.read(builtInRefill(rig), inOrder: [rig.key])
        let rich = try #require(rig.series(first.accountKey))
        let late = try #require(rig.series())
        second.set(rig.reading("b"))
        await rig.store.refreshAccount(second.accountKey, origin: .fullRefresh)
        #expect(rig.store.displayProjection(for: .codex).mergeMap == [rig.key: first.accountKey])
        return (rig, rich, late)
    }

    func expectOwnReadings(_ rig: DefaultLoginRig, rich: HistorySeries, late: HistorySeries) {
        let shown = rig.series(rig.extras[0].accountKey)
        #expect(shown == rich)
        #expect(rig.series() == late)
        #expect(shown?.tail.map(\.livePolls) == [3])
        #expect(shown.map { $0.tail[0].lastSeen - $0.tail[0].firstSeen } == 120)
        #expect(late.tail.map(\.livePolls) == [1])
        expectRoundTrips(rig.history.state)
    }

    /// Re-check 5 (`reenteringOneRowMergeKeepsCoverage`): the shown row keeps its own 3 polls over
    /// 120 s and the built-in its own single poll; forming the merge moves nothing.
    @Test func aStaggeredRefillKeepsEachRowsOwnReadings() async throws {
        let (rig, rich, late) = try await staggeredMerge(
            refill: { rig, _ in rig.reading("a", weeklyUsed: 1, weeklyResetIn: 605_400) },
            builtInRefill: { $0.reading("a", weeklyUsed: 1, weeklyResetIn: 605_400) }
        )
        #expect(rich.cycle.start == .refill && late.cycle.start == .refill)
        expectOwnReadings(rig, rich: rich, late: late)
    }

    /// Re-check 6 (`mixedDeadlineMergeKeepsCoverage`): one row adopts the new deadline, the other
    /// reads the refill without one. Each keeps exactly its own readings.
    @Test func aMixedDeadlineRefillKeepsEachRowsOwnReadings() async throws {
        func withoutDeadline(_ rig: DefaultLoginRig) -> UsageSnapshot {
            let sample = rig.reading("a", weeklyUsed: 0)
            return sample.replacingWindows(sample.windows.map {
                $0.kind == .weekly ? UsageWindow(kind: .weekly, utilization: 0, resetSchedule: .unresolved(.absent)) : $0
            })
        }
        let (rig, rich, late) = try await staggeredMerge(
            refill: { rig, poll in poll == 0 ? withoutDeadline(rig) : rig.reading("a", weeklyUsed: 0, weeklyResetIn: 605_400) },
            builtInRefill: withoutDeadline
        )
        #expect(rich.cycle.deadline != nil && late.cycle.deadline == nil)
        expectOwnReadings(rig, rich: rich, late: late)
    }

    /// The built-in hidden by the merge keeps recording its own readings, while notifications
    /// still come from the shown row only (`DisplayAccountsTests.aMergedPairFiresOneReminder`).
    @Test func aMergedAwayBuiltInStillRecords() async {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        rig.extras[0].set(rig.reading("gmail", weeklyUsed: 30))
        await rig.read(rig.reading("gmail", weeklyUsed: 30))
        #expect(rig.store.isMergedAway(rig.key))
        rig.advance(300)
        rig.extras[0].set(rig.reading("gmail", weeklyUsed: 31))
        await rig.read(rig.reading("gmail", weeklyUsed: 31.5))
        #expect(rig.series()?.tail.map(\.tenths) == [300, 315])
        #expect(rig.series(rig.extras[0].accountKey)?.tail.map(\.tenths) == [300, 310])
    }
}

/// Re-check 6 (`SixthEdgeReview`): the recorder-level shapes that each defeated a handover rule.
/// With no handover, recording two owners side by side gives each exactly the series it would
/// have alone.
struct UsageHistoryRoundSevenRecorderTests {
    struct Case: Sendable, CustomStringConvertible {
        let description: String
        let rich: [(minute: Double, used: Double, deadline: Double?, duration: Double)]
        let late: [(minute: Double, used: Double, deadline: Double?, duration: Double)]
    }

    static let fiveHours = 18_000.0
    static func refill(_ name: String, rich: [Double?], late: Double?, previousDelta: Double = 0, lateOldUsed: Double = 90,
                       lateDuration: Double = fiveHours, lateExtra: [(Double, Double, Double?, Double)] = []) -> Case {
        Case(
            description: name,
            rich: [(0, 90, 600, fiveHours)] + rich.enumerated().map { (11 + Double($0.offset), 0, $0.element, fiveHours) },
            late: [(0, lateOldUsed, 600 + previousDelta, fiveHours), (16, 0, late, lateDuration)] + lateExtra
        )
    }

    static let cases: [Case] = [
        refill("early row adopts a deadline after Available", rich: [nil, 18_720, 18_720], late: nil),
        refill("late row adopts a deadline after Available", rich: [nil, nil, nil], late: nil, lateExtra: [(17, 1, 19_020, fiveHours)]),
        refill("one-second jitter in the previous deadline", rich: [nil, nil, nil], late: nil, previousDelta: 1),
        refill("distinct summaries at the same previous deadline", rich: [nil, nil, nil], late: nil, lateOldUsed: 80),
        refill("deadlines 119 s apart", rich: [18_600, 18_600, 18_600], late: 18_719),
        refill("deadlines 120 s apart", rich: [18_600, 18_600, 18_600], late: 18_720),
        refill("deadlines 121 s apart", rich: [18_600, 18_600, 18_600], late: 18_721),
        refill("changed window length", rich: [18_600, 18_600, 18_600], late: 18_600, lateDuration: 18_060),
        refill("known same refill with a continuing correction", rich: [18_600, 18_721, 18_721], late: 18_600),
        Case(description: "repeated deadline after two recorded corrections",
             rich: [(0, 20, 18_000, fiveHours), (1, 20, 18_000, fiveHours), (2, 20, 18_000, fiveHours)],
             late: [(0, 20, 18_000, fiveHours), (1, 20, 18_000, fiveHours), (2, 20, 18_000, fiveHours),
                    (10, 25, 21_600, fiveHours), (20, 30, 18_000, fiveHours)]),
    ]

    @Test(arguments: cases) func eachRowKeepsExactlyItsOwnReadings(_ shape: Case) {
        let f = UsageHistoryFormatTests()
        let late = HistoryOwner(raw: "t:late")
        func observation(_ step: (minute: Double, used: Double, deadline: Double?, duration: Double)) -> HistoryObservation {
            f.observation(at: step.minute, used: step.used, deadline: step.deadline, duration: step.duration)
        }
        var shared = UsageHistoryState(), richAlone = UsageHistoryState(), lateAlone = UsageHistoryState()
        let steps = (shape.rich.map { (f.owner, $0) } + shape.late.map { (late, $0) }).sorted { $0.1.minute < $1.1.minute }
        for (owner, step) in steps { shared.record(observation(step), owner: owner) }
        for step in shape.rich { richAlone.record(observation(step), owner: f.owner) }
        for step in shape.late { lateAlone.record(observation(step), owner: late) }
        #expect(f.series(shared) == f.series(richAlone))
        #expect(f.series(shared, owner: late) == f.series(lateAlone, owner: late))
        expectRoundTrips(shared)
    }
}
