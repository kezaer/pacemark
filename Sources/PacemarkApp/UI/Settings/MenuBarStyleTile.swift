#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct MenuBarStyleTile: View {
    @Binding var tuning: MenuBarMeterTuning
    @Binding var showLabels: Bool
    @State private var heightLimit = MenuBarGaugeRenderer.statusItemHeight
    @State private var showAdvanced = false

    var body: some View {
        SettingsLedgerTile("Style") {
            let renderer = MenuBarGaugeRenderer(palette: MenuBarPalette(isDarkMenuBar: true), tuning: tuning, heightLimit: heightLimit)
            PDSSliderRow("Icon size", help: "Available sizes depend on the menu bar’s height.",
                         identifier: "menuBar.iconSize",
                         selection: Binding(get: { renderer.effectiveIconSize }, set: { tuning.iconSize = $0 }),
                         values: MenuBarMeterTuning.IconSize.allCases.filter(renderer.supports), displayedValue: \.title)
            toggle("Show percentage next to each icon", selection: $tuning.showNumber)
            PDSToggleRow(title: "Show labels", help: "Shows custom labels and uses account names when meters share a mark.",
                         isOn: $showLabels)
            if showLabels {
                segmented("Label size", selection: $tuning.textSize, options: MenuBarMeterTuning.TextSize.allCases, title: \.title)
            }
            toggle("Show pace tick", selection: $tuning.showPaceTick)
            DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                PDSSliderRow("Stroke width", identifier: "menuBar.strokeWidth",
                             selection: $tuning.ringLineWidth, values: MenuBarMeterTuning.ringWidths) {
                    $0.formatted(.number.precision(.fractionLength(0...2)))
                }
                if showLabels {
                    segmented("Label weight", selection: $tuning.labelWeight, options: MenuBarMeterTuning.LabelWeight.allCases,
                          title: { $0.rawValue.capitalized })
                }
                PDSSliderRow("Logo scale", identifier: "menuBar.logoScale",
                             selection: $tuning.markScale, values: MenuBarMeterTuning.markScales) {
                    $0.formatted(.percent)
                }
            }
            .font(PDS.Typography.body)
            .accessibilityIdentifier("menuBar.advanced")
            .padding(.vertical, PDS.Space.xs)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            heightLimit = MenuBarGaugeRenderer.statusItemHeight
        }
    }

    private func toggle(_ label: String, selection: Binding<Bool>) -> some View {
        PDSToggleRow(title: label, isOn: selection)
    }

    private func segmented<Value: Hashable>(
        _ label: String, selection: Binding<Value>, options: [Value], title: @escaping (Value) -> String
    ) -> some View {
        PDSPickerRow(label) {
            Picker(label, selection: selection) {
                ForEach(options, id: \.self) { value in Text(title(value)).tag(value) }
            }
            .pdsSegmented()
            .fixedSize()
        }
    }
}

struct MenuBarMeterGlyph: View {
    let meter: MenuBarMeter
    let tuning: MenuBarMeterTuning
    static let defaultSize: CGFloat = 21
    var size: CGFloat = Self.defaultSize
    var reservesMinimumLogoSize = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.paceColors) private var paceColors

    var body: some View {
        let palette = MenuBarPalette(isDarkMenuBar: scheme == .dark, increasedContrast: contrast == .increased,
                                     paceColors: paceColors)
        let renderer = MenuBarGaugeRenderer(palette: palette, tuning: glyphTuning, heightLimit: 26)
        let ring = self.ring
        Canvas { canvas, _ in
            canvas.withCGContext { context in
                context.translateBy(x: (size - ring.artworkWidth) / 2, y: (size + ring.height) / 2)
                context.scaleBy(x: 1, y: -1)
                renderer.drawExample(meter: meter, geometry: ring, context: context)
            }
        }
        .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    var ring: MenuBarRingLayout {
        MenuBarRingLayout(requestedDiameter: size - PDS.Space.xs, heightLimit: size,
                          ringWidth: tuning.ringLineWidth, showsTick: tuning.showPaceTick,
                          labelWidth: 0, labelHeight: 0, logoScale: tuning.markScale,
                          hasVisibleLabels: false, reservesMinimumLogoSize: reservesMinimumLogoSize)
    }

    private var glyphTuning: MenuBarMeterTuning {
        var result = tuning
        result.showNumber = false
        result.iconSize = .base
        return result
    }
}

/// Drawing and annotation coordinates are points in the same top-leading diagram.
@MainActor
struct MeterLegendLayout {
    let numberFont: NSFont
    let ring: MenuBarRingLayout
    let gauge: CGRect
    let number: CGRect
    let fill: Double
    let expected: Double
    let badgeSize = PDS.Space.l

