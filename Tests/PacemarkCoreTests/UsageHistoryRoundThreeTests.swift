import Foundation
import Testing
@testable import PacemarkCore

// PR #9 fix round 3. Astra's re-check probes (RoundTwoEdgeReview.swift on 635b109) ported as
// regression tests, plus the round's own tests. Each fails at runtime on 635b109 unless its
// comment says otherwise.

@MainActor
struct UsageHistoryRoundThreeTests {
    let f = UsageHistoryFormatTests()
    let target = HistoryOwner(raw: "t:additional")

    // MARK: R1

    /// R1 (probe `concurrentFailedForgetsBothReportFailure`): two overlapping Forget calls that
    /// both fail report failure; the superseded one is not a success just because a newer
    /// erase replaced it.
    @Test func overlappingFailedForgetsBothReportFailure() async {
        let s = UsageHistoryStoreTests()
        let disk = InMemoryUsageHistoryPersistence()
        let history = s.store(disk)
        history.record([s.observation(at: 0, used: 30)], for: s.ref)
        await history.flushAndWait()
        disk.failsWrites = true
        disk.failsRemoval = true
        let first = Task { @MainActor in await history.forgetAll() }
        let second = Task { @MainActor in await history.forgetAll() }
        let results = await [first.value, second.value]
        #expect(results == [false, false])
        // Honest across a relaunch: nothing was erased.
        #expect(s.store(disk).state.series.count == 1)
        #expect(history.pendingErase != nil)
    }

    /// R1: a superseded Forget is a success when the covering erase reached the disk.
    @Test func aSupersededForgetSucceedsWithTheCoveringErase() async {
        let s = UsageHistoryStoreTests()
        let disk = InMemoryUsageHistoryPersistence()
        let history = s.store(disk)
        history.record([s.observation(at: 0, used: 30)], for: s.ref)
        await history.flushAndWait()
        let first = Task { @MainActor in await history.forgetAll() }
        let second = Task { @MainActor in await history.forgetAll() }
        #expect(await [first.value, second.value] == [true, true])
        #expect(s.store(disk).state.series.isEmpty)
    }

    // MARK: R2, R3

