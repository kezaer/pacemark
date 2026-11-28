import Foundation

/// The bounded binary envelope of `usage-history.v1.bin` (§1, R10). Little-endian, fixed-width
/// records, strings interned once. A header this build does not know is never written over
/// (mirrors `UsageContinuityCache.recordState`): decoding reports `.blocked` and the store
/// stays read-only for the session.
///
/// Layout, version 1:
/// ```
/// magic "PMUH" · version u16 · reserved u16 · generation u64 · lastWakeAt i64 (min = none)
/// strings u32 · { length u16 · utf8 }
/// series u32 · { owner u32 · window u32 · deadline i64 (min = none) · duration i64 ·
///   firstObserved i64 · start u8 · behavior u8 · precision u8 · flags u8 · base i64 ·
///   tail u16 · { first u32 · span u32 · tenths u16 · polls u8 · flags u8 } ·
///   bins u8 · { max u16 · polls u16 · flags u8 } ·
///   previous u8 · [ deadline i64 · duration i64 · lastObservedAt i64 · lastTenths u16 ·
///     start u8 · endedBy u8 · flags u8 · checkpoints u8 · { u16 } ] }
/// ```
public enum UsageHistoryCodec {
    public static let currentVersion: UInt16 = 1
    static let magic: [UInt8] = Array("PMUH".utf8)
    private static let noDate = Int64.min

    /// The most bytes one series can take: the fixed header, a full tail, full bins and a
    /// full previous-cycle summary. Strings are counted separately, once per file.
    public static let maximumSeriesBytes = 4 + 4 + 8 + 8 + 8 + 4 + 8
        + 2 + HistoryLimits.tailCapacity * 12
        + 1 + HistoryLimits.binCount * 5
        + 1 + 8 + 8 + 8 + 2 + 3 + 1 + HistoryLimits.checkpointCount * 2

    public enum Decoded: Equatable, Sendable {
        case state(UsageHistoryState)
        /// Unknown magic or version, or a body this build cannot read: never overwritten.
        case blocked
    }

    // MARK: Encode

    public static func encode(_ state: UsageHistoryState) -> Data {
        var writer = ByteWriter()
        writer.bytes(magic)
        writer.u16(currentVersion)
        writer.u16(0)
        writer.u64(state.generation)
        writer.i64(state.lastWakeAt ?? noDate)

        let ordered = state.series.values.sorted {
            ($0.owner.raw, $0.windowID) < ($1.owner.raw, $1.windowID)
        }
        var strings: [String] = []
        var index: [String: UInt32] = [:]
        func intern(_ string: String) -> UInt32 {
            if let existing = index[string] { return existing }
            let next = UInt32(strings.count)
            strings.append(string)
            index[string] = next
            return next
        }
        let refs = ordered.map { (intern($0.owner.raw), intern($0.windowID)) }
        writer.u32(UInt32(strings.count))
        for string in strings {
            let utf8 = Array(string.utf8.prefix(Int(UInt16.max)))
            writer.u16(UInt16(utf8.count))
            writer.bytes(utf8)
        }

        writer.u32(UInt32(ordered.count))
        for (series, ref) in zip(ordered, refs) {
            writer.u32(ref.0)
            writer.u32(ref.1)
            let cycle = series.cycle
            writer.i64(cycle.deadline ?? noDate)
            writer.i64(cycle.duration)
            writer.i64(cycle.firstObserved)
            writer.u8(cycle.start.rawValue)
            writer.u8(cycle.behavior.rawValue)
            writer.u8(cycle.precision.rawValue)
            writer.u8((cycle.nonMonotone ? 1 : 0) | (cycle.sawExhaustion ? 2 : 0))
            let base = series.tail.first?.firstSeen ?? 0
            // Offsets are u32 seconds from the first plateau; a tail spans one cycle at most,
            // so this only drops plateaus a clock jump would have put out of range.
            let tail = series.tail.suffix(HistoryLimits.tailCapacity).filter {
                $0.firstSeen >= base && $0.lastSeen >= $0.firstSeen
                    && $0.lastSeen - base <= Int64(UInt32.max)
            }
            writer.i64(base)
            writer.u16(UInt16(tail.count))
            for plateau in tail {
                writer.u32(UInt32(plateau.firstSeen - base))
                writer.u32(UInt32(plateau.lastSeen - plateau.firstSeen))
                writer.u16(plateau.tenths)
                writer.u8(plateau.livePolls)
                writer.u8((plateau.afterGap ? 1 : 0) | (plateau.limited ? 2 : 0))
            }
            let bins = series.bins.prefix(HistoryLimits.binCount)
            writer.u8(UInt8(bins.count))
            for bin in bins {
                writer.u16(bin.maxTenths)
                writer.u16(bin.livePolls)
                writer.u8(bin.afterGap ? 1 : 0)
            }
            if let previous = series.previous {
                writer.u8(1)
                writer.i64(previous.deadline ?? noDate)
                writer.i64(previous.duration)
                writer.i64(previous.lastObservedAt)
                writer.u16(previous.lastTenths)
                writer.u8(previous.start.rawValue)
                writer.u8(previous.endedBy.rawValue)
                writer.u8((previous.sawExhaustion ? 1 : 0) | (previous.nonMonotone ? 2 : 0) | (previous.hadGap ? 4 : 0))
                let checkpoints = previous.checkpoints.prefix(HistoryLimits.checkpointCount)
                writer.u8(UInt8(checkpoints.count))
                for checkpoint in checkpoints { writer.u16(checkpoint) }
            } else {
                writer.u8(0)
            }
        }
        return writer.data
    }

