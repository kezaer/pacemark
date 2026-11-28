import Foundation
import Testing
@testable import PacemarkCore

// PR #9 fix round 4. The dev-lead handover decision (one series per cycle, never a merge) and
// F1–F7, with Astra's re-check 3 probes (ThirdAudit.swift and HandoverBoundaryReview.swift on
// 47d33ac) ported. Each fails at runtime on 47d33ac unless its comment says otherwise.

@MainActor
struct UsageHistoryHandoverSelectionTests {
    let f = UsageHistoryFormatTests()
    let target = HistoryOwner(raw: "t:target")
    let everything: (Int64, Int64) = (0, 4_000_000_000)

    func polls(_ series: HistorySeries) -> Int { series.livePolls(from: everything.0, to: everything.1) }

    func decoded(_ state: UsageHistoryState) throws -> UsageHistoryState {
        guard case .state(let loaded) = UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) else {
            Issue.record("the handed-over history did not decode")
            throw CancellationError()
        }
        #expect(loaded == state)
        return loaded
    }

    /// The incoming series covers more of the cycle, so it replaces the target's whole: its
    /// exact poll count, never a sum with the target's.
    @Test func theIncomingSeriesWinsWhenItCoversMore() throws {
        var state = UsageHistoryState()
        state.record(f.observation(at: 2, used: 30), owner: target)
        for index in 0..<101 { state.record(f.observation(at: 10 + Double(index) * 5, used: 40 + Double(index) / 10), owner: f.owner) }
        let source = f.series(state)
        state.handOver(from: f.owner, to: target)
        let kept = f.series(try decoded(state), owner: target)
        var expected = source
        expected.owner = target
        #expect(kept == expected)
        #expect(polls(kept) == 101)
        // The source keeps its own series.
        #expect(f.series(state) == source)
    }

    /// The reverse direction: the target covers more, so it keeps its own series unchanged.
    @Test func theTargetsSeriesWinsWhenItCoversMore() throws {
        var state = UsageHistoryState()
        state.record(f.observation(at: 2, used: 30), owner: f.owner)
        for index in 0..<101 { state.record(f.observation(at: 10 + Double(index) * 5, used: 40 + Double(index) / 10), owner: target) }
        let own = f.series(state, owner: target)
        state.handOver(from: f.owner, to: target)
        let kept = f.series(try decoded(state), owner: target)
        #expect(kept == own)
        #expect(polls(kept) == 101)
    }

    /// Equal coverage falls to the series with more live polls.
    @Test func equalCoverageKeepsTheSeriesWithMorePolls() throws {
        var state = UsageHistoryState()
        // Every reading differs, so each plateau spans no time: coverage 0 on both sides.
        for minute in [0.0, 5] { state.record(f.observation(at: minute, used: minute + 10), owner: target) }
        for minute in [1.0, 6, 11] { state.record(f.observation(at: minute, used: minute + 20), owner: f.owner) }
        state.handOver(from: f.owner, to: target)
        let kept = f.series(try decoded(state), owner: target)
        #expect(kept.tail.map(\.tenths) == [210, 260, 310])
        #expect(polls(kept) == 3)
    }

    /// A full tie keeps the target's own. Passes on 47d33ac too (the old join kept the
    /// target's value where the two disagreed).
    @Test func aFullTieKeepsTheTargetsOwnSeries() throws {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 10), owner: target)
        state.record(f.observation(at: 5, used: 10), owner: target)
        state.record(f.observation(at: 1, used: 20), owner: f.owner)
        state.record(f.observation(at: 6, used: 20), owner: f.owner)
        state.handOver(from: f.owner, to: target)
        let kept = f.series(try decoded(state), owner: target)
        #expect(kept.tail.map(\.tenths) == [100])
        #expect(polls(kept) == 2)
    }

    /// The dropped series' previous-cycle summary fills the kept series' gap, never replaces it.
    /// Passes on 47d33ac too: the join filled a missing summary the same way.
    @Test func theDroppedSummaryOnlyFillsAMissingOne() throws {
        let nextCycle = 7.0 * 1_440 + 5
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 70), owner: f.owner)
        state.record(f.observation(at: nextCycle, used: 2, deadline: 2 * UsageHistoryFormatTests.week), owner: f.owner)
        let summary = try #require(f.series(state).previous)
        // The target covers more of the new cycle and has no summary of its own.
        for index in 0..<4 {
            state.record(f.observation(at: nextCycle + Double(index) * 5, used: 3, deadline: 2 * UsageHistoryFormatTests.week),
                         owner: target)
        }
        state.handOver(from: f.owner, to: target)
        var kept = f.series(try decoded(state), owner: target)
        #expect(kept.previous == summary)
        #expect(kept.tail.map(\.livePolls) == [4])

        // A kept series with its own summary keeps it.
        var other = UsageHistoryState()
        other.record(f.observation(at: 0, used: 40), owner: target)
        for index in 0..<4 {
            other.record(f.observation(at: nextCycle + Double(index) * 5, used: 3, deadline: 2 * UsageHistoryFormatTests.week),
                         owner: target)
        }
        let own = try #require(f.series(other, owner: target).previous)
        other.record(f.observation(at: 0, used: 70), owner: f.owner)
        other.record(f.observation(at: nextCycle, used: 2, deadline: 2 * UsageHistoryFormatTests.week), owner: f.owner)
        other.handOver(from: f.owner, to: target)
        kept = f.series(try decoded(other), owner: target)
        #expect(kept.previous == own)
    }

    /// Probe `sharedFlatRunSplitAtDifferentPolls` (HandoverBoundaryReview): a flat run both
    /// sides saw at slightly different polls is counted once, from the kept series alone.
    @Test func aSharedFlatRunCountsEachPollOnce() throws {
        var state = UsageHistoryState()
        for minute in stride(from: 0, through: 110, by: 5) {
            let observation = f.observation(at: Double(minute), used: 10)
            state.record(observation, owner: f.owner)
            if minute >= 5 { state.record(observation, owner: target) }
        }
        for index in 1...95 {
            state.record(f.observation(at: 110 + Double(index) * 5, used: 11 + Double(index) / 10), owner: f.owner)
        }
        state.handOver(from: f.owner, to: target)
        #expect(polls(f.series(try decoded(state), owner: target)) == 23 + 95)
    }

    /// Exact counts across bins after a round trip in both directions: handing out and back
    /// keeps whichever series covers more, never a sum. Passes on 47d33ac too: this shape was
    /// already counted once there; it guards the selection rule.
    @Test func handingOutAndBackKeepsExactCountsThroughTheCodec() throws {
        var state = UsageHistoryState()
        for index in 0..<150 { state.record(f.observation(at: Double(index) * 30, used: Double(index) / 4), owner: target) }
        #expect(!f.series(state, owner: target).bins.isEmpty)
        state.handOver(from: target, to: f.owner)
        for index in 150..<180 { state.record(f.observation(at: Double(index) * 30, used: Double(index) / 4), owner: f.owner) }
        state = try decoded(state)
        state.handOver(from: f.owner, to: target)
        let kept = f.series(try decoded(state), owner: target)
        #expect(kept.totalLivePolls == 180)
        // The target's own 150 were not added on top.
        #expect(kept == { var s = f.series(state); s.owner = target; return s }())
    }
}

