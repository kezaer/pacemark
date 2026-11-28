#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct PaceToleranceSettingsTile: View {
    @Binding var tolerance: PaceTolerance
    /// P3/P4 R13.1: erases the shared usage history (a no-op where the launch keeps none).
    var onForgetHistory: () -> Void = {}
    private let scale = Double(PaceTolerance.greenRange.lowerBound)...Double(PaceTolerance.yellowRange.upperBound)

    var body: some View {
        SettingsLedgerTile("Pace tolerance") {
            limitRow("On pace within", id: "general.paceGreenLimit", range: PaceTolerance.greenRange,
                     points: Binding(get: { tolerance.greenLimit }, set: { tolerance = tolerance.settingGreenLimit($0) }))
            limitRow("Warn up to", id: "general.paceYellowLimit", range: PaceTolerance.yellowRange,
                     points: Binding(get: { tolerance.yellowLimit }, set: { tolerance = tolerance.settingYellowLimit($0) }),
                     help: "Red beyond \(tolerance.yellowLimit) points.")
            PaceToleranceExample(tolerance: $tolerance)
            UsageHistoryRow(onForget: onForgetHistory)
        }
    }

    private func limitRow(
        _ title: String, id: String, range: ClosedRange<Int>, points: Binding<Int>, help: String? = nil
    ) -> some View {
        let value = points.wrappedValue
        let spokenValue = value == 1 ? "1 point" : "\(value) points"
        return PDSRow {
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                Text(title).font(PDS.Typography.body)
                if let help { PDSHelpText(help) }
            }
            .fixedSize(horizontal: true, vertical: false)
        } trailing: {
            HStack(spacing: PDS.Space.s) {
                slider(title, range: range, points: points)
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
                    .frame(width: 160)
                Text("\(PaceTolerance.yellowRange.upperBound) points")
                    .hidden()
                    .fixedSize()
                    .overlay(alignment: .trailing) { Text(spokenValue).fixedSize() }
                    .font(PDS.Typography.body.monospacedDigit())
                    .accessibilityHidden(true)
            }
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

/// P3/P4 §1 and R13.1: the one visible part of the usage history. The sentence says where the
/// history lives and how long; the action erases it at once (`UsageStore.forgetUsageHistory`).
/// Laid out like the tolerance example's footer (help text and a small chip), not as a form
/// row, so the sliders keep the card's shared trailing control edge and row height.
private struct UsageHistoryRow: View {
    let onForget: () -> Void
    @State private var forgotten = false

    var body: some View {
        HStack(spacing: PDS.Space.s) {
            PDSHelpText("Usage history is kept on this Mac for two cycles.")
            Spacer(minLength: 0)
            Button(forgotten ? "History Forgotten" : "Forget History") {
                onForget()
                forgotten = true
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .disabled(forgotten)
            .accessibilityIdentifier("general.forgetHistory")
        }
        .padding(.vertical, PDS.Space.s)
    }
}

private struct PaceToleranceExample: View {
    @Binding var tolerance: PaceTolerance

    var body: some View {
        let greenStart = 50 - tolerance.greenLimit
        let greenEnd = 50 + tolerance.greenLimit
        VStack(alignment: .leading, spacing: PDS.Space.xs) {
            PaceToleranceDiagram(tolerance: tolerance)
            HStack(spacing: PDS.Space.s) {
                PDSHelpText("Halfway through a window, green marks \(greenStart)% to \(greenEnd)% left.")
                Spacer(minLength: 0)
                Button("Reset to default") { tolerance = .default }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .disabled(tolerance == .default)
                    .accessibilityIdentifier("general.resetPaceTolerance")
            }
        }
    }
}

struct PaceToleranceDiagram: View {
    let tolerance: PaceTolerance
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
            Edge(percent: 50 - tolerance.yellowLimit, isAbove: false),
            Edge(percent: 50 - tolerance.greenLimit, isAbove: true),
            Edge(percent: 50 + tolerance.greenLimit, isAbove: true),
            Edge(percent: 50 + tolerance.yellowLimit, isAbove: false),
        ]
    }

    var body: some View {
        Canvas { context, size in
            let bar = CGRect(x: 0, y: Self.labelHeight + Self.leaderHeight, width: size.width, height: Self.barHeight)
            let seams = [bar.minX] + edges.map { $0.seamX(width: bar.width) } + [bar.maxX]
            var bands = context
            bands.clip(to: Path(roundedRect: bar, cornerRadius: bar.height / 2))
            let severities: [UsageSeverity] = [.critical, .low, .healthy, .low, .critical]
            for (index, severity) in severities.enumerated() {
                let rect = CGRect(x: seams[index], y: bar.minY, width: seams[index + 1] - seams[index], height: bar.height)
                bands.fill(Path(rect), with: .color(ProviderStyle.severityFill(
                    for: severity, scheme: scheme, increasedContrast: contrast == .increased
                )))
            }

            let pinWidth = PDS.Metrics.dividerSlot
            let tick = CGRect(x: bar.midX - pinWidth / 2, y: bar.minY - pinWidth,
                              width: pinWidth, height: bar.height + 2 * pinWidth)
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
                context.stroke(leader, with: .color(PDS.Ink.inkTertiary), lineWidth: pinWidth / 2)
                context.draw(label, at: CGPoint(x: labelX, y: labelY), anchor: edge.isAbove ? .bottom : .top)
            }
        }
        .frame(height: Self.height)
        .accessibilityHidden(true)
    }
}
