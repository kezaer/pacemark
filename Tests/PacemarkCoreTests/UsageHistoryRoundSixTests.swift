import Foundation
import Testing
@testable import PacemarkCore

// PR #9 fix round 6. Astra's re-check 5 repro (StaggeredAccountMergeReview.swift on e8e4678)
// ported: two rows that observe the same refill at different times are the same cycle, so the
// handover keeps the one with more coverage, not the one that saw the refill later. Each fails
// at runtime on e8e4678 unless its comment says otherwise.

@MainActor
struct UsageHistoryRoundSixTests {
    let f = UsageHistoryFormatTests()
    let late = HistoryOwner(raw: "t:late")
    let week = UsageHistoryFormatTests.week

    func decoded(_ state: UsageHistoryState) throws -> UsageHistoryState {
        guard case .state(let loaded) = UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) else {
            Issue.record("the history did not decode")
            throw CancellationError()
        }
        #expect(loaded == state)
        return loaded
    }

    /// Both owners saw the old cycle at 90%. `f.owner` records the refill at minute 11 and polls
    /// it three times over 120 s; `late` first reads the same new cycle at minute 16.
    func staggeredRefill(deadline: TimeInterval?, old: TimeInterval, duration: TimeInterval) -> UsageHistoryState {
        var state = UsageHistoryState()
        for owner in [f.owner, late] {
            state.record(f.observation(at: 0, used: 90, deadline: old, duration: duration), owner: owner)
        }
        for minute in [11.0, 12, 13] {
            state.record(f.observation(at: minute, used: 1, deadline: deadline, duration: duration), owner: f.owner)
        }
        state.record(f.observation(at: 16, used: 1, deadline: deadline, duration: duration), owner: late)
        return state
    }

    func expectRichKept(_ state: UsageHistoryState, owner: HistoryOwner, rich: HistorySeries) throws {
        let kept = f.series(try decoded(state), owner: owner)
        var expected = rich
        expected.owner = owner
        #expect(kept == expected)
        #expect(kept.observedCoverage == 120)
        #expect(kept.totalLivePolls == 3)
    }

    /// A weekly refill with a new deadline, seen by one row two minutes before the other:
    /// both directions keep the row with 120 s and 3 polls.
    @Test func aStaggeredRefillWithADeadlineKeepsCoverageBothWays() throws {
        let state = staggeredRefill(deadline: 10 * 60 + week, old: 10 * 60, duration: week)
        let rich = f.series(state), sparse = f.series(state, owner: late)
        #expect(rich.cycle.start == .refill && sparse.cycle.start == .refill)
        #expect(rich.cycle.deadline == sparse.cycle.deadline && rich.previous == sparse.previous)
        #expect(sparse.cycle.firstObserved > rich.lastSeen)
        var forward = state, reverse = state
        forward.handOver(from: f.owner, to: late)
        reverse.handOver(from: late, to: f.owner)
        try expectRichKept(forward, owner: late, rich: rich)
        try expectRichKept(reverse, owner: f.owner, rich: rich)
    }

    /// The same with a refill back to "Available" (no deadline on either side, same previous
    /// cycle): both directions keep the row with more coverage.
    @Test func aStaggeredRefillToAvailableKeepsCoverageBothWays() throws {
        let state = staggeredRefill(deadline: nil, old: 10 * 60, duration: UsageHistoryFormatTests.fiveHours)
        let rich = f.series(state), sparse = f.series(state, owner: late)
        #expect(rich.cycle.start == .refill && sparse.cycle.start == .refill)
        #expect(rich.cycle.deadline == nil && sparse.cycle.deadline == nil)
        var forward = state, reverse = state
        forward.handOver(from: f.owner, to: late)
        reverse.handOver(from: late, to: f.owner)
        try expectRichKept(forward, owner: late, rich: rich)
        try expectRichKept(reverse, owner: f.owner, rich: rich)
    }

    /// The identity rule itself: deadlines within the jitter tolerance (120 s for an exact weekly
    /// deadline) are one cycle, beyond it they are not. `identifySameCycle` is new, so on e8e4678
    /// this runs against a stub that returns false.
    @Test func deadlinesWithinTheJitterToleranceAreOneCycle() {
        let state = staggeredRefill(deadline: 10 * 60 + week, old: 10 * 60, duration: week)
        var jittered = state
        jittered.series[f.series(state, owner: late).key]?.cycle.deadline? += 90
        #expect(UsageHistoryState.identifySameCycle(f.series(jittered), f.series(jittered, owner: late)))
        jittered.series[f.series(state, owner: late).key]?.cycle.deadline? += 60
        #expect(!UsageHistoryState.identifySameCycle(f.series(jittered), f.series(jittered, owner: late)))
    }

    /// Astra's store-level repro (`reenteringOneRowMergeKeepsCoverage`): one added account
    /// records the refill three times over 120 s, the built-in reads it once later; when the
    /// one-row merge re-forms, the shown row keeps 120 s and 3 polls.
    @Test func reenteringTheOneRowMergeKeepsCoverage() async throws {
        let rig = DefaultLoginRig(extraLabels: ["copy-1", "copy-2"])
        let first = rig.extras[0], second = rig.extras[1]
        let original = rig.reading("a", weeklyUsed: 90, weeklyResetIn: 600)
        first.set(original)
        second.set(original)
        await rig.read(original, inOrder: [first.accountKey, second.accountKey, rig.key])
        #expect(rig.store.displayProjection(for: .codex).mergeMap.isEmpty)
        rig.advance(600)
        for _ in 0..<3 {
            rig.advance(60)
            first.set(rig.reading("a", weeklyUsed: 1, weeklyResetIn: 605_400))
            await rig.store.refreshAccount(first.accountKey, origin: .fullRefresh)
        }
        rig.advance(180)
        await rig.read(rig.reading("a", weeklyUsed: 1, weeklyResetIn: 605_400), inOrder: [rig.key])
        let rich = try #require(rig.series(first.accountKey))
        let sparse = try #require(rig.series())
        #expect(rich.cycle.start == .refill && sparse.cycle.start == .refill)
        #expect(rich.cycle.deadline == sparse.cycle.deadline && rich.previous == sparse.previous)
        #expect(rich.observedCoverage == 120 && rich.totalLivePolls == 3 && sparse.totalLivePolls == 1)
        second.set(rig.reading("b"))
        await rig.store.refreshAccount(second.accountKey, origin: .fullRefresh)
        #expect(rig.store.displayProjection(for: .codex).mergeMap == [rig.key: first.accountKey])
        let shown = try #require(rig.series(first.accountKey))
        #expect(shown.observedCoverage == 120)
        #expect(shown.totalLivePolls == 3)
    }
}