@MainActor
struct UsageHistoryRoundFourTests {
    let f = UsageHistoryFormatTests()

    // MARK: F1

    /// F1 (probe `rollingSummaryKeepsRawReadingAndCountdown`): an exhausted rolling 5-hour window
    /// still wins Auto, Tightest and Next reset over an unused weekly one.
    @Test func anExhaustedRollingWindowStillWinsRawQuotaSelection() throws {
        let now = DemoFixture.now
        let rolling = UsageWindow(kind: .fiveHour, utilization: 100, resetSchedule: .scheduled(now.addingTimeInterval(3_600)),
                                  behavior: .rolling)
        let weekly = UsageWindow(kind: .weekly, utilization: 0, resetsAt: now.addingTimeInterval(604_800))
        let key = AccountKey(providerID: .opencode, accountID: .primary)
        let candidates = [rolling, weekly].map { PopoverSummaryRecipe.Candidate(key: key, title: "OpenCode", window: $0) }
        let summary = PopoverSummaryRecipe(slots: [.tightest, .nextReset], candidates: candidates, spend: [], now: now)
        let auto = MenuBarWindowResolver(
            snapshot: .live(.opencode, windows: [rolling, weekly], at: now), choice: .auto, ledgerChoice: .weekly,
            percentageMode: .remaining, now: now, showsCodexSparkCounters: false, showsAntigravityFiveHourWindows: true
        )
        #expect(auto.selected?.value.window.kind == .fiveHour)
        #expect(summary.tiles.count == 2)
        guard case .tightest(let tightest) = try #require(summary.tiles.first) else { Issue.record("no Tightest"); return }
        #expect(tightest.candidate.window.kind == .fiveHour)
        // Raw quota only: no tier, and the projection is "empty now", not a rate.
        #expect(tightest.pace.tier == nil)
        #expect(tightest.projection?.timeToEmpty == 0)
        guard case .nextReset(let next) = try #require(summary.tiles.last) else { Issue.record("no Next reset"); return }
        #expect(next.candidate.window.kind == .fiveHour)
        #expect(next.countdown == Countdown.string(to: now.addingTimeInterval(3_600), now: now))
    }

