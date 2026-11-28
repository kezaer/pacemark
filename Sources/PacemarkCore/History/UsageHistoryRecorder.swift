import Foundation

/// The pure recording rules (§1 as amended by R3 and R10). Every time is whole Unix seconds
/// and every comparison is on integers, so no `Date` is compared here.
extension UsageHistoryState {
    /// Records one live observation for `owner`. Returns what happened; an observation that
    /// is not newer than the series' last one is ignored (a re-merge of the same capture, or
    /// a clock set back).
    @discardableResult
    public mutating func record(_ observation: HistoryObservation, owner: HistoryOwner) -> HistoryRecordOutcome {
        let time = observation.observedAt.historySeconds
        let duration = Int64(observation.duration.rounded())
        guard duration > 0 else { return .ignored }
        let deadline = observation.deadline?.historySeconds
        let key = HistorySeriesKey(owner: owner, windowID: observation.windowID)

        guard var series = series[key] else {
            var created = HistorySeries(
                owner: owner,
                windowID: observation.windowID,
                cycle: HistoryCycle(
                    deadline: deadline, duration: duration, firstObserved: time, start: .firstObservation,
                    behavior: observation.behavior, precision: observation.precision
                )
            )
            Self.append(observation, at: time, afterGap: false, to: &created)
            insert(created)
            return HistoryRecordOutcome(recorded: true, cycle: .first, afterGap: false, valueFell: false)
        }
        guard time > series.lastSeen else { return .ignored }

        var afterGap = time - series.lastSeen > HistoryLimits.gapThreshold(effectiveInterval: observation.effectiveInterval)
        if let lastWakeAt, series.lastSeen < lastWakeAt { afterGap = true }

        let lastTenths = series.tail.last?.tenths
        let valueFell = lastTenths.map { observation.tenths < $0 } ?? false
        series.cycle.duration = duration
        series.cycle.behavior = observation.behavior
        series.cycle.precision = observation.precision

        let transition = Self.transition(series.cycle, to: deadline, valueFell: valueFell, duration: duration)
        let cycle: HistoryRecordOutcome.Cycle
        var fellInCycle = false
        switch transition {
        case .same(let adopted):
            series.cycle.deadline = adopted
            if valueFell, series.cycle.behavior == .scheduled {
                series.cycle.nonMonotone = true
                fellInCycle = true
            }
            cycle = .continuing
        case .began(let start):
            series.previous = Self.summary(of: series, endedBy: start)
            series.cycle = HistoryCycle(
                deadline: deadline, duration: duration, firstObserved: time, start: start,
                behavior: observation.behavior, precision: observation.precision
            )
            series.tail = []
            series.bins = []
            cycle = .began(start)
        }

        Self.append(observation, at: time, afterGap: afterGap, to: &series)
        self.series[key] = series
        return HistoryRecordOutcome(recorded: true, cycle: cycle, afterGap: afterGap, valueFell: fellInCycle)
    }

    /// A system wake (§1, R4): every series last seen before it records its next reading as
    /// after a gap, so no rate or tick spans the sleep.
    public mutating func noteWake(at date: Date) {
        lastWakeAt = date.historySeconds
    }

    /// Retention (§1): a series unseen for two window lengths is dropped.
    public mutating func prune(now date: Date) {
        let now = date.historySeconds
        series = series.filter { _, series in now - series.lastSeen < 2 * series.cycle.duration }
    }

    /// Keeps only the series of `owners` (R1: an owner nothing references any more belongs to
    /// an account that was removed, reset or replaced).
    public mutating func retain(owners: Set<HistoryOwner>) {
        series = series.filter { owners.contains($0.key.owner) }
    }

    public mutating func purge(owner: HistoryOwner) {
        series = series.filter { $0.key.owner != owner }
    }

