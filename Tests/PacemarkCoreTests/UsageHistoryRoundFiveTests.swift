import Foundation
import Testing
@testable import PacemarkCore

// PR #9 fix round 5. Astra's re-check 4 probes (FourthBoundaryReview.swift on 226eec6) ported.
// Each fails at runtime on 226eec6 unless its comment says otherwise.

@MainActor
struct UsageHistoryRoundFiveTests {
    let f = UsageHistoryFormatTests()
    let target = HistoryOwner(raw: "t:target")

    func decoded(_ state: UsageHistoryState) throws -> UsageHistoryState {
        guard case .state(let loaded) = UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) else {
            Issue.record("the history did not decode")
            throw CancellationError()
        }
        #expect(loaded == state)
        return loaded
    }

    // MARK: 1. Handover keeps a recorded successor cycle

    /// Probe `confirmedAvailableRefillIsNewerAcrossHandover`: after a confirmed refill to
    /// "Available" (90% → 0%, no deadline), a handover in either direction keeps the new cycle,
    /// not the expired 90% one that covers more time and has the larger deadline.
    @Test func aRefillWithoutADeadlineWinsTheHandoverBothWays() throws {
        var state = UsageHistoryState()
        for minute in [0.0, 5, 10] {
            state.record(f.observation(at: minute, used: 90, deadline: 18_000, duration: 18_000), owner: target)
        }
        state.handOver(from: target, to: f.owner)
        let outcome = state.record(f.observation(at: 301, used: 0, deadline: nil, duration: 18_000), owner: f.owner)
        #expect(outcome.cycle == .began(.refill))
        let fresh = f.series(state)
        var reverse = state
        state.handOver(from: f.owner, to: target)
        reverse.handOver(from: target, to: f.owner)
        #expect(f.series(try decoded(state), owner: target).cycle == fresh.cycle)
        #expect(f.series(state, owner: target).tail.map(\.tenths) == [0])
        #expect(f.series(try decoded(reverse)) == fresh)
    }

    /// Probe `handoverKeepsRecordedLaterCycleAfterBackwardCorrection`: a backward deadline
    /// correction the recorder confirmed as a new cycle is kept in either direction, though its
    /// deadline is earlier.
    @Test func aBackwardCorrectionWinsTheHandoverBothWays() throws {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 30, deadline: 18_000, duration: 18_000), owner: target)
        state.handOver(from: target, to: f.owner)
        #expect(state.record(f.observation(at: 60, used: 41, deadline: 14_400, duration: 18_000), owner: f.owner).cycle
            == .began(.unknown))
        let fresh = f.series(state)
        var reverse = state
        state.handOver(from: f.owner, to: target)
        reverse.handOver(from: target, to: f.owner)
        #expect(f.series(try decoded(state), owner: target).tail.last?.tenths == 410)
        #expect(f.series(state, owner: target).cycle == fresh.cycle)
        #expect(f.series(try decoded(reverse)) == fresh)
    }

    /// The successor rule needs a recorded transition after the other's last reading. Two
    /// first observations of different cycles still fall back to the later deadline. Passes on
    /// 226eec6 too.
    @Test func withoutARecordedTransitionTheLaterDeadlineStillWins() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 70), owner: target)
        state.record(f.observation(at: 7 * 1_440 + 5, used: 2, deadline: 2 * UsageHistoryFormatTests.week), owner: f.owner)
        #expect(f.series(state).cycle.start == .firstObservation)
        var reverse = state
        state.handOver(from: f.owner, to: target)
        reverse.handOver(from: target, to: f.owner)
        #expect(f.series(state, owner: target).tail.map(\.tenths) == [20])
        #expect(f.series(reverse).tail.map(\.tenths) == [20])
    }

    // MARK: 2. The summary keeps its checkpoint anchor

    /// Probe `persistedFractionHasAnObservationUsingSummarysTimeline`: the bins keep their anchor
    /// through a 30 s correction (jitter on a 1-hour window). The closed cycle's summary stores
    /// that anchor, so after a round trip checkpoint 0's fraction is located from the decoded
    /// summary alone, and it holds the reading the checkpoint reports.
    @Test func aDecodedSummaryLocatesItsFractions() throws {
        var state = UsageHistoryState()
        var readings: [(time: Int64, tenths: UInt16)] = []
        let start = UsageHistoryFormatTests.start.historySeconds
        for index in 0..<97 {
            let second = index == 0 ? 10 : 600 + 20 * index
            state.record(f.observation(at: Double(second) / 60, used: Double(index + 1) / 10, deadline: 3_600, duration: 3_600),
                         owner: f.owner)
            readings.append((start + Int64(second), UInt16(index + 1)))
        }
        state.record(f.observation(at: 44, used: 40, deadline: 3_630, duration: 3_600), owner: f.owner)
        let anchor = try #require(f.series(state).cycle.binAnchor)
        #expect(anchor == start)
        state.record(f.observation(at: 61, used: 0, deadline: 7_230, duration: 3_600), owner: f.owner)
        let summary = try #require(f.series(try decoded(state)).previous)
        #expect(summary.anchor == anchor)
        #expect(summary.deadline.map { $0 - summary.duration } == start + 30)
        #expect(summary.checkpoints[0] == 1)
        #expect(readings.contains { summary.fractionSpan(0).contains($0.time) && $0.tenths == summary.checkpoints[0] })
    }

    /// Probe `all48FractionsMatchActualReadingsAgainstPinnedAnchor`, checked through the codec:
    /// the bins are laid out while the deadline reads 30 s late, then it settles back (jitter
    /// within the 37 s tolerance on a 1-hour window). Readings rise every 5 s, so each checkpoint
    /// is the last reading of its fraction. Every one of the 48 decoded checkpoints is a reading
    /// inside the fraction the decoded summary names; deadline − duration would name spans 30 s
    /// early that miss them.
    @Test func everyDecodedCheckpointIsAReadingInsideItsFraction() throws {
        var state = UsageHistoryState()
        var readings: [(time: Int64, tenths: UInt16)] = []
        let start = UsageHistoryFormatTests.start.historySeconds
        for second in stride(from: 1, to: 3_600, by: 5) {
            let value = UInt16(second / 5)
            state.record(f.observation(at: Double(second) / 60, used: Double(value) / 10,
                                       deadline: second < 600 ? 3_630 : 3_600, duration: 3_600), owner: f.owner)
            readings.append((start + Int64(second), value))
        }
        #expect(f.series(state).cycle.binAnchor == start + 30)
        let outcome = state.record(f.observation(at: 3_605.0 / 60, used: 0, deadline: 7_200, duration: 3_600), owner: f.owner)
        #expect(outcome.cycle == .began(.refill))
        let summary = try #require(f.series(try decoded(state)).previous)
        #expect(summary.anchor == start + 30)
        for (index, checkpoint) in summary.checkpoints.enumerated() {
            let span = summary.fractionSpan(index)
            #expect(readings.contains { span.contains($0.time) && $0.tenths == checkpoint }, "fraction \(index)")
        }
    }

    /// The decoder refuses a summary anchor outside what deadline − duration or a first reading
    /// can produce, and keeps one that differs from deadline − duration.
    @Test func theSummaryAnchorIsStoredAndValidated() throws {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 70), owner: f.owner)
        state.record(f.observation(at: 7 * 1_440 + 5, used: 2, deadline: 2 * UsageHistoryFormatTests.week), owner: f.owner)
        let key = f.series(state).key
        state.series[key]?.previous?.anchor += 17
        let loaded = try decoded(state)
        #expect(f.series(loaded).previous?.anchor == f.series(state).previous?.anchor)
        state.series[key]?.previous?.anchor = HistoryLimits.validBinAnchors.lowerBound - 1
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) == .blocked)
    }

    // MARK: 3. A first deadline is an adoption, not jitter

    /// Probe `aNewDeadlineCloseToTheIdleAnchorStillClearsIdleBins`: 100 zero-use weekly readings
    /// with no deadline, then a first deadline only 60 s from the idle anchor. The idle bins are
    /// cleared and the first new bin counts exactly the one plateau folded after adoption.
    @Test func aFirstDeadlineClearsTheIdleBinsHoweverClose() {
        var state = UsageHistoryState()
        for index in 0..<100 {
            state.record(f.observation(at: Double(index) * 21, used: 0, deadline: nil), owner: f.owner)
        }
        let before = f.series(state)
        #expect(before.bins[0].isObserved)
        #expect(before.cycle.deadline == nil)
        state.record(f.observation(at: 2_100, used: 12, deadline: UsageHistoryFormatTests.week + 60), owner: f.owner)
        let after = f.series(state)
        #expect(after.cycle.binAnchor == UsageHistoryFormatTests.start.historySeconds + 60)
        #expect(after.bins[0].livePolls == 1)
        #expect(after.bins.filter(\.isObserved).count == 1)
        expectRoundTrips(state)
    }

    /// Probe `preAnchorPollIsExcludedOnCompaction`: passes on 226eec6 too. A reading before the
    /// bins' anchor is not folded into bin 0.
    @Test func aReadingBeforeTheAnchorIsNotBinned() {
        var state = UsageHistoryState()
        for index in 0..<99 {
            state.record(f.observation(at: Double(index) / 3, used: Double(index) / 10, deadline: index < 96 ? 3_600 : 3_630,
                                       duration: 3_600), owner: f.owner)
        }
        #expect(f.series(state).totalLivePolls == 97)
        #expect(f.series(state).bins[0].livePolls == 1)
        expectRoundTrips(state)
    }
}
