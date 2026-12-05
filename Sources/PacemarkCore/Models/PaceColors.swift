import Foundation

/// Pace colors can follow the current appearance or use a fixed sRGB swatch.
public struct PaceColors: Equatable, Sendable, Codable {
    public enum Band: String, CaseIterable, Sendable {
        case farBelow, below, onPaceBelow, onPaceAbove, above, farAbove

        /// A healthy reading without pace uses the same swatch as a reading with no deviation.
        /// Low and critical readings keep the fixed remaining-quota colors.
        public static func fallback(for severity: UsageSeverity) -> Self? {
            severity == .healthy ? .onPaceBelow : nil
        }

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

    public enum Choice: Equatable, Sendable {
        case neutral
        case custom(Swatch)

        fileprivate init?(storedValue: String) {
            if storedValue == "neutral" {
                self = .neutral
            } else if let swatch = Swatch(hex: storedValue) {
                self = .custom(swatch)
            } else {
                return nil
            }
        }

        var storedValue: String {
            switch self {
            case .neutral: "neutral"
            case .custom(let swatch): swatch.hex
            }
        }
    }

    private var overrides: [Band: Choice] = [:]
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
        let legacy = Self.legacyOnPace(in: swatches).map(Choice.custom)
        for band in Band.allCases {
            let decoded = swatches[band.rawValue].flatMap(Choice.init(storedValue:))
            setChoice(decoded ?? (band.severity == .healthy ? legacy : nil), for: band)
        }
    }

    static func legacyOnPace(in swatches: [String: String]) -> Swatch? {
        swatches["onPace"].flatMap(Swatch.init(hex:))
    }

    public func encode(to encoder: Encoder) throws {
        let swatches = Band.allCases.compactMap { band in
            choice(for: band).map { (band.rawValue, $0.storedValue) }
        }
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: swatches))
    }

    func mirroringBelow() -> Self {
        var colors = self
        for band in Band.aboveBands { colors.setChoice(choice(for: band.mirrored), for: band) }
        return colors
    }

    public subscript(band: Band) -> Swatch? {
        get {
            if case .custom(let swatch) = choice(for: band) { return swatch }
            return nil
        }
        set { setChoice(newValue.map(Choice.custom), for: band) }
    }

    public func choice(for band: Band) -> Choice? {
        overrides[band] ?? defaultChoice(for: band)
    }

    mutating func setChoice(_ choice: Choice?, for band: Band) {
        overrides[band] = choice == defaultChoice(for: band) ? nil : choice
    }

    private func defaultChoice(for band: Band) -> Choice? {
        band.severity == .healthy ? .neutral : nil
    }

    public func fill(for band: Band, dark: Bool, increasedContrast: Bool) -> PacemarkRGBColor {
        switch choice(for: band) {
        case .custom(let swatch):
            return swatch.rgb
        case .neutral:
            // Opaque label-like ink stays separate from the translucent meter track.
            let white = switch (dark, increasedContrast) {
            case (false, false): 38.0 / 255
            case (false, true): 17.0 / 255
            case (true, false): 245.0 / 255
            case (true, true): 1.0
            }
            return PacemarkRGBColor(red: white, green: white, blue: white)
        case nil:
            return PacemarkSeverityColorValues.fill(
                for: band.severity, dark: dark, increasedContrast: increasedContrast
            )
        }
    }
}
