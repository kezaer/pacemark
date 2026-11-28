import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 §1, R3 and R10: the pure recording rules.
struct UsageHistoryRecorderTests {
    static let start = Date(timeIntervalSince1970: 1_798_934_400)
    static let week: TimeInterval = 7 * 86_400
    let owner = HistoryOwner(raw: "t:test")

    func observation(
        at minutes: Double, used: Double, deadline: TimeInterval = week, window: String = "weekly",
        duration: TimeInterval = week, behavior: WindowBehavior = .scheduled, precision: ResetPrecision = .exact,
        limited: Bool = false, interval: TimeInterval = 300
    ) -> HistoryObservation {
        HistoryObservation(
            windowID: window, observedAt: Self.start.addingTimeInterval(minutes * 60), tenths: UInt16((used * 10).rounded()),
            deadline: Self.start.addingTimeInterval(deadline), duration: duration, behavior: behavior,
            precision: precision, isLimited: limited, effectiveInterval: interval
        )
    }

    func series(_ state: UsageHistoryState, window: String = "weekly") -> HistorySeries {
        state.series[HistorySeriesKey(owner: owner, windowID: window)]!
    }

    // MARK: Plateaus

    @Test func unchangedLivePollsExtendOnePlateauAndCountAsSilenceEvidence() {
        var state = UsageHistoryState()
        #expect(state.record(observation(at: 0, used: 10), owner: owner).cycle == .first)
        state.record(observation(at: 5, used: 10), owner: owner)
        state.record(observation(at: 10, used: 10), owner: owner)
        let tail = series(state).tail
        #expect(tail.count == 1)
        #expect(tail[0].livePolls == 3)
        #expect(tail[0].lastSeen - tail[0].firstSeen == 600)
    }

