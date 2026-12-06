import AppKit
import PacemarkCore
import SwiftUI

struct MenuBarMeterTuning: Equatable {
    enum LabelWeight: String, CaseIterable {
        case regular, semibold, bold

        var fontWeight: NSFont.Weight {
            switch self {
            case .regular: .regular
            case .semibold: .semibold
            case .bold: .bold
            }
        }
    }

    enum IconSize: Int, CaseIterable {
        case base = 100, plus10 = 110, plus20 = 120, plus30 = 130, plus40 = 140, plus50 = 150, plus60 = 160

        var factor: CGFloat { CGFloat(rawValue) / 100 }

        var title: String {
            self == .base ? "Base" : "+\(rawValue - IconSize.base.rawValue)%"
        }
    }

    enum TextSize: String, CaseIterable {
        case small, medium, large, xl

        var title: String {
            switch self {
            case .small: "S"
            case .medium: "M"
            case .large: "L"
            case .xl: "XL"
            }
        }

        var capHeightRatio: CGFloat {
            switch self {
            case .small: 0.17
            case .medium: 0.20
            case .large: 0.23
            case .xl: 0.25
            }
        }
    }

    static let ringWidths: [Double] = [1, 1.25, 1.5, 2, 2.5]
    static let markScales: [Double] = [0.60, 0.70, 0.75, 0.80, 0.85]
    static let defaults = Self()

    var showNumber = false
    var labelWeight = LabelWeight.semibold
    var showPaceTick = true
    var ringLineWidth: Double = 1.25
    var markScale = 0.70
    var iconSize = IconSize.base
    var textSize = TextSize.medium
}

extension EnvironmentValues {
    @Entry var menuBarMeterStyle: MenuBarMeterStyle? = nil
}

struct MenuBarMeterControls: DynamicProperty {
    @Environment(\.menuBarMeterStyle) private var style

    @MainActor var tuning: MenuBarMeterTuning { style?.tuning ?? .defaults }

    @MainActor func saveChanges(from previous: MenuBarMeterTuning, to updated: MenuBarMeterTuning) {
        guard let style else {
            assertionFailure("Menu Bar settings require a style from the host")
            return
        }
        style.saveChanges(from: previous, to: updated)
    }
}

/// Settings and the status item share this value across their separate SwiftUI scenes.
/// The saved keys contain dots, which defaults observation interprets as key path separators.
@MainActor
@Observable
final class MenuBarMeterStyle {
    nonisolated private static let showNumberKey = "t3.menuBar.showNumber"
    nonisolated private static let labelWeightKey = "t3.menuBar.labelWeight"
    nonisolated private static let showPaceTickKey = "t3.menuBar.showPaceTick"
    nonisolated private static let ringLineWidthKey = "t3.menuBar.ringLineWidth"
    nonisolated private static let markScaleKey = "t3.menuBar.markScale"
    nonisolated private static let iconSizeKey = "t3.menuBar.iconSize"
    nonisolated private static let textSizeKey = "t3.menuBar.textSize"

    nonisolated static func seedMenuBarDemo(defaults: UserDefaults, showNumber: Bool = false) {
        defaults.set(showNumber, forKey: showNumberKey)
        defaults.set(MenuBarMeterTuning.LabelWeight.regular.rawValue, forKey: labelWeightKey)
        defaults.set(1.0, forKey: ringLineWidthKey)
        defaults.set(MenuBarMeterTuning.defaults.markScale, forKey: markScaleKey)
        defaults.set(MenuBarMeterTuning.defaults.iconSize.rawValue, forKey: iconSizeKey)
        defaults.set(MenuBarMeterTuning.TextSize.medium.rawValue, forKey: textSizeKey)
    }

    private let defaults: UserDefaults
    private(set) var tuning: MenuBarMeterTuning

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let initial = MenuBarMeterTuning.defaults
        let stroke = defaults.double(forKey: Self.ringLineWidthKey)
        let mark = defaults.double(forKey: Self.markScaleKey)
        tuning = MenuBarMeterTuning(
            showNumber: defaults.object(forKey: Self.showNumberKey) as? Bool ?? initial.showNumber,
            labelWeight: defaults.string(forKey: Self.labelWeightKey)
                .flatMap(MenuBarMeterTuning.LabelWeight.init(rawValue:)) ?? initial.labelWeight,
            showPaceTick: defaults.object(forKey: Self.showPaceTickKey) as? Bool ?? initial.showPaceTick,
            ringLineWidth: MenuBarMeterTuning.ringWidths.contains(stroke) ? stroke : initial.ringLineWidth,
            markScale: MenuBarMeterTuning.markScales.contains(mark) ? mark : initial.markScale,
            iconSize: MenuBarMeterTuning.IconSize(rawValue: defaults.integer(forKey: Self.iconSizeKey)) ?? initial.iconSize,
            textSize: defaults.string(forKey: Self.textSizeKey)
                .flatMap(MenuBarMeterTuning.TextSize.init(rawValue:)) ?? initial.textSize
        )
    }

    func saveChanges(from previous: MenuBarMeterTuning, to updated: MenuBarMeterTuning) {
        guard previous != updated else { return }
        if previous.showNumber != updated.showNumber { defaults.set(updated.showNumber, forKey: Self.showNumberKey) }
        if previous.labelWeight != updated.labelWeight { defaults.set(updated.labelWeight.rawValue, forKey: Self.labelWeightKey) }
        if previous.showPaceTick != updated.showPaceTick { defaults.set(updated.showPaceTick, forKey: Self.showPaceTickKey) }
        if previous.ringLineWidth != updated.ringLineWidth { defaults.set(updated.ringLineWidth, forKey: Self.ringLineWidthKey) }
        if previous.markScale != updated.markScale { defaults.set(updated.markScale, forKey: Self.markScaleKey) }
        if previous.iconSize != updated.iconSize { defaults.set(updated.iconSize.rawValue, forKey: Self.iconSizeKey) }
        if previous.textSize != updated.textSize { defaults.set(updated.textSize.rawValue, forKey: Self.textSizeKey) }
        tuning = updated
    }
}
