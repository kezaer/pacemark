import Foundation

/// The pure recording rules (§1 as amended by R3, R10 and fix round 1). Every time is whole Unix
/// seconds and every comparison is on integers, so no `Date` is compared here.
extension UsageHistoryState {
    /// Records one live observation for `owner`. Returns what happened; an observation that
    /// is not newer than the series' last one is ignored (a re-merge of the same capture, or
    /// a clock set back).
    @discardableResult
    public mutating func record(_ observation: HistoryObservation, owner: HistoryOwner) -> HistoryRecordOutcome {
        let time = observation.observedAt.historySeconds
        let duration = Int64(observation.duration.rounded())
        guard HistoryLimits.validDurations.contains(duration),
              observation.windowID.utf8.count <= HistoryLimits.maximumStringBytes,
              owner.raw.utf8.count <= HistoryLimits.maximumStringBytes
        else { return .ignored }
        let deadline = observation.deadline?.historySeconds
        let key = HistorySeriesKey(owner: owner, windowID: observation.windowID)

        guard var series = series[key] else {
            var created = HistorySeries(
                owner: owner,
                windowID: observation.windowID,
                cycle: HistoryCycle(
                    deadline: deadline, duration: duration, firstObserved: time, start: .firstObservation,
                    behavior: observation.behavior, precision: observation.precision,
                    quantumTenths: observation.quantumTenths
                )
            )
            Self.append(observation, at: time, afterGap: false, to: &created)
            self.series[key] = created
            enforceLimits(protecting: key)
            return HistoryRecordOutcome(recorded: true, cycle: .first, afterGap: false, valueFell: false)
        }
        guard time > series.lastSeen else { return .ignored }
        let sizeBefore = (series.tail.count, series.bins.isEmpty, series.previous == nil)

        let gap = time - series.lastSeen
        var afterGap = gap > HistoryLimits.gapThreshold(effectiveInterval: observation.effectiveInterval)
        if let lastWakeAt, series.lastSeen < lastWakeAt { afterGap = true }
        let lastTenths = series.tail.last?.tenths
        let valueFell = lastTenths.map { observation.tenths < $0 } ?? false

        let transition = Self.transition(series.cycle, to: deadline, valueFell: valueFell, duration: duration, now: time)
        let cycle: HistoryRecordOutcome.Cycle
        var fellInCycle = false
        switch transition {
        case .same(let adopted):
            // P3 (fix round 2): a deadline adopted onto a cycle that had none (Antigravity's
            // first prompt after Available) moves the cycle's anchor; bins mapped against the
            // old anchor would be misplaced, so they are dropped.
            // R5 (fix round 3): bins keep their own anchor across deadline corrections; only a
            // change of window length (their width) or this adoption clears them.
            if (series.cycle.deadline == nil && adopted != nil) || duration != series.cycle.duration {
                series.bins = []
                series.cycle.binAnchor = nil
            }
            series.cycle.deadline = adopted
            series.cycle.duration = duration
            series.cycle.behavior = observation.behavior
            series.cycle.precision = observation.precision
            // N1: one fractional reading proves the source's resolution for the cycle; a later
            // whole value proves nothing, so the finest step seen wins.
            series.cycle.quantumTenths = min(series.cycle.quantumTenths, observation.quantumTenths)
            series.cycle.maxGapSeconds = max(series.cycle.maxGapSeconds, UInt32(clamping: gap))
            if valueFell, series.cycle.behavior == .scheduled {
                series.cycle.nonMonotone = true
                fellInCycle = true
            }
            cycle = .continuing
            Self.append(observation, at: time, afterGap: afterGap, to: &series)
        case .began(let start):
            // N2: the outgoing cycle is summarized with its own length and metadata, before
            // the new one is installed.
            series.previous = Self.summary(of: series, endedBy: start)
            series.cycle = HistoryCycle(
                deadline: deadline, duration: duration, firstObserved: time, start: start,
                behavior: observation.behavior, precision: observation.precision,
                quantumTenths: observation.quantumTenths
            )
            series.tail = []
            series.bins = []
            cycle = .began(start)
            // N2: a reset that happened during sleep is not a gap inside the new cycle.
            Self.append(observation, at: time, afterGap: false, to: &series)
        }
        self.series[key] = series
        // M12 (fix round 2): growing an existing series (a new plateau, the first bins, a first
        // previous-cycle summary) is held to the byte budget too.
        if series.tail.count > sizeBefore.0 || (sizeBefore.1 && !series.bins.isEmpty)
            || (sizeBefore.2 && series.previous != nil) {
            enforceLimits(protecting: key)
        }
        return HistoryRecordOutcome(recorded: true, cycle: cycle, afterGap: afterGap, valueFell: fellInCycle)
    }

