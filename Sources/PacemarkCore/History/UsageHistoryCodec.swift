import Foundation

/// The bounded binary envelope of `usage-history.v1.bin` (§1, R10, fix round 1). Little-endian,
/// fixed-width records, strings interned once. A header this build does not know, or a body
/// that fails validation, is never written over (mirrors `UsageContinuityCache.recordState`):
/// decoding reports `.blocked` and the store stays read-only until Forget History.
///
/// Layout, version 1 (unreleased until package 1 ships, so fix round 1 amends it in place):
/// ```
/// magic "PMUH" · version u16 · reserved u16 · generation u64 · lastWakeAt i64 (min = none)
/// strings u32 · { length u16 · utf8 }
/// series u32 · { owner u32 · window u32 · deadline i64 (min = none) · duration i64 ·
///   firstObserved i64 · start u8 · behavior u8 · precision u8 · quantum u8 · flags u8 ·
///   maxGap u32 · binAnchor i64 (min = none) · base i64 ·
///   tail u16 · { first u32 · span u32 · tenths u16 · polls u8 · flags u8 } ·
///   bins u8 · { max u16 · min u16 · polls u16 · flags u8 } ·
///   previous u8 · [ deadline i64 · duration i64 · anchor i64 · firstObserved i64 · lastObserved i64 ·
///     lastTenths u16 · maxGap u32 · start u8 · endedBy u8 · quantum u8 · flags u8 ·
///     checkpoints u8 · { u16 } ] }
/// ```
public enum UsageHistoryCodec {
    public static let currentVersion: UInt16 = 1
    static let magic: [UInt8] = Array("PMUH".utf8)
    private static let noDate = Int64.min

    static let headerBytes = 4 + 2 + 2 + 8 + 8 + 4 + 4
    static let seriesHeaderBytes = 4 + 4 + 8 + 8 + 8 + 5 + 4 + 8 + 8
    static let plateauBytes = 12
    static let binBytes = 7
    static let previousHeaderBytes = 8 + 8 + 8 + 8 + 8 + 2 + 4 + 4 + 1

    /// The most bytes one series can take: the fixed header, a full tail, full bins and a
    /// full previous-cycle summary. Strings are counted separately, once per file.
    public static let maximumSeriesBytes = seriesHeaderBytes
        + 2 + HistoryLimits.tailCapacity * plateauBytes
        + 1 + HistoryLimits.binCount * binBytes
        + 1 + previousHeaderBytes + HistoryLimits.checkpointCount * 2

    public enum Decoded: Equatable, Sendable {
        case state(UsageHistoryState)
        /// Unknown magic or version, or a body this build cannot read or trust: never overwritten.
        case blocked
    }

    /// The exact encoded size, strings included (M2's byte limit), without encoding.
    static func encodedSize(of state: UsageHistoryState) -> Int {
        var strings: Set<String> = []
        var size = headerBytes
        for series in state.series.values {
            strings.insert(series.owner.raw)
            strings.insert(series.windowID)
            size += seriesHeaderBytes + 2 + min(series.tail.count, HistoryLimits.tailCapacity) * plateauBytes
                + 1 + min(series.bins.count, HistoryLimits.binCount) * binBytes + 1
            if let previous = series.previous {
                size += previousHeaderBytes + min(previous.checkpoints.count, HistoryLimits.checkpointCount) * 2
            }
        }
        return size + strings.reduce(0) { $0 + 2 + min($1.utf8.count, Int(UInt16.max)) }
    }

    // MARK: Encode

