#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct PaceToleranceSettingsTile: View {
    @Binding var settings: PaceSettings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let scale = Double(PaceTolerance.Limits.greenRange.lowerBound)...Double(PaceTolerance.Limits.yellowRange.upperBound)

    private var rowAnimation: Animation? {
        PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion)
    }

    var body: some View {
        SettingsLedgerTile("Pace tolerance") {
            SettingsLedgerSwitch(title: "Same on both sides", isOn: Binding(
                get: { settings.linked }, set: { settings.setLinked($0) }
            ))
                .accessibilityIdentifier("general.samePaceOnBothSides")
            if settings.linked {
                sliders()
            } else {
                sideGroup("Below pace", direction: .fast)
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
                sideGroup("Above pace", direction: .slow)
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
            PaceToleranceExample(settings: $settings)
            if settings.linked {
                PDSSectionHeader("Colors")
                colorRow("On pace", band: .onPaceBelow, id: "onPace")
                colorRow("Off pace", band: .below, id: "offPace")
                colorRow("Far off pace", band: .farBelow, id: "farOffPace")
            }
            Button("Reset Colors") { settings.resetColors() }
                .buttonStyle(SetupChipButtonStyle(size: .small))
                .disabled(!settings.canResetColors)
                .accessibilityIdentifier("general.restorePaceColors")
                .pdsOpticalBox()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .animation(rowAnimation, value: settings.linked)
    }

    private func sideGroup(_ title: String, direction: MenuBarPace.Direction) -> some View {
        let isBelow = direction == .fast
        return VStack(alignment: .leading, spacing: .zero) {
            PDSSectionHeader(title)
            sliders(direction: direction, side: title)
            PDSRow {
                Text("Colors").font(PDS.Typography.body)
            } trailing: {
                HStack(spacing: PDS.Space.m) {
                    sideColor("On pace", band: isBelow ? .onPaceBelow : .onPaceAbove, side: title)
                    sideColor("Off pace", band: isBelow ? .below : .above, side: title)
                    sideColor("Far off pace", band: isBelow ? .farBelow : .farAbove, side: title)
                }
                .frame(minHeight: PDS.Metrics.control)
                .pdsColumnGuide("pds.form.control")
            }
        }
    }

    @ViewBuilder
    private func sliders(direction: MenuBarPace.Direction? = nil, side: String? = nil) -> some View {
        let limits = Binding(get: { settings.tolerance.limits(for: direction ?? .fast) },
                             set: { settings.setLimits($0, for: direction ?? .fast) })
        let idSuffix = direction == .fast ? ".below" : direction == .slow ? ".above" : ""
        limitRow("On pace within", id: "general.paceGreenLimit\(idSuffix)", side: side,
                 range: PaceTolerance.Limits.greenRange,
                 points: Binding(get: { limits.wrappedValue.greenLimit },
                                 set: { limits.wrappedValue = limits.wrappedValue.settingGreenLimit($0) }))
        limitRow("Warn up to", id: "general.paceYellowLimit\(idSuffix)", side: side,
                 range: PaceTolerance.Limits.yellowRange,
                 points: Binding(get: { limits.wrappedValue.yellowLimit },
                                 set: { limits.wrappedValue = limits.wrappedValue.settingYellowLimit($0) }),
                 help: side == nil ? "Far off pace beyond \(limits.wrappedValue.yellowLimit) points." : nil)
    }

    private func colorRow(_ title: String, band: PaceColors.Band, id: String? = nil) -> some View {
        SettingsLedgerControlRow(title: title) {
            colorWell("\(title) color", band: band, id: id)
                .pdsColumnGuide("pds.form.control")
        }
    }

    private func sideColor(_ title: String, band: PaceColors.Band, side: String) -> some View {
        HStack(spacing: PDS.Space.xs) {
            Text(title).font(PDS.Typography.body).accessibilityHidden(true)
            colorWell("\(side), \(title.lowercased()) color", band: band)
        }
    }

    private enum ColorOption: Hashable {
        case neutral, standard, custom

        init(_ choice: PaceColors.Choice?) {
            switch choice {
            case .neutral: self = .neutral
            case .custom: self = .custom
            case nil: self = .standard
            }
        }
    }

    private func colorWell(_ label: String, band: PaceColors.Band, id: String? = nil) -> some View {
        let option = ColorOption(settings.colors.choice(for: band))
        let spokenChoice = switch option {
        case .neutral: "Neutral"
        case .standard: "Standard"
        case .custom: "Custom"
        }
        let usesNeutralByDefault = PaceColors.default.choice(for: band) == .neutral
        let identifier = "general.paceColor.\(id ?? band.rawValue)"
        let pickedOption = Binding {
            ColorOption(settings.colors.choice(for: band))
        } set: { option in
            switch option {
            case .neutral: settings.setColorChoice(.neutral, for: band)
            case .standard: settings.setColorChoice(nil, for: band)
            case .custom: break // Edit the custom swatch through the adjacent color well.
            }
        }
        return HStack(spacing: PDS.Space.xs) {
            ColorPicker(label, selection: selection(for: band), supportsOpacity: false)
                .labelsHidden()
                .accessibilityIdentifier(identifier)
            Menu {
                Picker(label, selection: pickedOption) {
                    Text("Neutral (matches menu bar)").tag(ColorOption.neutral)
                    if !usesNeutralByDefault { Text("Standard").tag(ColorOption.standard) }
                    if option == .custom { Text("Custom").tag(ColorOption.custom) }
                }
                .pdsCellMenu()
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Image(systemName: "chevron.down")
                    .frame(minHeight: PDS.Metrics.control)
            }
            .pdsCellMenu()
            .accessibilityLabel("\(label) options")
            .accessibilityValue(spokenChoice)
            .accessibilityIdentifier("\(identifier).options")
        }
    }

    private func selection(for band: PaceColors.Band) -> Binding<Color> {
        Binding {
            let fill = settings.colors.fill(for: band, dark: scheme == .dark, increasedContrast: contrast == .increased)
            return Color(nsColor: fill.menuBarColor)
        } set: { selection in
            guard let rgb = NSColor(selection).usingColorSpace(.sRGB),
                  let swatch = PaceColors.Swatch(rgb: .init(red: rgb.redComponent, green: rgb.greenComponent,
                                                           blue: rgb.blueComponent)) else { return }
            settings.setSwatch(swatch, for: band)
        }
    }

    private func limitRow(
        _ title: String, id: String, side: String?, range: ClosedRange<Int>, points: Binding<Int>, help: String? = nil
    ) -> some View {
        let value = points.wrappedValue
        let spokenValue = value == 1 ? "1 point" : "\(value) points"
        return PDSRow {
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                Text(title).font(PDS.Typography.body)
                if let help { PDSHelpText(help) }
            }
            .fixedSize(horizontal: false, vertical: true)
        } trailing: {
            HStack(spacing: PDS.Space.s) {
                slider(side.map { "\($0), \(title.lowercased())" } ?? title, range: range, points: points)
                    .labelsHidden()
                    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                        points.wrappedValue += press.key == .rightArrow ? 1 : -1
                        return .handled
                    }
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: points.wrappedValue += 1
                        case .decrement: points.wrappedValue -= 1
                        @unknown default: break
                        }
                    }
                    .accessibilityValue(spokenValue)
                    .accessibilityIdentifier(id)
                    // Keep both tracks aligned and leave space for row labels at the minimum pane width.
                    .frame(width: PDS.Metrics.sliderTrackWidth)
                Text("\(PaceTolerance.Limits.yellowRange.upperBound) points")
                    .hidden()
                    .fixedSize()
                    .overlay(alignment: .trailing) { Text(spokenValue).fixedSize() }
                    .font(PDS.Typography.body.monospacedDigit())
                    .accessibilityHidden(true)
            }
            .pdsOpticalBox()
            .frame(minHeight: PDS.Metrics.control)
            .pdsColumnGuide("pds.form.control")
        }
    }

    @ViewBuilder
    private func slider(_ title: String, range: ClosedRange<Int>, points: Binding<Int>) -> some View {
        let value = Binding(
            get: { Double(points.wrappedValue) },
            set: { points.wrappedValue = Int($0.rounded()) }
        )
        if #available(macOS 26, *) {
            Slider(value: value, in: scale,
                   enabledBounds: Double(range.lowerBound)...Double(range.upperBound)) {
                Text(title)
            } ticks: {
                SliderTick(10)
                SliderTick(20)
                SliderTick(30)
                SliderTick(40)
                SliderTick(50)
            }
        } else {
            // Sequoia's stepped slider would mark every point. The binding still rounds each edit.
            Slider(value: value, in: scale) { Text(title) }
        }
    }
}