    /// A system wake (§1, R4): every series last seen before it records its next reading as
    /// after a gap, so no rate or tick spans the sleep.
    public mutating func noteWake(at date: Date) {
        lastWakeAt = date.historySeconds
    }

    /// Retention (§1): a series unseen for two window lengths is dropped. Times were
    /// validated on decode and clamped on record, so this arithmetic cannot overflow (M2).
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

    /// KTD11 display handover (R1, M1): `target` takes `source`'s series window by window.
    /// Same cycle: the tails are joined, a shared plateau keeping the longer span and the
    /// higher poll count (its silence evidence), the target keeping its own value where the
    /// two disagree; evidence the target already folded into bins is not added twice, so a
    /// repeated handover changes nothing. A newer source cycle replaces the target's; an older
    /// one is ignored. The source keeps its own series.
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
            let incomingTime = incoming.cycle.deadline ?? incoming.lastSeen
            switch Self.transition(stored.cycle, to: incoming.cycle.deadline, valueFell: false,
                                   duration: incoming.cycle.duration, now: incoming.lastSeen) {
            case .same:
                let joined = Self.joined(stored, with: incoming)
                stored.tail = joined.tail
                stored.bins = joined.bins
                stored.cycle.binAnchor = joined.binAnchor
                // P6: a same-cycle merge keeps the finest resolution either side proved.
                stored.cycle.quantumTenths = min(stored.cycle.quantumTenths, incoming.cycle.quantumTenths)
                stored.cycle.nonMonotone = stored.cycle.nonMonotone || incoming.cycle.nonMonotone
                stored.cycle.sawExhaustion = stored.cycle.sawExhaustion || incoming.cycle.sawExhaustion
                stored.cycle.maxGapSeconds = max(stored.cycle.maxGapSeconds, incoming.cycle.maxGapSeconds)
                stored.cycle.firstObserved = min(stored.cycle.firstObserved, incoming.cycle.firstObserved)
                stored.previous = stored.previous ?? incoming.previous
                Self.compact(&stored)
                series[targetKey] = stored
            case .began:
                let storedTime = stored.cycle.deadline ?? stored.lastSeen
                if incomingTime > storedTime { series[targetKey] = moved }
            }
        }
        enforceLimits(protecting: nil)
    }

    /// M2: the global series and byte limits, enforced after an insert, a handover and a
    /// load. The least recently seen series goes first; `protecting` is never evicted.
    mutating func enforceLimits(protecting protected: HistorySeriesKey?) {
        guard series.count > HistoryLimits.maximumSeries
                || UsageHistoryCodec.encodedSize(of: self) > HistoryLimits.maximumBytes
        else { return }
        var size = UsageHistoryCodec.encodedSize(of: self)
        let order = series.values.filter { $0.key != protected }.sorted { $0.lastSeen < $1.lastSeen }
        for victim in order {
            guard series.count > HistoryLimits.maximumSeries || size > HistoryLimits.maximumBytes else { break }
            series.removeValue(forKey: victim.key)
            size = UsageHistoryCodec.encodedSize(of: self)
        }
    }

    // MARK: Rules

    enum Transition: Equatable {
        /// Same cycle; the deadline to keep.
        case same(Int64?)
        case began(HistoryCycleStart)
    }

    /// R3 and N3. Same cycle while deadlines sit within 30 minutes (plus precision slack). A
    /// new cycle is a refill only with refill evidence: the value fell and either the deadline
    /// moved forward by about one window length, or the previous deadline had passed and the
    /// new one starts a session that began after a gap (it lies within one window of now and
    /// less than two windows after the old one), or the previous deadline passed and the
    /// source now gives none (an Antigravity pool back to "Available"). Anything else is a
    /// correction or a skipped cycle: a new cycle of unknown adjacency. A deadline appearing
    /// after none is adopted. A rolling window never changes cycle.
    static func transition(_ cycle: HistoryCycle, to deadline: Int64?, valueFell: Bool, duration: Int64,
                           now: Int64) -> Transition {
        guard cycle.behavior == .scheduled, let previous = cycle.deadline else { return .same(deadline ?? cycle.deadline) }
        let tolerance = HistoryLimits.refillTolerance(duration: duration, precision: cycle.precision)
        // M13/P4 (fix round 2): one elapsed rule with the meter's `PaceEligibility`: a deadline
        // has elapsed at its own second (not only after it).
        let previousElapsed = !(previous > now)
        guard let deadline else {
            return previousElapsed && valueFell ? .began(.refill) : .same(previous)
        }
        let moved = deadline - previous
        if abs(moved) <= HistoryLimits.cycleTolerance + Int64(cycle.precision.slack) { return .same(deadline) }
        // M13: an inferred new deadline must still lie ahead; a moved but elapsed one is a
        // correction, never a refill.
        guard moved > 0, valueFell, deadline > now else { return .began(.unknown) }
        if abs(moved - duration) <= tolerance { return .began(.refill) }
        let sessionAfterGap = previousElapsed && deadline - now <= duration + tolerance && moved < 2 * duration
        return .began(sessionAfterGap ? .refill : .unknown)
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
            series.cycle.binAnchor = nil
        }
        while series.tail.count > HistoryLimits.tailCapacity {
            let oldest = series.tail.removeFirst()
            guard !series.isRolling else { continue }
            // M11/R4 (fix rounds 2 and 3): coverage stays honest. Only the bins holding the
            // plateau's two observed endpoints are marked; the fractions between them stay
            // unknown. An endpoint after the deadline is not clamped into the last bin. Polls
            // count only when both endpoints share one bin, so a bin's count is proven.
            let anchor = series.cycle.binGeometryAnchor
            let first = HistoryCycle.fractionIndex(of: oldest.firstSeen, anchor: anchor, duration: series.cycle.duration)
            let last = HistoryCycle.fractionIndex(of: oldest.lastSeen, anchor: anchor, duration: series.cycle.duration)
            let indices = Set([first, last].compactMap { $0 })
            guard !indices.isEmpty else { continue }
            if series.bins.isEmpty {
                series.bins = Array(repeating: .unobserved, count: HistoryLimits.binCount)
                // R5: the bins keep this geometry for the rest of the cycle.
                series.cycle.binAnchor = anchor
            }
            for index in indices {
                fold(oldest, into: &series.bins[index], counting: first == last ? Int(oldest.livePolls) : 0)
            }
        }
    }

    /// Adds a plateau's value to a bin's extrema and `polls` (only when proven inside) to its count.
    private static func fold(_ plateau: HistoryPlateau, into bin: inout HistoryBin, counting polls: Int) {
        bin.maxTenths = bin.isObserved ? max(bin.maxTenths, plateau.tenths) : plateau.tenths
        bin.minTenths = bin.isObserved ? min(bin.minTenths, plateau.tenths) : plateau.tenths
        bin.livePolls = UInt16(clamping: Int(bin.livePolls) + polls)
        bin.afterGap = bin.afterGap || plateau.afterGap
    }

    /// §1, N2, R4 and R6: the closing cycle as 48 checkpoints at equal fractions of it, using
    /// its own length and the shared fraction boundaries (D × i / 48). A checkpoint is the
    /// latest known reading inside its fraction: a tail plateau's observed endpoint (P5: the
    /// tail wins over a coarse bin) or an observed bin's span. A fraction no observation falls
    /// in is unobserved, never carried forward and never inferred from a plateau spanning it.
    static func summary(of series: HistorySeries, endedBy next: HistoryCycleStart) -> HistoryCycleSummary {
        let cycle = series.cycle
        let binSpans: [(from: Int64, to: Int64, tenths: UInt16)] = series.bins.indices.compactMap { index in
            guard series.bins[index].isObserved else { return nil }
            let span = series.binSpan(index)
            return (span.lowerBound, span.upperBound, series.bins[index].maxTenths)
        }
        var checkpoints: [UInt16] = []
        checkpoints.reserveCapacity(HistoryLimits.checkpointCount)
        for index in 0..<HistoryLimits.checkpointCount {
            let start = HistoryCycle.fractionStart(index, anchor: cycle.anchor, duration: cycle.duration)
            let end = HistoryCycle.fractionStart(index + 1, anchor: cycle.anchor, duration: cycle.duration)
            // A checkpoint covers [start, end): an endpoint exactly at `end` is the next one's.
            let inside = { (time: Int64) in !(time < start) && time < end }
            let fromTail = series.tail.last { inside($0.firstSeen) || inside($0.lastSeen) }
            let fromBins = binSpans.last { $0.from < end && !($0.to < start) }
            checkpoints.append(fromTail?.tenths ?? fromBins?.tenths ?? HistoryLimits.unobservedTenths)
        }
        return HistoryCycleSummary(
            deadline: cycle.deadline,
            duration: cycle.duration,
            start: cycle.start,
            endedBy: next,
            firstObservedAt: cycle.firstObserved,
            lastObservedAt: series.lastSeen,
            lastTenths: series.tail.last?.tenths ?? binSpans.last?.tenths ?? 0,
            quantumTenths: cycle.quantumTenths,
            sawExhaustion: cycle.sawExhaustion,
            nonMonotone: cycle.nonMonotone,
            maxGapSeconds: cycle.maxGapSeconds,
            checkpoints: checkpoints
        )
    }

    /// M1, H3, M10, R2 and R3 (fix rounds 1–3): joins `incoming` into `own` without losing a
    /// target observation, counting any poll twice or producing overlapping spans.
    /// - Containment uses a plateau's actual endpoints: it is inside a bin only when both are.
    /// - An own tail plateau before the incoming tail and wholly inside a bin the incoming side
    ///   observed may be the same login's poll, already in that bin. Its value is kept in the
    ///   bin's extrema and its polls are combined with the incoming bin's by maximum, never
    ///   summed and never dropped: an observed bin alone does not prove a duplicate (R2).
    /// - An incoming plateau wholly inside one of the target's own observed bins, before its
    ///   tail, is already counted there and is not added.
    /// - An incoming span overlapping exactly one own span of the same value extends it, but
    ///   never into a neighbour; one overlapping several, or a different value, leaves the
    ///   target's observations as they are.
    /// - Bins are combined only when both sides share their geometry (R5); otherwise the
    ///   incoming bins are left out rather than remapped.
    /// - The tail is ordered and non-overlapping, which the decoder requires.
    private static func joined(_ own: HistorySeries, with incoming: HistorySeries)
        -> (tail: [HistoryPlateau], bins: [HistoryBin], binAnchor: Int64?) {
        let duration = own.cycle.duration
        let ownAnchor = own.bins.isEmpty ? nil : own.cycle.binGeometryAnchor
        let incomingAnchor = incoming.bins.isEmpty ? nil : incoming.cycle.binGeometryAnchor
        let sameGeometry = incoming.cycle.duration == duration && (ownAnchor == nil || incomingAnchor == nil || ownAnchor == incomingAnchor)
        let incomingBins = sameGeometry ? incoming.bins : []
        let binAnchor = ownAnchor ?? (incomingBins.isEmpty ? nil : incomingAnchor)
        var bins = own.bins.isEmpty && !incomingBins.isEmpty ? Array(repeating: HistoryBin.unobserved, count: HistoryLimits.binCount) : own.bins
        var ownPolls = bins.map { Int($0.livePolls) }
        func wholeBin(_ plateau: HistoryPlateau, anchor: Int64?) -> Int? {
            guard let anchor,
                  let first = HistoryCycle.fractionIndex(of: plateau.firstSeen, anchor: anchor, duration: duration),
                  HistoryCycle.fractionIndex(of: plateau.lastSeen, anchor: anchor, duration: duration) == first
            else { return nil }
            return first
        }

        var result = own.tail
        if !incomingBins.isEmpty, let incomingStart = incoming.tail.first?.firstSeen {
            result.removeAll { plateau in
                guard plateau.lastSeen < incomingStart, let index = wholeBin(plateau, anchor: binAnchor),
                      incomingBins[index].isObserved
                else { return false }
                fold(plateau, into: &bins[index], counting: 0)
                ownPolls[index] += Int(plateau.livePolls)
                return true
            }
        }
        let ownStart = own.tail.first?.firstSeen
        for plateau in incoming.tail {
            let overlapping = result.indices.filter { result[$0].firstSeen <= plateau.lastSeen && plateau.firstSeen <= result[$0].lastSeen }
            if overlapping.isEmpty {
                if let ownStart, plateau.lastSeen < ownStart, let index = wholeBin(plateau, anchor: ownAnchor),
                   own.bins[index].isObserved {
                    continue
                }
                result.append(plateau)
                result.sort { $0.firstSeen < $1.firstSeen }
                continue
            }
            guard overlapping.count == 1, let index = overlapping.first,
                  result[index].tenths == plateau.tenths, result[index].limited == plateau.limited
            else { continue }
            let lower = index > 0 ? result[index - 1].lastSeen + 1 : Int64.min
            let upper = index + 1 < result.count ? result[index + 1].firstSeen - 1 : Int64.max
            result[index].firstSeen = max(lower, min(result[index].firstSeen, plateau.firstSeen))
            result[index].lastSeen = min(upper, max(result[index].lastSeen, plateau.lastSeen))
            result[index].livePolls = max(result[index].livePolls, plateau.livePolls)
        }
        if !incomingBins.isEmpty {
            for index in bins.indices {
                let theirs = incomingBins[index]
                guard theirs.isObserved else { continue }
                var merged = bins[index]
                merged.maxTenths = merged.isObserved ? max(merged.maxTenths, theirs.maxTenths) : theirs.maxTenths
                merged.minTenths = merged.isObserved ? min(merged.minTenths, theirs.minTenths) : theirs.minTenths
                merged.livePolls = UInt16(clamping: max(ownPolls[index], Int(theirs.livePolls)))
                merged.afterGap = merged.afterGap || theirs.afterGap
                bins[index] = merged
            }
        }
        // Ordered and strictly non-overlapping, as the decoder requires.
        var ordered: [HistoryPlateau] = []
        for plateau in result.sorted(by: { $0.firstSeen < $1.firstSeen }) where plateau.livePolls > 0 {
            if let last = ordered.last, !(plateau.firstSeen > last.lastSeen) { continue }
            ordered.append(plateau)
        }
        return (ordered, bins, bins.isEmpty ? nil : binAnchor)
    }
}
