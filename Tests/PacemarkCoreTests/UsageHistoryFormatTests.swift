import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 package 1 fix round 1: the format gaps (N1–N3) and the recorder's correctness fixes
/// (M1, M2) and later-package helpers (S2). Each test fails on the code before the round.
struct UsageHistoryFormatTests {
    static let start = Date(timeIntervalSince1970: 1_798_934_400)
    static let week: TimeInterval = 7 * 86_400
    static let fiveHours: TimeInterval = 18_000
    let owner = HistoryOwner(raw: "t:format")

    func observation(
        at minutes: Double, used: Double, deadline: TimeInterval? = week, window: String = "weekly",
        duration: TimeInterval = week, quantum: UInt8 = 10, interval: TimeInterval = 300
    ) -> HistoryObservation {
        HistoryObservation(
            windowID: window, observedAt: Self.start.addingTimeInterval(minutes * 60), tenths: UInt16((used * 10).rounded()),
            deadline: deadline.map(Self.start.addingTimeInterval), duration: duration, quantumTenths: quantum,
            effectiveInterval: interval
        )
    }

    func series(_ state: UsageHistoryState, window: String = "weekly", owner: HistoryOwner? = nil) -> HistorySeries {
        state.series[HistorySeriesKey(owner: owner ?? self.owner, windowID: window)]!
    }

    // MARK: N1 resolution

