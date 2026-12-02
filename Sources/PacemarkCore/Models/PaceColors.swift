import Foundation

/// An unset swatch follows the built-in palette for the current appearance and contrast.
public struct PaceColors: Equatable, Sendable, Codable {
    public enum Band: String, CaseIterable, Sendable {
        case farBelow, below, onPaceBelow, onPaceAbove, above, farAbove

        var severity: UsageSeverity {
            switch self {
            case .onPaceBelow, .onPaceAbove: .healthy
            case .below, .above: .low
            case .farBelow, .farAbove: .critical
            }
        }

        var mirrored: Self {
            switch self {
            case .farBelow: .farAbove
            case .below: .above
            case .onPaceBelow: .onPaceAbove
            case .onPaceAbove: .onPaceBelow
            case .above: .below
            case .farAbove: .farBelow
            }
        }

        static let aboveBands: [Self] = [.onPaceAbove, .above, .farAbove]
    }

    /// An opaque, 8-bit sRGB selection, persisted as #RRGGBB.
    public struct Swatch: Equatable, Sendable {
        private let value: UInt32

        public init?(hex: String) {
            let digits = hex.dropFirst()
            guard hex.first == "#", digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  let value = UInt32(digits, radix: 16) else { return nil }
            self.value = value
        }

        public init?(rgb: PacemarkRGBColor) {
            let components = [rgb.red, rgb.green, rgb.blue]
            guard components.allSatisfy(\.isFinite) else { return nil }
            let bytes = components.map { UInt32((min(1, max(0, $0)) * 255).rounded()) }
            value = (bytes[0] << 16) | (bytes[1] << 8) | bytes[2]
        }

        public var hex: String { String(format: "#%06X", value) }

        public var rgb: PacemarkRGBColor {
            PacemarkRGBColor(red: Double(value >> 16) / 255,
                             green: Double((value >> 8) & 0xFF) / 255,
                             blue: Double(value & 0xFF) / 255)
        }

        public func isLegibleText(dark: Bool) -> Bool {
            func linear(_ component: Double) -> Double {
                component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
            }
            let color = rgb
            let luminance = 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
            // Allow a margin around the measured Ledger and menu-bar fixture backgrounds.
            let backdrop = linear(dark ? 60.0 / 255 : 225.0 / 255)
            let contrast = dark ? (luminance + 0.05) / (backdrop + 0.05) : (backdrop + 0.05) / (luminance + 0.05)
            return contrast >= 4.5
        }
    }

    private var overrides: [Band: Swatch] = [:]
    public static let `default` = PaceColors()
    public init() {}

    init(legacySwatches: [String: String]) {
        self[.onPaceBelow] = Self.legacyOnPace(in: legacySwatches)
        self[.below] = legacySwatches["offPace"].flatMap(Swatch.init(hex:))
        self[.farBelow] = legacySwatches["farOffPace"].flatMap(Swatch.init(hex:))
        self = mirroringBelow()
    }

    public init(from decoder: Decoder) throws {
        let swatches = try decoder.singleValueContainer().decode([String: String].self)
        for band in Band.allCases {
            self[band] = swatches[band.rawValue].flatMap(Swatch.init(hex:))
        }
        let legacy = Self.legacyOnPace(in: swatches)
        self[.onPaceBelow] = self[.onPaceBelow] ?? legacy
        self[.onPaceAbove] = self[.onPaceAbove] ?? legacy
    }

    static func legacyOnPace(in swatches: [String: String]) -> Swatch? {
        swatches["onPace"].flatMap(Swatch.init(hex:))
    }

    public func encode(to encoder: Encoder) throws {
        let swatches = Band.allCases.compactMap { band in self[band].map { (band.rawValue, $0.hex) } }
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: swatches))
    }

    func mirroringBelow() -> Self {
        var colors = self
        for band in Band.aboveBands { colors[band] = self[band.mirrored] }
        return colors
    }

    public subscript(band: Band) -> Swatch? {
        get { overrides[band] }
        set { overrides[band] = newValue }
    }

    public func fill(for band: Band, dark: Bool, increasedContrast: Bool) -> PacemarkRGBColor {
        self[band]?.rgb ?? PacemarkSeverityColorValues.fill(
            for: band.severity, dark: dark, increasedContrast: increasedContrast
        )
    }
}