    init(renderer: MenuBarGaugeRenderer, meter: MenuBarMeter) {
        let tuning = renderer.tuning
        fill = meter.fill ?? 0
        expected = meter.expectedFill ?? 0
        ring = MenuBarRingLayout(requestedDiameter: 2 * PDS.Metrics.row, heightLimit: 4 * PDS.Space.xl,
                                 ringWidth: tuning.ringLineWidth, showsTick: true, labelWidth: 0,
                                 labelHeight: 0, logoScale: tuning.markScale, hasVisibleLabels: false)
        gauge = CGRect(x: PDS.Space.s, y: 2 * badgeSize, width: ring.artworkWidth, height: ring.height)
        numberFont = renderer.badgeFont(size: ring.besideFontSize, weight: .semibold)
        let numberSize = (meter.summary.text as NSString).size(withAttributes: [.font: numberFont])
        number = CGRect(x: gauge.maxX + PDS.Space.s, y: gauge.maxY - ring.center - numberSize.height / 2,
                        width: numberSize.width, height: numberSize.height)
    }

    private func outerPoint(_ fraction: Double, overhang: Double = 0) -> CGPoint {
        let angle = ring.angle(at: fraction)
        let radius = ring.diameter / 2 + overhang
        return CGPoint(x: gauge.midX + radius * sin(angle), y: gauge.maxY - ring.center - radius * cos(angle))
    }

    var anchors: [CGPoint] {
        [outerPoint(fill / 2), outerPoint(expected, overhang: ring.tickOverhang),
         CGPoint(x: number.midX, y: number.minY)]
    }

    var badges: [CGRect] {
        [gauge.minX, anchors[1].x, number.midX].map { x in
            CGRect(x: x - badgeSize / 2, y: gauge.minY - 1.5 * badgeSize,
                   width: badgeSize, height: badgeSize)
        }
    }
}

struct MenuBarMeterLegend: View {
    static let staleDescription = "Couldn’t refresh.\nShowing the last reading."