    // MARK: Decode

    public static func decode(_ data: Data) -> Decoded {
        data.withUnsafeBytes { buffer -> Decoded in
            var reader = ByteReader(buffer: buffer)
            guard let magicBytes = reader.bytes(4), magicBytes == magic,
                  let version = reader.u16(), version == currentVersion,
                  reader.u16() != nil,
                  let generation = reader.u64(),
                  let wake = reader.i64(),
                  let stringCount = reader.u32()
            else { return .blocked }
            var strings: [String] = []
            strings.reserveCapacity(Int(min(stringCount, 4096)))
            for _ in 0..<stringCount {
                guard let length = reader.u16(), let string = reader.string(Int(length)) else { return .blocked }
                strings.append(string)
            }
            guard let seriesCount = reader.u32() else { return .blocked }
            var series: [HistorySeriesKey: HistorySeries] = [:]
            series.reserveCapacity(Int(min(seriesCount, UInt32(HistoryLimits.maximumSeries))))
            for _ in 0..<seriesCount {
                guard let decoded = decodeSeries(&reader, strings: strings) else { return .blocked }
                series[decoded.key] = decoded
            }
            guard reader.isAtEnd else { return .blocked }
            return .state(UsageHistoryState(
                series: series, lastWakeAt: wake == noDate ? nil : wake, generation: generation
            ))
        }
    }

