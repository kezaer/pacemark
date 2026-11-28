/// Inclusive limits for the green and yellow pace bands, in whole percentage points.
public struct PaceTolerance: Sendable, Equatable {
    public static let greenRange = 1...30
    public static let yellowRange = 2...50
    public static let `default` = Self(greenLimit: 10, yellowLimit: 20)

    public let greenLimit: Int
    public let yellowLimit: Int

    public init(greenLimit: Int, yellowLimit: Int) {
        self.greenLimit = min(Self.greenRange.upperBound, max(Self.greenRange.lowerBound, greenLimit))
        self.yellowLimit = min(Self.yellowRange.upperBound, max(self.greenLimit + 1, yellowLimit))
    }

    public func settingGreenLimit(_ limit: Int) -> Self {
        Self(greenLimit: limit, yellowLimit: yellowLimit)
    }

    public func settingYellowLimit(_ limit: Int) -> Self {
        let yellow = min(Self.yellowRange.upperBound, max(Self.yellowRange.lowerBound, limit))
        return Self(greenLimit: min(greenLimit, yellow - 1), yellowLimit: yellow)
    }
}