    /// F1: a rolling window with quota left has no rate projection, so it ranks by remaining
    /// quota, and still has no tier.
    @Test func aRollingWindowRanksByRemainingQuotaWithoutAProjection() throws {
        let now = DemoFixture.now
        let rolling = UsageWindow(kind: .fiveHour, utilization: 95, resetSchedule: .scheduled(now.addingTimeInterval(600)),
                                  behavior: .rolling)
        let pace = try #require(PaceEligibility.summaryPace(for: rolling, now: now, paceTolerance: .default))
        #expect(pace.tier == nil)
        #expect(PaceProjection(window: rolling, pace: pace, now: now) == nil)
        #expect(PaceEligibility.pace(for: rolling, now: now, paceTolerance: .default) == nil)
    }

    // MARK: F2

    /// F2 (probe `limitedDemoMeter`): the Work demo account's 5-hour window is rolling.
    @Test func theLimitedDemoFiveHourWindowIsRolling() throws {
        let window = try #require(DemoFixture.opencodeLimitedSnapshot.windows.first { $0.kind == .fiveHour })
        #expect(window.behavior == .rolling)
        #expect(PaceEligibility.pace(for: window, now: DemoFixture.now, paceTolerance: .default) == nil)
    }

    func capture(_ snapshot: UsageSnapshot, provider: ProviderID = .opencode) -> DemoCapture.Account {
        let account = ProviderAccount(id: .primary, providerID: provider, label: "Personal", isBuiltIn: true)
        return DemoCapture.Account(account: account, source: .existingCLI, snapshot: snapshot, at: DemoFixture.now, badge: nil,
                                   cliVersion: nil, acknowledgedBankedResets: nil)
    }

    /// F2 (probe `offlineReplayKeepsOpenCodeRolling`): a capture keeps the window's behaviour.
    @Test func aCaptureKeepsTheWindowBehavior() throws {
        let bytes = try JSONEncoder().encode(capture(DemoFixture.opencodeSnapshot))
        let restored = try JSONDecoder().decode(DemoCapture.Account.self, from: bytes).snapshot(rebasedTo: DemoFixture.now)
        let row = LedgerRowRecipe(snapshot: restored, percentageMode: .remaining, now: DemoFixture.now)
        let window = try #require(row.windows.first { $0.value.window.kind == .fiveHour })
        #expect(window.value.window.behavior == .rolling)
        #expect(window.pace?.tier == nil)
        #expect(restored.windows.first { $0.kind == .weekly }?.behavior == .scheduled)
    }

