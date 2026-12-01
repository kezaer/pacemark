import Foundation

/// An unset swatch follows the built-in palette for the current appearance and contrast.
public struct PaceColors: Equatable, Sendable {
    public enum Band: String, CaseIterable, Sendable {
        case onPace, offPace, farOffPace

        public var title: String {
            switch self {
            case .onPace: "On Pace"
            case .offPace: "Off Pace"
            case .farOffPace: "Far Off Pace"
            }
        }

        var severity: UsageSeverity {
            switch self {
            case .onPace: .healthy
            case .offPace: .low
            case .farOffPace: .critical
            }
        }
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