    @Test func theSourceResolutionTravelsFromTheWindowToTheStoredCycle() throws {
        let fractional = UsageWindow(kind: .weekly, utilization: 12.34, resetSchedule: .scheduled(Self.start),
                                     utilizationQuantumTenths: UtilizationQuantum.fractional)
        let made = try #require(HistoryObservation(window: fractional, capturedAt: Self.start.addingTimeInterval(-60),
                                                   fallback: Self.start, effectiveInterval: 300))
        #expect(made.quantumTenths == 1)
        var state = UsageHistoryState()
        state.record(made, owner: owner)
        #expect(series(state).cycle.quantumTenths == 1)
        #expect(UsageHistoryCodec.decode(UsageHistoryCodec.encode(state)) == .state(state))
        // A later whole value (as delivered) does not coarsen what a fractional one proved.
        state.record(observation(at: 5, used: 13, deadline: 0, quantum: 10), owner: owner)
        #expect(series(state).cycle.quantumTenths == 1)
        // Unknown resolution is the conservative whole percent.
        #expect(UsageWindow(kind: .weekly, utilization: 1, resetsAt: Self.start).utilizationQuantumTenths == 10)
        #expect(UtilizationQuantum.asDelivered(12.5) == 1)
        #expect(UtilizationQuantum.asDelivered(12) == 10)
    }

    // MARK: N2 summary honesty

    /// N2(a): a reset that happened during sleep starts the new cycle without a gap flag; the
    /// outcome still breaks the evaluator's continuity.
    @Test func aNewCyclesFirstPlateauIsNotAfterAGap() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 60), owner: owner)
        state.noteWake(at: Self.start.addingTimeInterval(7 * 86_400))
        let outcome = state.record(observation(at: 7 * 1440 + 30, used: 1, deadline: 2 * Self.week), owner: owner)
        #expect(outcome.cycle == .began(.refill))
        #expect(outcome.afterGap)
        #expect(series(state).tail.map(\.afterGap) == [false])
    }

    /// N2(b): a checkpoint over an unobserved span is unobserved, never the value before it.
    @Test func checkpointsAreNeverCarriedAcrossAnUnobservedSpan() throws {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10, interval: 3_600), owner: owner)
        state.record(observation(at: 60, used: 11, interval: 3_600), owner: owner)
        // Nothing for five days, then two readings near the end.
        state.record(observation(at: 6 * 1440, used: 50, interval: 3_600), owner: owner)
        state.record(observation(at: 6 * 1440 + 60, used: 51, interval: 3_600), owner: owner)
        state.record(observation(at: 7 * 1440 + 5, used: 1, deadline: 2 * Self.week, interval: 3_600), owner: owner)
        let checkpoints = try #require(series(state).previous?.checkpoints)
        #expect(checkpoints[0] == 110)
        #expect(checkpoints[1...39].allSatisfy { $0 == HistoryLimits.unobservedTenths })
        #expect(checkpoints[41] == 510)
    }

    /// N2(c): the summary keeps when the cycle was first seen and its longest gap, so a night's
    /// sleep (8 h) is told apart from a multi-day blackout.
    @Test func theSummaryKeepsFirstObservationAndLongestGap() throws {
        var night = UsageHistoryState()
        for hour in stride(from: 0.0, to: 168, by: 1) where Int(hour) % 24 < 16 {
            night.record(observation(at: hour * 60, used: hour / 4, interval: 3_600), owner: owner)
        }
        night.record(observation(at: 168 * 60 + 5, used: 1, deadline: 2 * Self.week, interval: 3_600), owner: owner)
        let slept = try #require(series(night).previous)
        #expect(slept.firstObservedAt == Self.start.historySeconds)
        #expect(slept.maxGapSeconds == 9 * 3_600)

        var blackout = UsageHistoryState()
        blackout.record(observation(at: 0, used: 10, interval: 3_600), owner: owner)
        blackout.record(observation(at: 5 * 1440, used: 40, interval: 3_600), owner: owner)
        blackout.record(observation(at: 7 * 1440 + 5, used: 1, deadline: 2 * Self.week, interval: 3_600), owner: owner)
        #expect(try #require(series(blackout).previous).maxGapSeconds == 5 * 86_400)
    }

    /// N2 and Astra medium: a 31-day cycle followed by a 28-day one is summarized as 31 days.
    @Test func theOutgoingCycleIsSummarizedWithItsOwnLength() throws {
        let day: TimeInterval = 86_400
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 30, deadline: 31 * day, window: "billing:Monthly", duration: 31 * day), owner: owner)
        state.record(observation(at: 31 * 1440 + 5, used: 1, deadline: 59 * day, window: "billing:Monthly", duration: 28 * day),
                     owner: owner)
        let monthly = series(state, window: "billing:Monthly")
        #expect(monthly.cycle.start == .refill)
        #expect(monthly.previous?.duration == Int64(31 * day))
        #expect(monthly.cycle.duration == Int64(28 * day))
    }

    // MARK: N3 5-hour refills

    /// N3: Antigravity's unused pool reports its elapsed reset; the meter drops it, and so does
    /// history, so a pool back to "Available" is a refill of unknown deadline, not a fall.
    @Test func anAntigravityPoolBackToAvailableIsARefill() throws {
        let kind = AntigravityProvider.windowKind(.gemini, .fiveHour)
        #expect(AntigravityRowLabels.parse(kind) != nil)
        let deadline = Self.start.addingTimeInterval(Self.fiveHours)
        func read(_ minutes: Double, _ used: Double, _ reset: Date?) -> HistoryObservation {
            let window = UsageWindow(kind: kind, utilization: used,
                                     resetSchedule: reset.map(ResetSchedule.scheduled) ?? .unresolved(.absent))
            return HistoryObservation(window: window, capturedAt: Self.start.addingTimeInterval(minutes * 60),
                                      fallback: Self.start, effectiveInterval: 300)!
        }
        var state = UsageHistoryState()
        state.record(read(0, 40, deadline), owner: owner)
        // After the reset: 0% used and the same, elapsed deadline.
        let available = read(320, 0, deadline)
        #expect(available.deadline == nil)
        #expect(state.record(available, owner: owner).cycle == .began(.refill))
        #expect(!series(state, window: kind.persistentID).cycle.nonMonotone)
        // The first prompt brings a deadline: adopted onto the same cycle.
        let firstPrompt = read(330, 2, Self.start.addingTimeInterval(330 * 60 + Self.fiveHours))
        #expect(state.record(firstPrompt, owner: owner).cycle == .continuing)
        #expect(series(state, window: kind.persistentID).cycle.deadline == firstPrompt.deadline?.historySeconds)
    }

    /// N3: a 5-hour session that starts after a gap (its deadline is one window from now, not
    /// one window after the old one) is a refill, not an unknown cycle.
    @Test func aSessionStartingAfterAGapIsARefill() {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 70, deadline: Self.fiveHours, window: "fiveHour", duration: Self.fiveHours),
                     owner: owner)
        // Two hours after the old reset, a new session runs to now + 5 h.
        let now = 7.0 * 60
        let outcome = state.record(observation(at: now, used: 3, deadline: now * 60 + Self.fiveHours, window: "fiveHour",
                                               duration: Self.fiveHours), owner: owner)
        #expect(outcome.cycle == .began(.refill))
        // A deadline two windows or more after the old one stays unknown.
        var skipped = UsageHistoryState()
        skipped.record(observation(at: 0, used: 70, deadline: Self.fiveHours, window: "fiveHour", duration: Self.fiveHours),
                       owner: owner)
        let late = 16.0 * 60
        #expect(skipped.record(observation(at: late, used: 1, deadline: late * 60 + Self.fiveHours, window: "fiveHour",
                                           duration: Self.fiveHours), owner: owner).cycle == .began(.unknown))
    }

    // MARK: M1 handover

    /// M1: a shared plateau keeps its newer end and higher poll count.
    @Test func aHandoverKeepsTheExtensionOfASharedPlateau() {
        var state = UsageHistoryState()
        let shown = HistoryOwner(raw: "t:shown")
        state.record(observation(at: 0, used: 10), owner: owner)
        state.record(observation(at: 5, used: 10), owner: owner)
        for minute in stride(from: 0.0, through: 20, by: 5) { state.record(observation(at: minute, used: 10), owner: shown) }
        state.handOver(from: shown, to: owner)
        let tail = series(state).tail
        #expect(tail.count == 1)
        #expect(tail[0].lastSeen - tail[0].firstSeen == 20 * 60)
        #expect(tail[0].livePolls == 5)
    }

    /// M1: handing over twice equals handing over once, across the tail and bin boundary.
    @Test func repeatedHandoversAreIdempotentAcrossTheBins() {
        var state = UsageHistoryState()
        let shown = HistoryOwner(raw: "t:shown")
        for index in 0..<150 {
            state.record(observation(at: Double(index) * 30, used: Double(index) / 4), owner: shown)
            if index > 80 { state.record(observation(at: Double(index) * 30, used: Double(index) / 4), owner: owner) }
        }
        state.handOver(from: shown, to: owner)
        let once = series(state)
        state.handOver(from: shown, to: owner)
        #expect(series(state) == once)
        #expect(once.tail.count == HistoryLimits.tailCapacity)
        let polls = once.tail.reduce(0) { $0 + Int($1.livePolls) } + once.bins.reduce(0) { $0 + Int($1.livePolls) }
        #expect(polls == 150)
    }

    /// M2: the global limits hold after a handover adds series.
    @Test func aHandoverRespectsTheGlobalSeriesLimit() {
        var state = UsageHistoryState()
        for index in 0..<HistoryLimits.maximumSeries {
            state.record(observation(at: Double(index), used: 1, window: "w\(index)"), owner: owner)
        }
        let other = HistoryOwner(raw: "t:other")
        state.record(observation(at: 10_000, used: 1, window: "extra"), owner: other)
        state.handOver(from: owner, to: HistoryOwner(raw: "t:target"))
        #expect(state.series.count <= HistoryLimits.maximumSeries)
        #expect(UsageHistoryCodec.encodedSize(of: state) <= HistoryLimits.maximumBytes)
    }

    // MARK: S2 helpers

    @Test func pollCountsIncludeWhollyContainedBins() {
        var state = UsageHistoryState()
        for index in 0..<200 { state.record(observation(at: Double(index) * 30, used: Double(index) / 4), owner: owner) }
        let bounded = series(state)
        let start = Self.start.historySeconds
        #expect(bounded.livePolls(from: start, to: start + Int64(Self.week)) == 200)
        #expect(bounded.bins.contains { $0.isObserved && $0.minTenths < $0.maxTenths })
    }

    @Test func pollsAfterTheLastRiseCountOnlyLaterPolls() throws {
        var state = UsageHistoryState()
        state.record(observation(at: 0, used: 10), owner: owner)
        state.record(observation(at: 5, used: 12), owner: owner)
        for minute in stride(from: 10.0, through: 30, by: 5) { state.record(observation(at: minute, used: 12), owner: owner) }
        let after = try #require(series(state).pollsAfterLastRise())
        #expect(after.risenAt == Self.start.addingTimeInterval(300).historySeconds)
        #expect(after.polls == 5)
        var flat = UsageHistoryState()
        flat.record(observation(at: 0, used: 10), owner: owner)
        #expect(series(flat).pollsAfterLastRise() == nil)
    }
}