private struct PaceToleranceExample: View {
    @Binding var settings: PaceSettings

    var body: some View {
        let tolerance = settings.tolerance
        let greenStart = 50 - tolerance.below.greenLimit
        let greenEnd = 50 + tolerance.above.greenLimit
        VStack(alignment: .leading, spacing: PDS.Space.xs) {
            PaceToleranceDiagram(tolerance: tolerance, paceColors: settings.colors)
            HStack(spacing: PDS.Space.s) {
                PDSHelpText("Halfway through a cycle, \(greenStart)–\(greenEnd)% left is on pace.")
                Spacer(minLength: .zero)
                Button("Reset to Default") { settings.resetTolerance() }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .disabled(!settings.canResetTolerance)
                    .accessibilityIdentifier("general.resetPaceTolerance")
            }
        }
    }
}

struct PaceToleranceDiagram: View {
    let tolerance: PaceTolerance
    let paceColors: PaceColors
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private static let labelHeight = PDS.Space.l
    private static let leaderHeight = PDS.Space.s
    private static let barHeight = PDS.Space.s
    private static let height = 2 * (labelHeight + leaderHeight) + barHeight

    struct Edge {
        let percent: Int
        let isAbove: Bool

        func seamX(width: CGFloat) -> CGFloat { width * CGFloat(percent) / 100 }