    private static func decodeSeries(_ reader: inout ByteReader, strings: [String]) -> HistorySeries? {
        guard let ownerIndex = reader.u32(), let windowIndex = reader.u32(),
              Int(ownerIndex) < strings.count, Int(windowIndex) < strings.count,
              let deadline = reader.i64(), let duration = reader.i64(), let firstObserved = reader.i64(),
              let startRaw = reader.u8(), let start = HistoryCycleStart(rawValue: startRaw),
              let behaviorRaw = reader.u8(), let behavior = WindowBehavior(rawValue: behaviorRaw),
              let precisionRaw = reader.u8(), let precision = ResetPrecision(rawValue: precisionRaw),
              let cycleFlags = reader.u8(),
              let base = reader.i64(),
              let tailCount = reader.u16(), Int(tailCount) <= HistoryLimits.tailCapacity,
              duration > 0
        else { return nil }
        var tail: [HistoryPlateau] = []
        tail.reserveCapacity(Int(tailCount))
        for _ in 0..<tailCount {
            guard let first = reader.u32(), let span = reader.u32(), let tenths = reader.u16(),
                  let polls = reader.u8(), let flags = reader.u8()
            else { return nil }
            let firstSeen = base + Int64(first)
            tail.append(HistoryPlateau(
                firstSeen: firstSeen, lastSeen: firstSeen + Int64(span), tenths: tenths, livePolls: polls,
                afterGap: flags & 1 != 0, limited: flags & 2 != 0
            ))
        }
        guard let binCount = reader.u8(), binCount == 0 || Int(binCount) == HistoryLimits.binCount else { return nil }
        var bins: [HistoryBin] = []
        bins.reserveCapacity(Int(binCount))
        for _ in 0..<binCount {
            guard let maxTenths = reader.u16(), let polls = reader.u16(), let flags = reader.u8() else { return nil }
            bins.append(HistoryBin(maxTenths: maxTenths, livePolls: polls, afterGap: flags & 1 != 0))
        }
        guard let hasPrevious = reader.u8() else { return nil }
        var previous: HistoryCycleSummary?
        if hasPrevious == 1 {
            guard let previousDeadline = reader.i64(), let previousDuration = reader.i64(),
                  let lastObservedAt = reader.i64(), let lastTenths = reader.u16(),
                  let previousStartRaw = reader.u8(), let previousStart = HistoryCycleStart(rawValue: previousStartRaw),
                  let endedByRaw = reader.u8(), let endedBy = HistoryCycleStart(rawValue: endedByRaw),
                  let flags = reader.u8(),
                  let checkpointCount = reader.u8(), Int(checkpointCount) <= HistoryLimits.checkpointCount
            else { return nil }
            var checkpoints: [UInt16] = []
            checkpoints.reserveCapacity(Int(checkpointCount))
            for _ in 0..<checkpointCount {
                guard let checkpoint = reader.u16() else { return nil }
                checkpoints.append(checkpoint)
            }
            previous = HistoryCycleSummary(
                deadline: previousDeadline == noDate ? nil : previousDeadline,
                duration: previousDuration, start: previousStart, endedBy: endedBy,
                lastObservedAt: lastObservedAt, lastTenths: lastTenths,
                sawExhaustion: flags & 1 != 0, nonMonotone: flags & 2 != 0, hadGap: flags & 4 != 0,
                checkpoints: checkpoints
            )
        } else if hasPrevious != 0 {
            return nil
        }
        return HistorySeries(
            owner: HistoryOwner(raw: strings[Int(ownerIndex)]),
            windowID: strings[Int(windowIndex)],
            cycle: HistoryCycle(
                deadline: deadline == noDate ? nil : deadline, duration: duration, firstObserved: firstObserved,
                start: start, behavior: behavior, precision: precision,
                nonMonotone: cycleFlags & 1 != 0, sawExhaustion: cycleFlags & 2 != 0
            ),
            tail: tail,
            bins: bins,
            previous: previous
        )
    }
}

private struct ByteWriter {
    var data = Data()

    init() { data.reserveCapacity(64 * 1024) }

    mutating func bytes(_ bytes: [UInt8]) { data.append(contentsOf: bytes) }
    mutating func u8(_ value: UInt8) { data.append(value) }
    mutating func u16(_ value: UInt16) { append(value.littleEndian) }
    mutating func u32(_ value: UInt32) { append(value.littleEndian) }
    mutating func u64(_ value: UInt64) { append(value.littleEndian) }
    mutating func i64(_ value: Int64) { append(value.littleEndian) }

    private mutating func append<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
    }
}

private struct ByteReader {
    let buffer: UnsafeRawBufferPointer
    var offset = 0

    var isAtEnd: Bool { offset == buffer.count }

    mutating func bytes(_ count: Int) -> [UInt8]? {
        guard count >= 0, buffer.count - offset >= count else { return nil }
        defer { offset += count }
        return Array(buffer[offset..<(offset + count)])
    }

    mutating func string(_ count: Int) -> String? {
        guard count >= 0, buffer.count - offset >= count else { return nil }
        defer { offset += count }
        return String(decoding: UnsafeRawBufferPointer(rebasing: buffer[offset..<(offset + count)]), as: UTF8.self)
    }

    mutating func u8() -> UInt8? { load() }
    mutating func u16() -> UInt16? { load().map(UInt16.init(littleEndian:)) }
    mutating func u32() -> UInt32? { load().map(UInt32.init(littleEndian:)) }
    mutating func u64() -> UInt64? { load().map(UInt64.init(littleEndian:)) }
    mutating func i64() -> Int64? { load().map(Int64.init(littleEndian:)) }

    private mutating func load<T: FixedWidthInteger>() -> T? {
        let size = MemoryLayout<T>.size
        guard buffer.count - offset >= size else { return nil }
        defer { offset += size }
        return buffer.loadUnaligned(fromByteOffset: offset, as: T.self)
    }
}