/// P3/P4 fix round 1 at the provider boundary: D2 (declared lengths) and N1 (resolution as
/// delivered) for Codex and Grok.
struct UsageHistoryProviderBoundaryTests {
    static let now = Date(timeIntervalSince1970: 1_798_934_400)

    /// D2: a Codex window of a non-standard declared length keeps that length, so it gets a
    /// pace and a history instead of being skipped for its label.
    @Test func aCodexWindowKeepsItsDeclaredLength() throws {
        let window = try #require(CodexWindowMapping.windows([CodexLimitBucket(
            label: nil,
            primary: CodexLimitWindow(usedPercent: 12.5, windowSeconds: 129_600, resetsAt: Self.now.addingTimeInterval(64_800)),
            secondary: nil
        )]).first)
        #expect(window.kind == .other("36h"))
        #expect(window.declaredDuration == 129_600)
        #expect(window.utilizationQuantumTenths == UtilizationQuantum.fractional)
        #expect(MenuBarPace.duration(for: window) == 129_600)
        #expect(MenuBarPace(window: window, now: Self.now, paceTolerance: .default)?.tier != nil)
        let observation = try #require(HistoryObservation(window: window, capturedAt: Self.now, fallback: Self.now,
                                                          effectiveInterval: 300))
        #expect(observation.duration == 129_600)
        #expect(observation.quantumTenths == 1)

        let whole = try #require(CodexWindowMapping.windows([CodexLimitBucket(
            label: nil,
            primary: CodexLimitWindow(usedPercent: 12, windowSeconds: 18_000, resetsAt: Self.now.addingTimeInterval(3_600)),
            secondary: nil
        )]).first)
        #expect(whole.kind == .fiveHour)
        #expect(whole.utilizationQuantumTenths == UtilizationQuantum.wholePercent)
    }
}