    @Test func aChangedValueStartsANewPlateau() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10), owner: owner)
        state.record(observation(at: 5, used: 11), owner: owner)
        #expect(series(state).tail.map(\.tenths) == [100, 110])
    }

    /// R10: a plateau is split at every gap; the reading after it is flagged.
    @Test func aGapSplitsEvenAnUnchangedPlateau() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10), owner: owner)
        state.record(observation(at: 5, used: 10), owner: owner)
        // 21 minutes > max(20 min, 3 × 5 min).
        let outcome = state.record(observation(at: 26, used: 10), owner: owner)
        #expect(outcome.afterGap)
        #expect(series(state).tail.map(\.afterGap) == [false, true])
        #expect(series(state).tail.map(\.livePolls) == [2, 1])
    }

    @Test func theGapThresholdFollowsTheEffectiveInterval() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10, interval: 15 * 60), owner: owner)
        // 40 minutes < 3 × 15 minutes: not a gap.
        #expect(!state.record(observation(at: 40, used: 10, interval: 15 * 60), owner: owner).afterGap)
        #expect(state.record(observation(at: 86, used: 10, interval: 15 * 60), owner: owner).afterGap)
    }

    /// R4: a wake breaks every series, however short the gap.
    @Test func aWakeMakesEverySeriesNextReadingAfterAGap() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10), owner: owner)
        state.record(observation(at: 0, used: 20, window: "fiveHour", duration: 18_000), owner: owner)
        state.noteWake(at: Self.start.addingTimeInterval(4 * 60))
        #expect(state.record(observation(at: 5, used: 10), owner: owner).afterGap)
        #expect(state.record(observation(at: 5, used: 20, window: "fiveHour", duration: 18_000), owner: owner).afterGap)
        // Only once: the reading after that is continuous again.
        #expect(!state.record(observation(at: 10, used: 10), owner: owner).afterGap)
    }

    /// R10: poll counts per sub-span make "≥ N polls inside a trailing span" provable.
    @Test func longPlateausSplitPerSubSpanAndPollCountsAreALowerBound() {
        var state = UsageHistoryState()
        // Weekly: sub-span = 7 d / 96 = 6,300 s = 105 min. 5-minute polls for 4 hours.
        for minute in stride(from: 0.0, through: 240, by: 5) {
            state.record(observation(at: minute, used: 10), owner: owner)
        }
        let tail = series(state).tail
        #expect(tail.count == 3)
        #expect(tail.map(\.livePolls).reduce(0) { $0 + Int($1) } == 49)
        #expect(tail.allSatisfy { $0.lastSeen - $0.firstSeen <= 6_300 })
        let from = Self.start.historySeconds
        #expect(series(state).livePolls(from: from, to: from + 240 * 60) == 49)
        // A span that cuts the first sub-span counts only the whole sub-spans inside it.
        #expect(series(state).livePolls(from: from + 60, to: from + 240 * 60) == 49 - Int(tail[0].livePolls))
    }

    @Test func aReadingThatIsNotNewerIsIgnored() {
        var state = UsageHistoryState()
        state.record(observation(at: 10, used: 10), owner: owner)
        #expect(state.record(observation(at: 10, used: 12), owner: owner) == .ignored)
        #expect(state.record(observation(at: 5, used: 12), owner: owner) == .ignored)
        #expect(series(state).tail.count == 1)
    }

    // MARK: Cycles (R3)

    @Test func deadlineJitterWithinThirtyMinutesIsTheSameCycle() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10), owner: owner)
        let outcome = state.record(observation(at: 5, used: 11, deadline: Self.week + 29 * 60), owner: owner)
        #expect(outcome.cycle == .continuing)
        #expect(series(state).cycle.deadline == Self.start.addingTimeInterval(Self.week + 29 * 60).historySeconds)
    }

    @Test func aRefillNeedsADropAndADeadlineAboutOneWindowLater() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 70), owner: owner)
        let outcome = state.record(observation(at: 7 * 1440 + 5, used: 2, deadline: 2 * Self.week), owner: owner)
        #expect(outcome.cycle == .began(.refill))
        let refilled = series(state)
        #expect(refilled.cycle.start == .refill)
        #expect(refilled.previous?.isAdjacentToNext == true)
        #expect(refilled.previous?.lastTenths == 700)
        #expect(refilled.tail.map(\.tenths) == [20])
    }

    @Test func aCorrectionWithoutADropIsAnUnknownCycle() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 60), owner: owner)
        let outcome = state.record(observation(at: 5, used: 60, deadline: Self.week + 3 * 3_600), owner: owner)
        #expect(outcome.cycle == .began(.unknown))
        #expect(series(state).previous?.isAdjacentToNext == false)
    }

    @Test func aDeadlineAboutOneWindowLaterWithoutADropIsUnknown() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 0), owner: owner)
        #expect(state.record(observation(at: 7 * 1440 + 5, used: 0, deadline: 2 * Self.week), owner: owner).cycle == .began(.unknown))
    }

    @Test func aSkippedCycleIsUnknownEvenWithADrop() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 60), owner: owner)
        #expect(state.record(observation(at: 14 * 1440 + 5, used: 1, deadline: 3 * Self.week), owner: owner).cycle == .began(.unknown))
    }

    @Test func aDeadlineMovingBackIsUnknown() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 60), owner: owner)
        #expect(state.record(observation(at: 5, used: 10, deadline: Self.week - 86_400), owner: owner).cycle == .began(.unknown))
    }

    /// R3: Cursor's day-only deadline may move within a day without a new cycle.
    @Test func aDayPrecisionDeadlineMayMoveWithinADay() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10, precision: .day), owner: owner)
        #expect(state.record(observation(at: 5, used: 10, deadline: Self.week + 20 * 3_600, precision: .day), owner: owner)
            .cycle == .continuing)
    }

    @Test func aFallInsideACycleMarksItNonMonotone() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 30), owner: owner)
        let outcome = state.record(observation(at: 5, used: 25), owner: owner)
        #expect(outcome.valueFell)
        #expect(outcome.cycle == .continuing)
        #expect(series(state).cycle.nonMonotone)
    }

    /// §1: OpenCode's rolling window never changes cycle, and its falls are normal.
    @Test func aRollingWindowNeverChangesCycleAndKeepsOneWindowLength() {
        var state = UsageHistoryState()
        for (index, used) in [20.0, 30, 15, 25].enumerated() {
            let minutes = Double(index) * 10
            let outcome = state.record(observation(at: minutes, used: used, deadline: minutes * 60 + 18_000, window: "fiveHour",
                                                   duration: 18_000, behavior: .rolling), owner: owner)
            #expect(outcome.cycle == (index == 0 ? .first : .continuing))
            #expect(!outcome.valueFell)
        }
        #expect(!series(state, window: "fiveHour").cycle.nonMonotone)
        #expect(series(state, window: "fiveHour").isRolling)
        state.record(observation(at: 400, used: 10, deadline: 400 * 60 + 18_000, window: "fiveHour",
                                 duration: 18_000, behavior: .rolling), owner: owner)
        #expect(series(state, window: "fiveHour").tail.map(\.tenths) == [100])
    }

    /// R3: observed exhaustion is recorded whatever any notification did.
    @Test func exhaustionIsObservedAtOneHundredPercentOrWhenTheSourceSaysLimited() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 99.9), owner: owner)
        #expect(!series(state).cycle.sawExhaustion)
        state.record(observation(at: 5, used: 100), owner: owner)
        #expect(series(state).cycle.sawExhaustion)

        var limited = UsageHistoryState()
        limited.record(observation(at: 0, used: 80, limited: true), owner: owner)
        #expect(limited.series.values.first?.cycle.sawExhaustion == true)
        #expect(limited.series.values.first?.tail.first?.limited == true)
    }

    // MARK: Bounds (R10)

    @Test func theTailIsBoundedAndOlderPlateausFoldIntoCoarseBins() {
        var state = UsageHistoryState()
        for index in 0..<200 {
            state.record(observation(at: Double(index) * 30, used: Double(index) / 4), owner: owner)
        }
        let bounded = series(state)
        #expect(bounded.tail.count == HistoryLimits.tailCapacity)
        #expect(bounded.bins.count == HistoryLimits.binCount)
        #expect(bounded.bins.filter(\.isObserved).count > 0)
        #expect(bounded.bins.reduce(0) { $0 + Int($1.livePolls) } == 200 - HistoryLimits.tailCapacity)
    }

    @Test func theClosingCycleIsSummarizedAsFortyEightCheckpoints() {
        var state = UsageHistoryState()
        // Hourly readings over the whole week, used rising 0.5 points an hour.
        for hour in 0..<168 {
            state.record(observation(at: Double(hour) * 60, used: Double(hour) / 2, interval: 3_600), owner: owner)
        }
        state.record(observation(at: 168 * 60 + 5, used: 1, deadline: 2 * Self.week, interval: 3_600), owner: owner)
        let previous = try! #require(series(state).previous)
        #expect(previous.checkpoints.count == HistoryLimits.checkpointCount)
        #expect(previous.checkpoints.first == 15) // 3.5 h in: the 3 h reading, 1.5%.
        #expect(previous.checkpoints.last == 835)
        #expect(!previous.checkpoints.contains(HistoryLimits.unobservedTenths))
        #expect(previous.checkpoints == previous.checkpoints.sorted())
    }

    @Test func aCycleObservedOnlyPartlyHasUnobservedCheckpoints() {
        var state = UsageHistoryState()
        // First reading half way through the week.
        state.record(observation(at: 84 * 60, used: 40, interval: 3_600), owner: owner)
        state.record(observation(at: 85 * 60, used: 41, interval: 3_600), owner: owner)
        state.record(observation(at: 168 * 60 + 5, used: 1, deadline: 2 * Self.week, interval: 3_600), owner: owner)
        let checkpoints = try! #require(series(state).previous?.checkpoints)
        #expect(checkpoints.prefix(23).allSatisfy { $0 == HistoryLimits.unobservedTenths })
        #expect(checkpoints[24] == 410)
        #expect(checkpoints.suffix(10).allSatisfy { $0 == HistoryLimits.unobservedTenths })
    }

    @Test func theGlobalSeriesLimitEvictsTheLeastRecentlySeen() {
        var state = UsageHistoryState()
        for index in 0...HistoryLimits.maximumSeries {
            state.record(observation(at: Double(index), used: 1, window: "w\(index)"), owner: owner)
        }
        #expect(state.series.count == HistoryLimits.maximumSeries)
        #expect(state.series[HistorySeriesKey(owner: owner, windowID: "w0")] == nil)
        #expect(state.series[HistorySeriesKey(owner: owner, windowID: "w\(HistoryLimits.maximumSeries)")] != nil)
    }

    // MARK: Retention and ownership

    /// §1: unseen for two window lengths goes; R10: an inactive weak or detached series is
    /// kept until then, however its owner was minted.
    @Test func retentionDropsSeriesUnseenForTwoWindowLengths() {
        var state = UsageHistoryState()
        let detached = HistoryOwner.mint()
        state.record(observation(at: 0, used: 10), owner: owner)
        state.record(observation(at: 0, used: 10, window: "fiveHour", duration: 18_000), owner: detached)
        state.prune(now: Self.start.addingTimeInterval(2 * 18_000 - 1))
        #expect(state.series.count == 2)
        state.prune(now: Self.start.addingTimeInterval(2 * 18_000 + 1))
        #expect(state.series.keys.map(\.owner) == [owner])
        state.prune(now: Self.start.addingTimeInterval(2 * Self.week - 60))
        #expect(state.series.count == 1)
        state.prune(now: Self.start.addingTimeInterval(2 * Self.week))
        #expect(state.series.isEmpty)
    }

    @Test func retainKeepsOnlyReferencedOwners() {
        var state = UsageHistoryState()
        let other = HistoryOwner.mint()
        state.record(observation(at: 0, used: 10), owner: owner)
        state.record(observation(at: 0, used: 10), owner: other)
        state.retain(owners: [other])
        #expect(state.owners == [other])
    }

    /// KTD11 (fix round 4): the same cycle keeps one series, never a join. Equal coverage and
    /// polls keep the target's own.
    @Test func aHandoverInTheSameCycleKeepsOneSeries() {
        var state = UsageHistoryState()
        let shown = HistoryOwner(raw: "t:shown")
        state.record(observation(at: 0, used: 10), owner: owner)
        state.record(observation(at: 5, used: 11), owner: owner)
        state.record(observation(at: 5, used: 12), owner: shown)
        state.record(observation(at: 10, used: 13), owner: shown)
        state.handOver(from: shown, to: owner)
        #expect(series(state).tail.map(\.tenths) == [100, 110])
        // The source keeps its own series.
        #expect(state.series[HistorySeriesKey(owner: shown, windowID: "weekly")]?.tail.count == 2)
    }

    @Test func aHandoverTakesANewerCycleAndIgnoresAnOlderOne() {
        var state = UsageHistoryState()
        let newer = HistoryOwner(raw: "t:newer")
        state.record(observation(at: 0, used: 70), owner: owner)
        state.record(observation(at: 7 * 1440 + 5, used: 2, deadline: 2 * Self.week), owner: newer)
        state.handOver(from: owner, to: newer)
        #expect(state.series[HistorySeriesKey(owner: newer, windowID: "weekly")]?.tail.map(\.tenths) == [20])
        state.handOver(from: newer, to: owner)
        #expect(series(state).tail.map(\.tenths) == [20])
        #expect(series(state).owner == owner)
    }

    @Test func aHandoverToAnOwnerWithoutTheWindowCopiesIt() {
        var state = UsageHistoryState()
        let target = HistoryOwner(raw: "t:target")
        state.record(observation(at: 0, used: 10), owner: owner)
        state.handOver(from: owner, to: target)
        #expect(state.series[HistorySeriesKey(owner: target, windowID: "weekly")]?.owner == target)
    }

    @Test func observationsComeOnlyFromLiveWindowsWithAKnownDuration() {
        let live = UsageWindow(kind: .weekly, utilization: 12.34, resetsAt: Self.start)
        let made = HistoryObservation(window: live, capturedAt: Self.start, fallback: .distantPast, effectiveInterval: 300)
        #expect(made?.tenths == 123)
        #expect(made?.windowID == "weekly")
        #expect(HistoryObservation(window: live.withFreshness(.stale(observedAt: Self.start)), capturedAt: Self.start,
                                   fallback: Self.start, effectiveInterval: 300) == nil)
        let unknown = UsageWindow(kind: .other("Mystery"), utilization: 5, resetsAt: Self.start)
        #expect(HistoryObservation(window: unknown, capturedAt: Self.start, fallback: Self.start, effectiveInterval: 300) == nil)
    }
}