        func labelCenter(width: CGFloat, textWidth: CGFloat) -> CGFloat {
            let halfLabel = textWidth / 2
            let midpointClearance = PDS.Space.xs / 2
            let left = percent < 50 ? 0 : width / 2 + midpointClearance
            let right = percent < 50 ? width / 2 - midpointClearance : width
            return min(right - halfLabel, max(left + halfLabel, seamX(width: width)))
        }
    }

    var edges: [Edge] {
        [
            Edge(percent: 50 - tolerance.below.yellowLimit, isAbove: false),
            Edge(percent: 50 - tolerance.below.greenLimit, isAbove: true),
            Edge(percent: 50 + tolerance.above.greenLimit, isAbove: true),
            Edge(percent: 50 + tolerance.above.yellowLimit, isAbove: false),
        ]
    }

    var body: some View {
        Canvas { context, size in
            let bar = CGRect(x: 0, y: Self.labelHeight + Self.leaderHeight, width: size.width, height: Self.barHeight)
            let limits = edges.map { $0.seamX(width: bar.width) }
            let seams = [bar.minX, limits[0], limits[1], bar.midX, limits[2], limits[3], bar.maxX]
            let clearance = PDS.Metrics.dividerSlot
            let tick = CGRect(x: bar.midX - clearance, y: bar.minY - clearance,
                              width: 2 * clearance, height: bar.height + 2 * clearance)
            // Clear each side of the mark back to the card so it reads across any pair of swatches.
            var bandShape = Path(roundedRect: bar, cornerRadius: bar.height / 2)
            bandShape.addRect(bar.intersection(tick.insetBy(dx: -clearance, dy: 0)))
            var bands = context
            bands.clip(to: bandShape, style: FillStyle(eoFill: true))
            for (index, tier) in PaceColors.Band.allCases.enumerated() {
                let rect = CGRect(x: seams[index], y: bar.minY, width: seams[index + 1] - seams[index], height: bar.height)
                let color = paceColors.fill(for: tier, dark: scheme == .dark, increasedContrast: contrast == .increased)
                bands.fill(Path(rect), with: .color(Color(nsColor: color.menuBarColor)))
            }

            context.fill(Path(tick), with: .color(PDS.Ink.ink))

            for edge in edges {
                let label = context.resolve(Text("\(edge.percent)%")
                    .font(PDS.Typography.numberSmall).foregroundStyle(PDS.Ink.inkSecondary))
                let labelWidth = label.measure(in: size).width
                guard labelWidth + PDS.Space.xs / 2 <= bar.width / 2 else { continue }
                let labelX = edge.labelCenter(width: bar.width, textWidth: labelWidth)
                let labelY = edge.isAbove ? Self.labelHeight : size.height - Self.labelHeight
                let seamX = edge.seamX(width: bar.width)
                let sideY = edge.isAbove ? bar.minY : bar.maxY
                // At a rounded end the exact seam touches the capsule at its vertical midpoint.
                let seamY = seamX == bar.minX || seamX == bar.maxX ? bar.midY : sideY
                var leader = Path()
                leader.move(to: CGPoint(x: seamX, y: seamY))
                leader.addLine(to: CGPoint(x: labelX, y: labelY))
                context.stroke(leader, with: .color(PDS.Ink.inkTertiary), lineWidth: clearance / 2)
                context.draw(label, at: CGPoint(x: labelX, y: labelY), anchor: edge.isAbove ? .bottom : .top)
            }
        }
        .frame(height: Self.height)
        .accessibilityHidden(true)
    }
}
