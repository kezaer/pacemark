import Foundation

public enum LoadingMotionConstants {
    public static let sloshFrameCount = 10
    public static let sloshFrameInterval: TimeInterval = 0.1
    public static let sloshCycle: TimeInterval = 1
    public static let dripCycle: TimeInterval = 1.8
    public static let dripFall: TimeInterval = 0.45
    public static let dripRipple: TimeInterval = 0.6
    public static let endHoldDuration: TimeInterval = 0.5
    public static let drainDuration: TimeInterval = 1.1
    /// Matches `VesselGlyph.staticFill`; automatic mode and placeholders carry no value.
    public static let decorativeLevel = 0.46
}

public enum LoadingMotionClock {
    /// KTD6: independent views share a stepped wall-clock phase, with no tick counter.
    public static func sloshPhase(at date: Date) -> Int {
        let tick = floor(date.timeIntervalSince1970 * Double(LoadingMotionConstants.sloshFrameCount))
        let count = Double(LoadingMotionConstants.sloshFrameCount)
        return Int((tick.truncatingRemainder(dividingBy: count) + count).truncatingRemainder(dividingBy: count))
    }

    public static func isSloshing(active: Bool, endedAt: Date?, now: Date, reduceMotion: Bool = false) -> Bool {
        guard !reduceMotion else { return false }
        if active { return true }
        guard let endedAt, !(endedAt > now) else { return false }
        let cycle = LoadingMotionConstants.sloshCycle
        let wrap = (floor(endedAt.timeIntervalSince1970 / cycle) + 1) * cycle
        return now.timeIntervalSince1970 < wrap
    }
}

public enum LoadingMotion: Sendable, Equatable {
    case still
    case slosh
    case drip
}
