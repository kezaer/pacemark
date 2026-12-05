/// Inclusive limits on each side of pace, in whole percentage points.
public struct PaceTolerance: Sendable, Equatable, Codable {
    public struct Limits: Sendable, Equatable, Codable {
        public static let greenRange = 1...30
        public static let yellowRange = 2...50
        public static let `default` = Self(greenLimit: 7, yellowLimit: 15)

        public let greenLimit: Int
        public let yellowLimit: Int

        public init(greenLimit: Int, yellowLimit: Int) {
            self.greenLimit = Self.greenRange.clamped(greenLimit)
            self.yellowLimit = Self.yellowRange.clamped(max(self.greenLimit, yellowLimit))
        }

        public func settingGreenLimit(_ limit: Int) -> Self {
            Self(greenLimit: limit, yellowLimit: yellowLimit)
        }

        public func settingYellowLimit(_ limit: Int) -> Self {
            let yellow = Self.yellowRange.clamped(limit)
            return Self(greenLimit: min(greenLimit, yellow), yellowLimit: yellow)
        }

        /// Former releases kept at least one point between the two limits.
        static func legacy(greenLimit: Int, yellowLimit: Int) -> Self {
            Self(greenLimit: greenLimit, yellowLimit: max(Self.greenRange.clamped(greenLimit) + 1, yellowLimit))
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(greenLimit: try values.decode(Int.self, forKey: .greenLimit),
                      yellowLimit: try values.decode(Int.self, forKey: .yellowLimit))
        }
    }

    public static let `default` = Self(below: .default, above: .default)

    public var below: Limits
    public var above: Limits

    public init(below: Limits, above: Limits) {
        self.below = below
        self.above = above
    }

    public init(greenLimit: Int, yellowLimit: Int) {
        self.init(mirroring: Limits(greenLimit: greenLimit, yellowLimit: yellowLimit))
    }

    init(mirroring limits: Limits) {
        self.init(below: limits, above: limits)
    }

    public func limits(for direction: MenuBarPace.Direction) -> Limits {
        direction == .fast ? below : above
    }

    func tier(for deviationTenths: Int, recoveryMargin: Int = 0) -> MenuBarPace.Tier {
        let direction: MenuBarPace.Direction = deviationTenths < 0 ? .fast : .slow
        let limits = limits(for: direction)
        return switch deviationTenths.magnitude {
        case ...UInt(limits.greenLimit * 10 - recoveryMargin): .onPace
        case ...UInt(limits.yellowLimit * 10 - recoveryMargin): .offPace(direction)
        default: .farOffPace(direction)
        }
    }
}

private extension ClosedRange where Bound == Int {
    func clamped(_ value: Int) -> Int { Swift.min(upperBound, Swift.max(lowerBound, value)) }
}

/// The active choices for both sides and a snapshot of the independent above-pace choices while linked.
public struct PaceSettings: Sendable, Equatable, Codable {
    public private(set) var linked: Bool
    public private(set) var tolerance: PaceTolerance
    public private(set) var colors: PaceColors
    private var savedAboveLimits: PaceTolerance.Limits?
    private var savedAboveColors: PaceColors?

    public init(linked: Bool = true, tolerance: PaceTolerance = .default, colors: PaceColors = .default) {
        self.linked = linked
        self.tolerance = linked ? PaceTolerance(mirroring: tolerance.below) : tolerance
        self.colors = linked ? colors.mirroringBelow() : colors
    }

    public var canResetTolerance: Bool {
        !linked || tolerance != .default || (savedAboveLimits ?? .default) != .default
    }

    public var canResetColors: Bool {
        !linked || colors != .default || (savedAboveColors ?? .default) != .default
    }

    public mutating func setLinked(_ linked: Bool) {
        guard self.linked != linked else { return }
        if linked {
            savedAboveLimits = tolerance.above
            var aboveColors = PaceColors()
            for band in PaceColors.Band.aboveBands { aboveColors.setChoice(colors.choice(for: band), for: band) }
            savedAboveColors = aboveColors
            tolerance.above = tolerance.below
            colors = colors.mirroringBelow()
        } else {
            tolerance.above = savedAboveLimits ?? tolerance.above
            if let savedAboveColors {
                for band in PaceColors.Band.aboveBands { colors.setChoice(savedAboveColors.choice(for: band), for: band) }
            }
            savedAboveLimits = nil
            savedAboveColors = nil
        }
        self.linked = linked
    }

    public mutating func setLimits(_ limits: PaceTolerance.Limits, for direction: MenuBarPace.Direction) {
        if linked || direction == .fast { tolerance.below = limits }
        if linked || direction == .slow { tolerance.above = limits }
    }

    public mutating func setSwatch(_ swatch: PaceColors.Swatch?, for band: PaceColors.Band) {
        setColorChoice(swatch.map(PaceColors.Choice.custom), for: band)
    }

    public mutating func setColorChoice(_ choice: PaceColors.Choice?, for band: PaceColors.Band) {
        colors.setChoice(choice, for: band)
        if linked { colors.setChoice(choice, for: band.mirrored) }
    }

    public mutating func resetTolerance() {
        setLinked(true)
        tolerance = .default
        savedAboveLimits = nil
    }

    public mutating func resetColors() {
        setLinked(true)
        colors = .default
        savedAboveColors = nil
    }

    private enum LegacyLinkKey: String, CodingKey {
        case sameOnBothSides
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let tolerance = try values.decode(PaceTolerance.self, forKey: .tolerance)
        let colors = try values.decode(PaceColors.self, forKey: .colors)
        if let linked = try values.decodeIfPresent(Bool.self, forKey: .linked) {
            self.init(linked: linked, tolerance: tolerance, colors: colors)
            if linked {
                savedAboveLimits = try values.decodeIfPresent(PaceTolerance.Limits.self, forKey: .savedAboveLimits)
                savedAboveColors = try values.decodeIfPresent(PaceColors.self, forKey: .savedAboveColors)
                // Old linked records saved the independent warning colors while On pace was shared.
                if savedAboveColors != nil {
                    let storedColors = try values.decode([String: String].self, forKey: .colors)
                    if let shared = PaceColors.legacyOnPace(in: storedColors) {
                        savedAboveColors?[.onPaceAbove] = shared
                    }
                }
            }
        } else {
            let legacy = try decoder.container(keyedBy: LegacyLinkKey.self)
            let wasLinked = try legacy.decode(Bool.self, forKey: .sameOnBothSides)
            self.init(linked: false, tolerance: tolerance, colors: colors)
            setLinked(wasLinked)
        }
    }
}