    /// R2 (probe `handoverRetainsKnownDistinctTargetReading`): a target reading that precedes
    /// everything the source observed survives the handover.
    @Test func aHandoverKeepsATargetReadingThatPrecedesTheSource() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 2, used: 30), owner: target)
        for index in 0..<101 { state.record(f.observation(at: 10 + Double(index) * 5, used: 40 + Double(index) / 10), owner: f.owner) }
        state.handOver(from: f.owner, to: target)
        let series = f.series(state, owner: target)
        #expect(series.tail.contains { $0.tenths == 300 } || series.bins.contains { $0.minTenths == 300 })
        expectRoundTrips(state)
    }

    /// R3 (probe `handedBackPollsAtOddAnchorRemainUnique`): containment uses actual endpoints,
    /// so odd timestamps neither lose nor duplicate a poll.
    @Test func handedBackPollsAtAnOddAnchorStayUnique() {
        var state = UsageHistoryState()
        for index in 0..<96 {
            state.record(f.observation(at: Double(index) * 5 + 1.0 / 60, used: Double(index) / 10, deadline: 604_801), owner: target)
        }
        state.handOver(from: target, to: f.owner)
        for index in 96..<200 {
            state.record(f.observation(at: Double(index) * 5 + 1.0 / 60, used: Double(index) / 10, deadline: 604_801), owner: f.owner)
        }
        state.handOver(from: f.owner, to: target)
        #expect(f.series(state, owner: target).livePolls(from: 0, to: 4_000_000_000) == 200)
        expectRoundTrips(state)
    }

    // MARK: R4, R5, R6

    /// R4 (probe `shortWindowDoesNotClaimUnsampledInteriorFractions`): only the bins holding a
    /// plateau's observed endpoints are marked.
    @Test func aShortWindowDoesNotClaimUnsampledInteriorFractions() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 10, deadline: 3_600, duration: 3_600), owner: f.owner)
        state.record(f.observation(at: 5, used: 10, deadline: 3_600, duration: 3_600), owner: f.owner)
        for index in 0..<96 {
            state.record(f.observation(at: 8 + Double(index) / 2, used: 20 + Double(index) / 10, deadline: 3_600, duration: 3_600),
                         owner: f.owner)
        }
        let series = f.series(state)
        #expect(!series.bins[1].isObserved)
        #expect(UsageHistoryState.summary(of: series, endedBy: .refill).checkpoints[1] == HistoryLimits.unobservedTenths)
        expectRoundTrips(state)
    }

    /// R5 (probe `sameCycleCorrectionKeepsCountsAtObservedTimes`): a deadline correction inside
    /// the cycle keeps bin counts at the times they were observed.
    @Test func aSameCycleCorrectionKeepsCountsAtTheirObservedTimes() {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 1, deadline: 18_000, duration: 18_000), owner: f.owner)
        for index in 0..<96 {
            state.record(f.observation(at: 60 + Double(index), used: 20 + Double(index) / 10, deadline: 18_000, duration: 18_000),
                         owner: f.owner)
        }
        state.record(f.observation(at: 157, used: 31, deadline: 18_900, duration: 18_000), owner: f.owner)
        let series = f.series(state)
        let anchor = UsageHistoryFormatTests.start.historySeconds
        #expect(series.livePolls(from: anchor + 900, to: anchor + 1_274) == 0)
        #expect(series.livePolls(from: anchor, to: anchor + 374) == 1)
        expectRoundTrips(state)
    }

    /// R6 (probe `declaredWindowKeepsItsLastSecondInFinalFraction`): fraction boundaries are
    /// D × i / 48, so the window's last seconds belong to its last fraction.
    @Test func theLastSecondsBelongToTheFinalFraction() throws {
        var state = UsageHistoryState()
        state.record(f.observation(at: 0, used: 2, deadline: 3_000, duration: 3_000), owner: f.owner)
        state.record(f.observation(at: 2_999.0 / 60, used: 75, deadline: 3_000, duration: 3_000), owner: f.owner)
        state.record(f.observation(at: 50.1, used: 0, deadline: 6_000, duration: 3_000), owner: f.owner)
        let previous = try #require(f.series(state).previous)
        #expect(previous.checkpoints.last == 750)
        #expect(HistoryCycle.fractionIndex(of: 2_999, anchor: 0, duration: 3_000) == 47)
        #expect(HistoryCycle.fractionStart(48, anchor: 0, duration: 3_000) == 3_000)
    }

    /// Regression (probe `truncationAndRoundTrip`): passes on 635b109 too; every truncation of
    /// a valid envelope is rejected.
    @Test func everyTruncationOfAValidEnvelopeIsRejected() {
        let full = UsageHistoryStoreTests.worstCase()
        let one = try! #require(full.series.first)
        let state = UsageHistoryState(series: [one.key: one.value])
        let bytes = UsageHistoryCodec.encode(state)
        #expect(UsageHistoryCodec.decode(bytes) == .state(state))
        for count in 0..<bytes.count where UsageHistoryCodec.decode(bytes.prefix(count)) != .blocked {
            Issue.record("accepted a history truncated to \(count) bytes")
            break
        }
    }

    // MARK: R7

    /// R7: a rolling window has no pace tier on the meter; its colour falls back to the fixed
    /// bands. A scheduled window of the same values keeps its tier.
    @Test func aRollingWindowHasNoPaceTierOnTheMeter() {
        let now = Date(timeIntervalSince1970: 1_790_355_600)
        let rolling = UsageWindow(kind: .fiveHour, utilization: 28, resetSchedule: .scheduled(now.addingTimeInterval(17_000)),
                                  behavior: .rolling)
        #expect(!PaceEligibility.allowsTier(.rolling))
        #expect(PaceEligibility.pace(for: rolling, now: now, paceTolerance: .default) == nil)
        let row = LedgerRowRecipe(snapshot: .live(.opencode, windows: [rolling], at: now), percentageMode: .remaining, now: now)
        #expect(row.windows.first?.pace == nil)
        let scheduled = UsageWindow(kind: .fiveHour, utilization: 28, resetsAt: now.addingTimeInterval(17_000))
        #expect(PaceEligibility.pace(for: scheduled, now: now, paceTolerance: .default)?.tier != nil)
    }

    /// R7: the coach never classifies a rolling window (28% used at e ≈ 0 was red fast).
    @Test func theCoachNeverClassifiesARollingWindow() throws {
        let now = Date(timeIntervalSince1970: 1_790_355_600)
        let window = UsageWindow(kind: .fiveHour, utilization: 28, resetSchedule: .scheduled(now.addingTimeInterval(17_000)),
                                 behavior: .rolling)
        let observation = try #require(HistoryObservation(window: window, capturedAt: now, fallback: now, effectiveInterval: 300))
        var state: PaceTierState?
        let reading = PaceCoachReading(observation: observation, outcome: .ignored)
        #expect(reading.pace(.default) == nil)
        #expect(PaceTierMachine.advance(&state, with: reading, tolerance: .default) == [.ineligible])
        #expect(state == nil)
    }
}

/// R8 (fix round 3): the bulk-copy decoder relies on these exact layouts.
struct UsageHistoryCodecLayoutTests {
    @Test func plateauRecordsMatchTheWireLayout() {
        #expect(MemoryLayout<PlateauRecord>.size == UsageHistoryCodec.plateauBytes)
        #expect(MemoryLayout<PlateauRecord>.stride == UsageHistoryCodec.plateauBytes)
        #expect(PlateauRecord.wireOffsets.count == 5)
        for (path, offset) in PlateauRecord.wireOffsets {
            #expect(MemoryLayout<PlateauRecord>.offset(of: path) == offset, "\(path)")
        }
    }

    @Test func binRecordsMatchTheWireLayout() {
        #expect(MemoryLayout<BinRecord>.size == UsageHistoryCodec.binBytes)
        #expect(MemoryLayout<BinRecord>.stride == UsageHistoryCodec.binBytes)
        #expect(BinRecord.wireOffsets.count == 7)
        for (path, offset) in BinRecord.wireOffsets {
            #expect(MemoryLayout<BinRecord>.offset(of: path) == offset, "\(path)")
        }
        #expect(MemoryLayout<UInt16>.stride == 2)
    }

    /// The runtime check refuses any record type whose stride is not the wire's.
    @Test func aStrideOtherThanTheWiresIsRefused() {
        let bytes = Data(repeating: 1, count: 24)
        bytes.withUnsafeBytes { buffer in
            var reader = ByteReader(buffer: buffer)
            #expect(reader.records(UInt32.self, count: 2, wireStride: 3) == nil)
            #expect(reader.records(PlateauRecord.self, count: 1, wireStride: 11) == nil)
            #expect(reader.records(UInt32.self, count: 2, wireStride: 4) == [0x0101_0101, 0x0101_0101])
        }
    }

    /// A worst-case round trip through the bulk-copy path, values included.
    @Test func theBulkCopyRoundTripsEveryField() {
        let state = UsageHistoryStoreTests.worstCase()
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) == .state(state))
    }
}