    /// KTD11 display handover (R1): `target` takes `source`'s series window by window. Same
    /// cycle: the two tails are joined, the target keeping its own evidence where both cover
    /// the same time. A newer source cycle replaces the target's; an older one is ignored.
    /// The source keeps its own series, as the notification coordinator's handover does.
    public mutating func handOver(from source: HistoryOwner, to target: HistoryOwner) {
        guard source != target else { return }
        for (key, incoming) in series where key.owner == source {
            let targetKey = HistorySeriesKey(owner: target, windowID: key.windowID)
            var moved = incoming
            moved.owner = target
            guard var stored = series[targetKey] else {
                series[targetKey] = moved
                continue
            }
            switch Self.transition(stored.cycle, to: incoming.cycle.deadline, valueFell: false, duration: incoming.cycle.duration) {
            case .same:
                stored.tail = Self.joined(stored.tail, with: incoming.tail)
                stored.bins = Self.joined(stored.bins, with: incoming.bins)
                stored.cycle.nonMonotone = stored.cycle.nonMonotone || incoming.cycle.nonMonotone
                stored.cycle.sawExhaustion = stored.cycle.sawExhaustion || incoming.cycle.sawExhaustion
                stored.cycle.firstObserved = min(stored.cycle.firstObserved, incoming.cycle.firstObserved)
                stored.previous = stored.previous ?? incoming.previous
                Self.compact(&stored)
                series[targetKey] = stored
            case .began:
                let incomingIsNewer = (incoming.cycle.deadline ?? incoming.lastSeen) > (stored.cycle.deadline ?? stored.lastSeen)
                if incomingIsNewer { series[targetKey] = moved }
            }
        }
    }

    // MARK: Rules

    enum Transition: Equatable {
        /// Same cycle; the deadline to keep.
        case same(Int64?)
        case began(HistoryCycleStart)
    }

    /// R3: same cycle while deadlines sit within 30 minutes (plus precision slack). A deadline
    /// change is a refill only with refill evidence: the value dropped and the deadline moved
    /// forward by about one window length. Anything else is a correction or a skipped cycle:
    /// a new cycle of unknown adjacency. A rolling window never changes cycle.
    static func transition(_ cycle: HistoryCycle, to deadline: Int64?, valueFell: Bool, duration: Int64) -> Transition {
        guard cycle.behavior == .scheduled else { return .same(deadline ?? cycle.deadline) }
        guard let previous = cycle.deadline, let deadline else { return .same(deadline ?? cycle.deadline) }
        let moved = deadline - previous
        if abs(moved) <= HistoryLimits.cycleTolerance + Int64(cycle.precision.slack) { return .same(deadline) }
        let aboutOneWindow = abs(moved - duration) <= HistoryLimits.refillTolerance(duration: duration, precision: cycle.precision)
        return .began(moved > 0 && aboutOneWindow && valueFell ? .refill : .unknown)
    }

    private static func append(_ observation: HistoryObservation, at time: Int64, afterGap: Bool, to series: inout HistorySeries) {
        let limited = observation.isLimited
        if observation.tenths >= 1000 || limited { series.cycle.sawExhaustion = true }
        let subSpan = HistoryLimits.subSpan(duration: series.cycle.duration)
        if let index = series.tail.indices.last {
            let last = series.tail[index]
            if !afterGap, last.tenths == observation.tenths, last.limited == limited,
               time - last.firstSeen <= subSpan, last.livePolls < .max {
                series.tail[index].lastSeen = time
                series.tail[index].livePolls += 1
                return
            }
        }
        series.tail.append(HistoryPlateau(
            firstSeen: time, lastSeen: time, tenths: observation.tenths, livePolls: 1, afterGap: afterGap, limited: limited
        ))
        compact(&series)
    }

    /// R10: the tail keeps full fidelity; what falls out of it folds into the cycle's coarse
    /// bins. A rolling window keeps one window length and no bins.
    static func compact(_ series: inout HistorySeries) {
        if series.isRolling, let last = series.tail.last?.lastSeen {
            series.tail.removeAll { last - $0.lastSeen > series.cycle.duration }
            series.bins = []
        }
        while series.tail.count > HistoryLimits.tailCapacity {
            let oldest = series.tail.removeFirst()
            guard !series.isRolling else { continue }
            if series.bins.isEmpty { series.bins = Array(repeating: .unobserved, count: HistoryLimits.binCount) }
            let index = binIndex(of: (oldest.firstSeen + oldest.lastSeen) / 2, in: series.cycle)
            var bin = series.bins[index]
            bin.maxTenths = bin.isObserved ? max(bin.maxTenths, oldest.tenths) : oldest.tenths
            bin.livePolls = bin.livePolls.addingReportingOverflow(UInt16(oldest.livePolls)).overflow
                ? .max : bin.livePolls + UInt16(oldest.livePolls)
            bin.afterGap = bin.afterGap || oldest.afterGap
            series.bins[index] = bin
        }
    }