    let tuning: MenuBarMeterTuning
    let date: Date
    let tolerance: PaceTolerance
    var linked = true

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.paceColors) private var paceColors
    private let legend = [
        "Arc: how much quota is left, colored by your pace.",
        "Tick: where you’d be if you used it evenly until the reset.",
        "Number: the same amount as a percentage (optional)."
    ]

    private func badge(_ number: Int) -> some View {
        Text(String(number)).font(PDS.Typography.smallControl)
            .frame(width: PDS.Space.l, height: PDS.Space.l)
            .background(.regularMaterial, in: Circle())
            .overlay {
                if scheme == .light { Circle().strokeBorder(PDS.Ink.cardStroke) }
            }
    }

    private var example: some View {
        var style = tuning
        style.showNumber = false
        style.showPaceTick = true
        let renderer = MenuBarGaugeRenderer(palette: .init(isDarkMenuBar: scheme == .dark,
                                                         increasedContrast: contrast == .increased, paceColors: paceColors),
                                           tuning: style)
        let pace = MenuBarPace(usedFraction: 0.45, duration: 100, reset: date.addingTimeInterval(55), now: date,
                               paceTolerance: tolerance)
        let meter = MenuBarMeter(summary: .init(text: "55%", providerID: .claude, detail: nil, isNeutral: false),
                                 fill: pace?.remaining, isLiveReading: true, pace: pace)
        let layout = MeterLegendLayout(renderer: renderer, meter: meter)
        return ZStack(alignment: .topLeading) {
            Canvas { canvas, _ in
                canvas.withCGContext { context in
                    context.saveGState()
                    context.translateBy(x: layout.gauge.minX, y: layout.gauge.maxY)
                    context.scaleBy(x: 1, y: -1)
                    renderer.drawExample(meter: meter, geometry: layout.ring, context: context)
                    context.restoreGState()
                }
                for (rect, anchor) in zip(layout.badges, layout.anchors) {
                    let dx = anchor.x - rect.midX, dy = anchor.y - rect.midY
                    let ratio = rect.width / (2 * hypot(dx, dy))
                    var leader = Path()
                    leader.move(to: CGPoint(x: rect.midX + dx * ratio, y: rect.midY + dy * ratio))
                    leader.addLine(to: anchor)
                    canvas.stroke(leader, with: .color(PDS.Ink.inkTertiary), lineWidth: 1)
                }
            }
            Text(meter.summary.text).font(Font(layout.numberFont))
                .frame(width: layout.number.width, alignment: .trailing)
                .position(x: layout.number.midX, y: layout.number.midY)
            ForEach(Array(layout.badges.enumerated()), id: \.offset) { index, rect in
                badge(index + 1).position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(width: layout.number.maxX, height: layout.gauge.maxY)
        .accessibilityHidden(true)
    }

    var body: some View {
        SettingsLedgerTile("Reading a meter") {
            HStack(alignment: .center, spacing: PDS.Space.l) {
                example
                VStack(alignment: .leading, spacing: PDS.Space.s) {
                    ForEach(legend.indices, id: \.self) { index in
                        HStack(alignment: .center, spacing: PDS.Space.s) {
                            badge(index + 1)
                            PDSHelpText(legend[index])
                        }
                    }
                }
            }
            paceSamples
            readingStates
        }
    }

    private struct Sample {
        let label: String
        let meaning: String
        let used: Double?
        var expectedRemaining = 0.5
        var live = true
    }

    private var paceSamples: some View {
        let fast = tolerance.below.greenLimit
        let slow = tolerance.above.greenLimit
        let fastPoints = fast == 1 ? "1 point" : "\(fast) points"
        let slowPoints = slow == 1 ? "1 point" : "\(slow) points"
        let onPace = fast == slow ? "Within \(fastPoints) of even use." : "Up to \(fastPoints) fast or \(slowPoints) slow."
        return HStack(alignment: linked ? .center : .top, spacing: PDS.Space.l) {
            if linked {
                sample(Sample(label: MenuBarPace.Tier.onPace.label, meaning: onPace, used: 0.50))
                    .frame(maxWidth: .infinity)
            }
            paceSamples(for: .fast)
            paceSamples(for: .slow)
        }
    }

    private func paceSamples(for direction: MenuBarPace.Direction) -> some View {
        let limits = tolerance.limits(for: direction)
        let green = limits.greenLimit
        let yellow = limits.yellowLimit
        let warningGap = Double(green + yellow) / 200
        let criticalGap = Double(yellow + 5) / 100
        // Keep a visible arc in both critical specimens by moving their ticks at wide tolerances.
        let criticalOffset = max(0, criticalGap - 0.4)
        let comparison = direction == .fast ? "faster" : "slower"
        let sign = direction == .fast ? 1.0 : -1.0
        return VStack(spacing: PDS.Space.m) {
            if !linked {
                let points = green == 1 ? "1 point" : "\(green) points"
                sample(Sample(label: MenuBarPace.Tier.onPace.label,
                              meaning: "Up to \(points) \(comparison) than even use.",
                              used: 0.5 + sign * Double(green) / 200), reservesDescriptionSpace: true)
            }
            if yellow > green {
                sample(Sample(label: MenuBarPace.Tier.offPace(direction).label,
                              meaning: "\(green)–\(yellow) points \(comparison) than even use.", used: 0.5 + sign * warningGap),
                       reservesDescriptionSpace: true)
            }
            sample(Sample(label: MenuBarPace.Tier.farOffPace(direction).label,
                          meaning: "Over \(yellow) points \(comparison) than even use.",
                          used: 0.5 + sign * min(0.4, criticalGap), expectedRemaining: 0.5 + sign * criticalOffset),
                   reservesDescriptionSpace: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var readingStates: some View {
        HStack(alignment: .top, spacing: PDS.Space.l) {
            sample(Sample(label: "Stale", meaning: Self.staleDescription, used: 0.35, live: false))
                .frame(maxWidth: .infinity)
            sample(Sample(label: "Waiting", meaning: "No reading yet.", used: nil, live: false))
                .frame(maxWidth: .infinity)
        }
    }

    private func sample(_ sample: Sample, reservesDescriptionSpace: Bool = false) -> some View {
        VStack(spacing: PDS.Space.xs) {
            glyph(sample, size: 36)
            Text(sample.label)
                .font(SettingsType.help.bold())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            PDSHelpText(sample.meaning)
                .lineLimit(2, reservesSpace: reservesDescriptionSpace)
        }
        .multilineTextAlignment(.center)
    }

    private func glyph(_ sample: Sample, size: CGFloat) -> some View {
        let duration: TimeInterval = 3600
        let pace = sample.used.flatMap {
            MenuBarPace(usedFraction: $0, duration: duration, reset: date.addingTimeInterval(duration * sample.expectedRemaining),
                        now: date, paceTolerance: tolerance)
        }
        let summary = MenuBarSummary(text: "", providerID: .claude, detail: nil, isNeutral: sample.used == nil)
        let meter = MenuBarMeter(summary: summary, fill: pace?.remaining, awaitingFirstReading: sample.used == nil,
                                 isLiveReading: sample.live, pace: sample.live ? pace : nil)
        var sampleTuning = tuning
        sampleTuning.showPaceTick = true
        return MenuBarMeterGlyph(meter: meter, tuning: sampleTuning, size: size)
    }
}