    /// F2: a capture from before behaviour was recorded infers OpenCode's 5-hour as rolling and
    /// every other window, or another provider's 5-hour, as scheduled.
    @Test func anOlderCaptureInfersOpenCodesRollingFiveHourWindow() throws {
        func withoutBehavior(_ value: Any) -> Any {
            if var object = value as? [String: Any] {
                object.removeValue(forKey: "behavior")
                return object.mapValues(withoutBehavior)
            }
            if let array = value as? [Any] { return array.map(withoutBehavior) }
            return value
        }
        func restored(_ entry: DemoCapture.Account, provider: ProviderID) throws -> UsageSnapshot {
            let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry))
            let legacy = try JSONSerialization.data(withJSONObject: withoutBehavior(json))
            #expect(!String(decoding: legacy, as: UTF8.self).contains("behavior"))
            return try JSONDecoder().decode(DemoCapture.Account.self, from: legacy).snapshot(rebasedTo: DemoFixture.now)
        }
        let opencode = try restored(capture(DemoFixture.opencodeSnapshot), provider: .opencode)
        #expect(opencode.windows.first { $0.kind == .fiveHour }?.behavior == .rolling)
        #expect(opencode.windows.first { $0.kind == .weekly }?.behavior == .scheduled)
        let claude = UsageSnapshot.live(.claude, windows: [UsageWindow(kind: .fiveHour, utilization: 10,
                                                                       resetsAt: DemoFixture.now.addingTimeInterval(600))],
                                        at: DemoFixture.now)
        let other = try restored(capture(claude, provider: .claude), provider: .claude)
        #expect(other.windows.first?.behavior == .scheduled)
    }

    // MARK: F3

    /// F3: second 62 of a 3,000-second window is fraction 1, whose start is ⌊3,000 / 48⌋ = 62.
    @Test func theFractionLookupIsTheGreatestStartAtOrBefore() {
        #expect(HistoryCycle.fractionStart(1, anchor: 0, duration: 3_000) == 62)
        #expect(HistoryCycle.fractionIndex(of: 61, anchor: 0, duration: 3_000) == 0)
        #expect(HistoryCycle.fractionIndex(of: 62, anchor: 0, duration: 3_000) == 1)
        #expect(HistoryCycle.fractionIndex(of: 2_999, anchor: 0, duration: 3_000) == 47)
        #expect(HistoryCycle.fractionIndex(of: 3_000, anchor: 0, duration: 3_000) == nil)
        // Every second of odd and even windows agrees with fractionStart.
        for duration: Int64 in [3_000, 3_001, 18_000, 604_801] {
            for offset in stride(from: Int64(0), to: duration, by: Int64.Stride(max(1, duration / 4_000))) {
                guard let index = HistoryCycle.fractionIndex(of: 7 + offset, anchor: 7, duration: duration) else {
                    Issue.record("no fraction for second \(offset) of \(duration)")
                    continue
                }
                #expect(!(7 + offset < HistoryCycle.fractionStart(index, anchor: 7, duration: duration)))
                #expect(7 + offset < HistoryCycle.fractionStart(index + 1, anchor: 7, duration: duration))
            }
        }
    }

    /// F3 (probe `compactedFractionBoundary`): a poll at second 62 is folded into bin 1 and
    /// counted by bin 1's span query, not bin 0's.
    @Test func aPollAtAFractionStartIsCountedInThatFraction() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 62.0 / 60, used: 40, deadline: 3_000, duration: 3_000), owner: f.owner)
        for index in 0..<96 {
            state.record(f.observation(at: 10 + Double(index) / 3, used: Double(index) / 10, deadline: 3_000, duration: 3_000),
                         owner: f.owner)
        }
        expectRoundTrips(state)
        let series = f.series(state)
        let anchor = UsageHistoryFormatTests.start.historySeconds
        #expect(series.binSpan(1).lowerBound == anchor + 62)
        #expect(series.livePolls(from: anchor, to: anchor + 61) == 0)
        #expect(series.livePolls(from: anchor + 62, to: anchor + 124) == 1)
    }

    // MARK: F4

    /// F4 (probe `shiftedSummaryRequiresProof`, with a shift beyond the jitter tolerance): a
    /// correction that moves the bins' geometry clears them, so the summary never claims a
    /// fraction from a shifted bin. On a 1-hour window the tolerance is half a bin, 37 s.
    @Test func aCorrectionBeyondTheToleranceClearsTheBins() throws {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 10, deadline: 3_600, duration: 3_600), owner: f.owner)
        for index in 0..<96 {
            state.record(f.observation(at: 10 + Double(index) / 3, used: 20 + Double(index) / 10, deadline: 3_600, duration: 3_600),
                         owner: f.owner)
        }
        #expect(HistoryCycle.binAnchorTolerance(duration: 3_600, precision: .exact) == 37)
        #expect(f.series(state).bins[0].isObserved)
        state.record(f.observation(at: 43, used: 40, deadline: 3_660, duration: 3_600), owner: f.owner)
        // The old bins are gone; the one plateau folded after the correction starts new bins at
        // the corrected anchor.
        let after = f.series(state)
        #expect(after.cycle.binAnchor == UsageHistoryFormatTests.start.historySeconds + 60)
        #expect(after.bins.filter(\.isObserved).count == 1)
        #expect(!after.bins[0].isObserved)
        #expect(after.totalLivePolls - after.tail.reduce(0) { $0 + Int($1.livePolls) } == 1)
        state.record(f.observation(at: 62, used: 0, deadline: 7_260, duration: 3_600), owner: f.owner)
        expectRoundTrips(state)
        #expect(try #require(f.series(state).previous).checkpoints[0] == HistoryLimits.unobservedTenths)
    }

    /// F4 follow-up: the probe's own shape, 30 s on a 1-hour window, is within the jitter
    /// tolerance (37 s), so the bins keep their anchor and the summary follows the bins'
    /// geometry: fraction 0 is the bin the first poll was folded into.
    @Test func aShiftWithinTheToleranceKeepsTheBinsAndTheirGeometry() throws {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 10, deadline: 3_600, duration: 3_600), owner: f.owner)
        for index in 0..<96 {
            state.record(f.observation(at: 10 + Double(index) / 3, used: 20 + Double(index) / 10, deadline: 3_600, duration: 3_600),
                         owner: f.owner)
        }
        let bins = f.series(state).bins
        state.record(f.observation(at: 43, used: 40, deadline: 3_630, duration: 3_600), owner: f.owner)
        let after = f.series(state)
        #expect(after.cycle.binAnchor == UsageHistoryFormatTests.start.historySeconds)
        #expect(after.cycle.deadline == UsageHistoryFormatTests.start.historySeconds + 3_630)
        #expect(after.bins[0] == bins[0])
        state.record(f.observation(at: 61, used: 0, deadline: 7_230, duration: 3_600), owner: f.owner)
        expectRoundTrips(state)
        #expect(try #require(f.series(state).previous).checkpoints[0] == 100)
    }

    /// F4 follow-up: a Codex-like weekly window whose deadline is now + "resets in N seconds"
    /// jitters by 1–30 s on every 5-minute poll for 3 days. The bins keep one anchor, every poll
    /// is counted exactly once, and the closed cycle's summary keeps its binned checkpoints.
    /// A 15-minute correction still clears the bins.
    @Test func deadlineJitterKeepsTheBinsAndExactCounts() throws {
        let polls = 3 * 24 * 12
        func jitter(_ index: Int) -> TimeInterval {
            let size = TimeInterval((index * 37) % 30 + 1)
            return index.isMultiple(of: 2) ? size : -size
        }
        var state = UsageHistoryState()
        var anchor: Int64?
        for index in 0..<polls {
            let outcome = state.record(
                // From minute 1: a reading before the bins' (jittered) anchor has no fraction.
                f.observation(at: 1 + Double(index) * 5, used: Double(index) / 10,
                              deadline: UsageHistoryFormatTests.week + jitter(index)),
                owner: f.owner
            )
            #expect(outcome.cycle == (index == 0 ? .first : .continuing))
            let series = f.series(state)
            if let fixed = anchor { #expect(series.cycle.binAnchor == fixed) } else { anchor = series.cycle.binAnchor }
        }
        let series = f.series(state)
        let start = UsageHistoryFormatTests.start.historySeconds
        let fixed = try #require(anchor)
        #expect(abs(fixed - start) <= 30)
        #expect(series.bins.filter(\.isObserved).count >= 18)
        #expect(series.totalLivePolls == polls)
        #expect(series.livePolls(from: 0, to: 4_000_000_000) == polls)
        expectRoundTrips(state)

        // The week ends with a refill: the summary keeps the binned fractions.
        var refilled = state
        refilled.record(f.observation(at: 7 * 1_440 + 5, used: 1, deadline: 2 * UsageHistoryFormatTests.week), owner: f.owner)
        let previous = try #require(f.series(refilled).previous)
        #expect(previous.checkpoints.prefix(18).allSatisfy { $0 != HistoryLimits.unobservedTenths })

        // A 15-minute correction clears them.
        state.record(f.observation(at: 1 + Double(polls) * 5, used: Double(polls) / 10, deadline: UsageHistoryFormatTests.week + 900),
                     owner: f.owner)
        let corrected = f.series(state)
        #expect(corrected.cycle.binAnchor == start + 900)
        #expect(corrected.bins.filter(\.isObserved).count == 1)
        expectRoundTrips(state)
    }

    /// F4: a new window length clears the bins even when deadline − duration stays put, since
    /// their width changes. Passes on 47d33ac too (it cleared on a length change).
    @Test func aNewWindowLengthClearsTheBinsAtTheSameAnchor() {
        var state = UsageHistoryState()
        for index in 0...96 {
            state.record(f.observation(at: Double(index) * 5, used: Double(index) / 10, deadline: 18_000, duration: 18_000),
                         owner: f.owner)
        }
        #expect(f.series(state).bins.contains { $0.isObserved })
        let anchor = f.series(state).cycle.binAnchor
        // 18,060 s window ending 60 s later: the same anchor, a different bin width.
        state.record(f.observation(at: 97 * 5, used: 9.7, deadline: 18_060, duration: 18_060), owner: f.owner)
        let series = f.series(state)
        #expect(series.cycle.binAnchor == anchor)
        #expect(series.bins.filter(\.isObserved).count == 1)
        #expect(series.totalLivePolls == 97)
        expectRoundTrips(state)
    }

    /// F4: summary checkpoints follow the bins' own geometry, so a bin is always wholly inside
    /// its fraction. Bins laid out 30 s after the reported anchor (within the tolerance) give
    /// fraction 0 their reading rather than straddling fractions 0 and 1.
    @Test func theSummaryFollowsTheBinsGeometry() {
        let anchor: Int64 = 1_000_000
        var bins = Array(repeating: HistoryBin.unobserved, count: HistoryLimits.binCount)
        bins[0] = HistoryBin(maxTenths: 400, minTenths: 400, livePolls: 1, afterGap: false)
        let series = HistorySeries(
            owner: f.owner, windowID: "fiveHour",
            cycle: HistoryCycle(deadline: anchor + 3_600, duration: 3_600, firstObserved: anchor, start: .firstObservation,
                                behavior: .scheduled, precision: .exact, quantumTenths: 10, binAnchor: anchor + 30),
            tail: [], bins: bins
        )
        let summary = UsageHistoryState.summary(of: series, endedBy: .refill)
        #expect(summary.checkpoints[0] == 400)
        #expect(summary.checkpoints[1] == HistoryLimits.unobservedTenths)
    }

    // MARK: F5

    /// F5 (probe `codecKeepsValidAnchorJustBeforeUnixEpoch`): a bin anchor the recorder makes
    /// from deadline − duration reloads even when it lies before 1970.
    @Test func aRecordedAnchorBeforeTheEpochReloads() {
        var state = UsageHistoryState()
        for index in 0...96 {
            let observation = HistoryObservation(
                windowID: "weekly", observedAt: Date(timeIntervalSince1970: Double(index) * 60), tenths: UInt16(index),
                deadline: Date(timeIntervalSince1970: 604_740), duration: 604_800, effectiveInterval: 60
            )
            state.record(observation, owner: f.owner)
        }
        #expect(f.series(state).cycle.binAnchor == -60)
        expectRoundTrips(state)
    }

    /// F5 (probe `anchoredBinsSurviveMissingAnchorInEnvelope`): bins without an anchor, or an
    /// anchor without bins, are refused rather than laid out against a guessed geometry.
    @Test func binsAndTheirAnchorComeTogether() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 1, deadline: 18_000, duration: 18_000), owner: f.owner)
        for index in 0..<96 {
            state.record(f.observation(at: 60 + Double(index), used: 20 + Double(index) / 10, deadline: 18_000, duration: 18_000),
                         owner: f.owner)
        }
        let key = f.series(state).key
        #expect(state.series[key]?.bins.isEmpty == false)
        var missing = state
        missing.series[key]?.cycle.binAnchor = nil
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(missing)) == .blocked)
        var stray = UsageHistoryState()
        stray.record(f.observation(at: 0, used: 1), owner: f.owner)
        stray.series[f.series(stray).key]?.cycle.binAnchor = 5
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(stray)) == .blocked)
        // Outside anything deadline − duration can produce.
        var far = state
        far.series[key]?.cycle.binAnchor = HistoryLimits.validBinAnchors.lowerBound - 1
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(far)) == .blocked)
        expectRoundTrips(state)
    }

    // MARK: F6

    /// F6 (probe `durableForgetAfterGenerationWrap`): a persisted generation at the top of its
    /// range does not let a failed erase wrap to zero and read as durable.
    @Test func overlappingFailedForgetsReportFailureAtTheTopGeneration() async {
        let s = UsageHistoryStoreTests()
        var state = UsageHistoryState(generation: .max)
        state.record(s.observation(at: 0, used: 30), owner: s.ref.owner)
        let disk = InMemoryUsageHistoryPersistence(data: UsageHistoryCodec.encode(state))
        let history = s.store(disk)
        #expect(history.state.series.count == 1)
        disk.failsWrites = true
        disk.failsRemoval = true
        let first = Task { @MainActor in await history.forgetAll() }
        let second = Task { @MainActor in await history.forgetAll() }
        #expect(await [first.value, second.value] == [false, false])
        #expect(s.store(disk).state.series.count == 1)
        // Once the disk recovers, Forget succeeds and nothing comes back.
        disk.failsWrites = false
        disk.failsRemoval = false
        #expect(await history.forgetAll())
        #expect(s.store(disk).state.series.isEmpty)
    }

    // MARK: F7

    /// F7: a rolling meter row explains its colour and says "rolling window" to VoiceOver.
    @Test func aRollingMeterRowExplainsItself() throws {
        let row = LedgerRowRecipe(snapshot: DemoFixture.opencodeSnapshot, percentageMode: .remaining, now: DemoFixture.now)
        let rolling = try #require(row.windows.first { $0.value.window.kind == .fiveHour })
        #expect(rolling.rollingTip == "Rolling 5-hour window. Colored by remaining quota instead of pace.")
        #expect(rolling.spokenLabel == "5h, rolling window")
        let weekly = try #require(row.windows.first { $0.value.window.kind == .weekly })
        #expect(weekly.rollingTip == nil)
        #expect(weekly.spokenLabel == weekly.detailLabel)
    }
}