    public static func encode(_ state: UsageHistoryState) -> Data {
        var writer = ByteWriter(capacity: encodedSize(of: state))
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
            writer.u8(cycle.quantumTenths)
            writer.u8((cycle.nonMonotone ? 1 : 0) | (cycle.sawExhaustion ? 2 : 0))
            writer.u32(cycle.maxGapSeconds)
            writer.i64(cycle.binAnchor ?? noDate)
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
            let bins = series.bins.count == HistoryLimits.binCount ? series.bins : []
            writer.u8(UInt8(bins.count))
            for bin in bins {
                writer.u16(bin.maxTenths)
                writer.u16(bin.minTenths)
                writer.u16(bin.livePolls)
                writer.u8(bin.afterGap ? 1 : 0)
            }
            if let previous = series.previous {
                writer.u8(1)
                writer.i64(previous.deadline ?? noDate)
                writer.i64(previous.duration)
                writer.i64(previous.anchor)
                writer.i64(previous.firstObservedAt)
                writer.i64(previous.lastObservedAt)
                writer.u16(previous.lastTenths)
                writer.u32(previous.maxGapSeconds)
                writer.u8(previous.start.rawValue)
                writer.u8(previous.endedBy.rawValue)
                writer.u8(previous.quantumTenths)
                writer.u8((previous.sawExhaustion ? 1 : 0) | (previous.nonMonotone ? 2 : 0))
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

    /// M2: every count, enum, time and length is validated before use; any violation blocks.
    /// M8: each fixed-width block is bounds-checked once, then read without per-field checks.
    public static func decode(_ data: Data) -> Decoded {
        data.withUnsafeBytes { buffer -> Decoded in
            var reader = ByteReader(buffer: buffer)
            guard reader.has(headerBytes - 4),
                  reader.uncheckedBytesEqual(magic),
                  reader.u16() == currentVersion
            else { return .blocked }
            _ = reader.u16()
            let generation = reader.u64()
            let wake = reader.i64()
            guard wake == noDate || HistoryLimits.validTimes.contains(wake) else { return .blocked }
            guard reader.has(4) else { return .blocked }
            let stringCount = Int(reader.u32())
            // Two strings per series at most, so a count beyond that is corruption.
            guard stringCount <= 8 * HistoryLimits.maximumSeries else { return .blocked }
            var strings: [String] = []
            strings.reserveCapacity(stringCount)
            for _ in 0..<stringCount {
                guard reader.has(2) else { return .blocked }
                let length = Int(reader.u16())
                guard length <= HistoryLimits.maximumStringBytes, reader.has(length) else { return .blocked }
                strings.append(reader.string(length))
            }
            guard reader.has(4) else { return .blocked }
            let seriesCount = Int(reader.u32())
            guard seriesCount <= 4 * HistoryLimits.maximumSeries else { return .blocked }
            var series: [HistorySeriesKey: HistorySeries] = [:]
            series.reserveCapacity(seriesCount)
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
        guard reader.has(seriesHeaderBytes + 2) else { return nil }
        let ownerIndex = Int(reader.u32()), windowIndex = Int(reader.u32())
        let deadline = reader.i64(), duration = reader.i64(), firstObserved = reader.i64()
        let startRaw = reader.u8(), behaviorRaw = reader.u8(), precisionRaw = reader.u8()
        let quantum = reader.u8(), cycleFlags = reader.u8()
        let maxGap = reader.u32()
        let binAnchor = reader.i64()
        let base = reader.i64()
        let tailCount = Int(reader.u16())
        guard ownerIndex < strings.count, windowIndex < strings.count,
              let start = HistoryCycleStart(rawValue: startRaw),
              let behavior = WindowBehavior(rawValue: behaviorRaw),
              let precision = ResetPrecision(rawValue: precisionRaw),
              quantum > 0,
              deadline == noDate || HistoryLimits.validTimes.contains(deadline),
              HistoryLimits.validDurations.contains(duration),
              HistoryLimits.validTimes.contains(firstObserved),
              HistoryLimits.validTimes.contains(base),
              binAnchor == noDate || HistoryLimits.validBinAnchors.contains(binAnchor),
              tailCount <= HistoryLimits.tailCapacity,
              reader.has(tailCount * plateauBytes + 1)
        else { return nil }
        // M8 (fix round 2): the whole tail block is copied in one go into records with the
        // file's own 12-byte layout (Apple platforms are little-endian, as the file is), so a
        // debug build does not pay six generic loads per plateau.
        guard let records = reader.records(PlateauRecord.self, count: tailCount, wireStride: plateauBytes) else { return nil }
        var tail: [HistoryPlateau] = []
        tail.reserveCapacity(tailCount)
        var previousEnd = Int64.min
        for record in records {
            let firstSeen = base + Int64(record.first)
            let lastSeen = firstSeen + Int64(record.span)
            // M12 (fix round 2): a plateau holds at least one poll.
            guard lastSeen <= HistoryLimits.validTimes.upperBound, record.tenths <= 1_000, record.polls > 0,
                  !(firstSeen < previousEnd)
            else { return nil }
            previousEnd = lastSeen
            tail.append(HistoryPlateau(firstSeen: firstSeen, lastSeen: lastSeen, tenths: record.tenths,
                                       livePolls: record.polls, afterGap: record.flags & 1 != 0,
                                       limited: record.flags & 2 != 0))
        }
        let binCount = Int(reader.u8())
        // F5 (fix round 4): bins and their anchor come together.
        guard binCount == 0 || binCount == HistoryLimits.binCount, (binCount == 0) == (binAnchor == noDate),
              reader.has(binCount * binBytes + 1)
        else { return nil }
        guard let binRecords = reader.records(BinRecord.self, count: binCount, wireStride: binBytes) else { return nil }
        let bins = binRecords.map {
            HistoryBin(maxTenths: UInt16($0.max0) | UInt16($0.max1) << 8, minTenths: UInt16($0.min0) | UInt16($0.min1) << 8,
                       livePolls: UInt16($0.polls0) | UInt16($0.polls1) << 8, afterGap: $0.flags & 1 != 0)
        }
        let hasPrevious = reader.u8()
        var previous: HistoryCycleSummary?
        if hasPrevious == 1 {
            guard reader.has(previousHeaderBytes) else { return nil }
            let previousDeadline = reader.i64(), previousDuration = reader.i64(), previousAnchor = reader.i64()
            let firstObservedAt = reader.i64(), lastObservedAt = reader.i64()
            let lastTenths = reader.u16(), previousGap = reader.u32()
            let previousStartRaw = reader.u8(), endedByRaw = reader.u8(), previousQuantum = reader.u8(), flags = reader.u8()
            let checkpointCount = Int(reader.u8())
            guard let previousStart = HistoryCycleStart(rawValue: previousStartRaw),
                  let endedBy = HistoryCycleStart(rawValue: endedByRaw),
                  previousQuantum > 0,
                  previousDeadline == noDate || HistoryLimits.validTimes.contains(previousDeadline),
                  HistoryLimits.validDurations.contains(previousDuration),
                  HistoryLimits.validBinAnchors.contains(previousAnchor),
                  HistoryLimits.validTimes.contains(firstObservedAt),
                  HistoryLimits.validTimes.contains(lastObservedAt),
                  checkpointCount <= HistoryLimits.checkpointCount,
                  reader.has(checkpointCount * 2)
            else { return nil }
            guard let checkpoints = reader.records(UInt16.self, count: checkpointCount, wireStride: 2) else { return nil }
            previous = HistoryCycleSummary(
                deadline: previousDeadline == noDate ? nil : previousDeadline,
                duration: previousDuration, start: previousStart, endedBy: endedBy,
                firstObservedAt: firstObservedAt, lastObservedAt: lastObservedAt, lastTenths: lastTenths,
                quantumTenths: previousQuantum, sawExhaustion: flags & 1 != 0, nonMonotone: flags & 2 != 0,
                maxGapSeconds: previousGap, anchor: previousAnchor, checkpoints: checkpoints
            )
        } else if hasPrevious != 0 {
            return nil
        }
        return HistorySeries(
            owner: HistoryOwner(raw: strings[ownerIndex]),
            windowID: strings[windowIndex],
            cycle: HistoryCycle(
                deadline: deadline == noDate ? nil : deadline, duration: duration, firstObserved: firstObserved,
                start: start, behavior: behavior, precision: precision, quantumTenths: quantum,
                nonMonotone: cycleFlags & 1 != 0, sawExhaustion: cycleFlags & 2 != 0, maxGapSeconds: maxGap,
                binAnchor: binAnchor == noDate ? nil : binAnchor
            ),
            tail: tail,
            bins: bins,
            previous: previous
        )
    }
}

/// One encoded plateau, in the file's layout: first u32 · span u32 · tenths u16 · polls u8 ·
/// flags u8 (12 bytes, no padding). R8: `UsageHistoryCodecLayoutTests` asserts its size,
/// stride and every field offset against `wireOffsets`, and `records` refuses a stride that
/// differs from the wire's.
struct PlateauRecord {
    static var wireOffsets: [PartialKeyPath<PlateauRecord>: Int] {
        [\.first: 0, \.span: 4, \.tenths: 8, \.polls: 10, \.flags: 11]
    }

    var first: UInt32
    var span: UInt32
    var tenths: UInt16
    var polls: UInt8
    var flags: UInt8
}

/// One encoded bin, byte by byte (7 bytes: max u16 · min u16 · polls u16 · flags u8, LE).
struct BinRecord {
    static var wireOffsets: [PartialKeyPath<BinRecord>: Int] { [
        \.max0: 0, \.max1: 1, \.min0: 2, \.min1: 3, \.polls0: 4, \.polls1: 5, \.flags: 6,
    ] }

    var max0: UInt8, max1: UInt8, min0: UInt8, min1: UInt8, polls0: UInt8, polls1: UInt8, flags: UInt8
}

private struct ByteWriter {
    var data = Data()

    init(capacity: Int) { data.reserveCapacity(capacity) }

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

/// Callers check `has(_:)` for a whole fixed-width block, then read it without per-field
/// checks (M8: the worst case decodes inside 50 ms even in a debug build).
struct ByteReader {
    let buffer: UnsafeRawBufferPointer
    var offset = 0

    var isAtEnd: Bool { offset == buffer.count }

    func has(_ count: Int) -> Bool { count >= 0 && buffer.count - offset >= count }

    mutating func uncheckedBytesEqual(_ expected: [UInt8]) -> Bool {
        defer { offset += expected.count }
        return expected.indices.allSatisfy { buffer[offset + $0] == expected[$0] }
    }

    mutating func string(_ count: Int) -> String {
        defer { offset += count }
        return String(decoding: UnsafeRawBufferPointer(rebasing: buffer[offset..<(offset + count)]), as: UTF8.self)
    }

    /// Copies `count` fixed-width records straight out of the buffer (bounds already checked
    /// by `has(_:)`). Only for types whose memory layout is the file's little-endian layout.
    /// R8 (fix round 3): only when `T`'s size and stride equal the wire record's exactly;
    /// otherwise nil, and the decode is refused rather than misread.
    mutating func records<T>(_ type: T.Type, count: Int, wireStride: Int) -> [T]? {
        guard MemoryLayout<T>.size == wireStride, MemoryLayout<T>.stride == wireStride else { return nil }
        let bytes = count * MemoryLayout<T>.stride
        defer { offset += bytes }
        return [T](unsafeUninitializedCapacity: count) { destination, initialized in
            if bytes > 0, let source = buffer.baseAddress {
                UnsafeMutableRawPointer(destination.baseAddress!).copyMemory(from: source + offset, byteCount: bytes)
            }
            initialized = count
        }
    }

    mutating func u8() -> UInt8 { load() }
    mutating func u16() -> UInt16 { UInt16(littleEndian: load()) }
    mutating func u32() -> UInt32 { UInt32(littleEndian: load()) }
    mutating func u64() -> UInt64 { UInt64(littleEndian: load()) }
    mutating func i64() -> Int64 { Int64(littleEndian: load()) }

    @inline(__always)
    private mutating func load<T: FixedWidthInteger>() -> T {
        defer { offset += MemoryLayout<T>.size }
        return buffer.loadUnaligned(fromByteOffset: offset, as: T.self)
    }
}
