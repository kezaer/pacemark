/// Inclusive limits on each side of pace, in whole percentage points.
public struct PaceTolerance: Sendable, Equatable, Codable {
    public struct Limits: Sendable, Equatable, Codable {
        public static let greenRange = 1...30
        public static let yellowRange = 2...50
        public static let `default` = Self(greenLimit: 10, yellowLimit: 20)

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

/// The saved choices. Linking uses the below-pace choices on both sides while retaining the above-pace choices.
public struct PaceSettings: Sendable, Equatable, Codable {
    public var sameOnBothSides = true
    public var tolerance: PaceTolerance = .default
    public var colors: PaceColors = .default

    public init() {}

    public var effectiveTolerance: PaceTolerance {
        sameOnBothSides ? PaceTolerance(mirroring: tolerance.below) : tolerance
    }

    public var effectiveColors: PaceColors {
        sameOnBothSides ? colors.mirroringBelow() : colors
    }

    public mutating func setLimits(_ limits: PaceTolerance.Limits, for direction: MenuBarPace.Direction?) {
        let editsBoth = direction == nil && tolerance.below == tolerance.above
        if direction != .slow { tolerance.below = limits }
        if direction == .slow || editsBoth { tolerance.above = limits }
    }

    public mutating func setSwatch(_ swatch: PaceColors.Swatch?, for band: PaceColors.Band) {
        if sameOnBothSides {
            switch band {
            case .below where colors[.above] == colors[.below]: colors[.above] = swatch
            case .farBelow where colors[.farAbove] == colors[.farBelow]: colors[.farAbove] = swatch
            default: break
            }
        }
        colors[band] = swatch
    }

    public mutating func resetTolerance() {
        tolerance = .default
        sameOnBothSides = true
    }

    public mutating func resetColors() {
        colors = .default
        sameOnBothSides = true
    }
}