    static func binIndex(of time: Int64, in cycle: HistoryCycle) -> Int {
        let width = max(1, cycle.duration / Int64(HistoryLimits.binCount))
        let index = (time - cycle.anchor) / width
        return Int(min(Int64(HistoryLimits.binCount - 1), max(0, index)))
    }

    /// §1: the closing cycle as 48 checkpoints at equal fractions of it. A checkpoint before
    /// the first or after the last observation is unobserved.
    static func summary(of series: HistorySeries, endedBy next: HistoryCycleStart) -> HistoryCycleSummary {
        let cycle = series.cycle
        var points: [(time: Int64, tenths: UInt16)] = []
        let width = max(1, cycle.duration / Int64(HistoryLimits.binCount))
        for (index, bin) in series.bins.enumerated() where bin.isObserved {
            points.append((cycle.anchor + Int64(index + 1) * width - 1, bin.maxTenths))
        }
        points += series.tail.map { ($0.lastSeen, $0.tenths) }
        points.sort { $0.time < $1.time }
        let first = min(cycle.firstObserved, points.first?.time ?? cycle.firstObserved)
        let last = series.lastSeen
        let step = max(1, cycle.duration / Int64(HistoryLimits.checkpointCount))
        var checkpoints: [UInt16] = []
        checkpoints.reserveCapacity(HistoryLimits.checkpointCount)
        var cursor = 0
        var current: UInt16?
        for index in 0..<HistoryLimits.checkpointCount {
            let time = cycle.anchor + Int64(index + 1) * step
            while cursor < points.count, points[cursor].time <= time {
                current = points[cursor].tenths
                cursor += 1
            }
            let observed = time >= first && time - step <= last
            checkpoints.append(observed ? (current ?? HistoryLimits.unobservedTenths) : HistoryLimits.unobservedTenths)
        }
        return HistoryCycleSummary(
            deadline: cycle.deadline,
            duration: cycle.duration,
            start: cycle.start,
            endedBy: next,
            lastObservedAt: last,
            lastTenths: series.tail.last?.tenths ?? points.last?.tenths ?? 0,
            sawExhaustion: cycle.sawExhaustion,
            nonMonotone: cycle.nonMonotone,
            hadGap: series.tail.contains(where: \.afterGap) || series.bins.contains(where: \.afterGap),
            checkpoints: checkpoints
        )
    }

    private static func joined(_ own: [HistoryPlateau], with incoming: [HistoryPlateau]) -> [HistoryPlateau] {
        let added = incoming.filter { plateau in
            !own.contains { $0.firstSeen <= plateau.lastSeen && plateau.firstSeen <= $0.lastSeen }
        }
        return (own + added).sorted { $0.firstSeen < $1.firstSeen }
    }

    private static func joined(_ own: [HistoryBin], with incoming: [HistoryBin]) -> [HistoryBin] {
        guard !incoming.isEmpty else { return own }
        guard !own.isEmpty else { return incoming }
        return zip(own, incoming).map { mine, theirs in
            guard theirs.isObserved else { return mine }
            guard mine.isObserved else { return theirs }
            return HistoryBin(maxTenths: max(mine.maxTenths, theirs.maxTenths),
                              livePolls: max(mine.livePolls, theirs.livePolls),
                              afterGap: mine.afterGap || theirs.afterGap)
        }
    }

    /// R10 global series limit: the least recently seen series goes first.
    private mutating func insert(_ created: HistorySeries) {
        series[created.key] = created
        while series.count > HistoryLimits.maximumSeries,
              let victim = series.values.filter({ $0.key != created.key }).min(by: { $0.lastSeen < $1.lastSeen }) {
            series.removeValue(forKey: victim.key)
        }
    }
}
