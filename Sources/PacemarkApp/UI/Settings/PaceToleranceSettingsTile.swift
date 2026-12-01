#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct PaceToleranceSettingsTile: View {
    @Binding var tolerance: PaceTolerance
    @Binding var colors: PaceColors
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    /// P3/P4 R13.1 and A1: erases the shared usage history; true once the erase is durable.
    var onForgetHistory: @MainActor () async -> Bool = { true }
    /// S1: a reading was recorded since the last Forget, so the row offers Forget again.
    var hasHistorySinceForget = true
    /// L2: an erase still waiting for the disk; when an automatic retry succeeds the failed
    /// state turns into "History Forgotten".
    var isErasePending = false
    private let scale = Double(PaceTolerance.greenRange.lowerBound)...Double(PaceTolerance.yellowRange.upperBound)

    var body: some View {
        SettingsLedgerTile("Pace tolerance") {
            limitRow("On pace within", id: "general.paceGreenLimit", range: PaceTolerance.greenRange,
                     points: Binding(get: { tolerance.greenLimit }, set: { tolerance = tolerance.settingGreenLimit($0) }))
            limitRow("Warn up to", id: "general.paceYellowLimit", range: PaceTolerance.yellowRange,
                     points: Binding(get: { tolerance.yellowLimit }, set: { tolerance = tolerance.settingYellowLimit($0) }),
                     help: "Far off pace beyond \(tolerance.yellowLimit) points.")
            PaceToleranceExample(tolerance: $tolerance, paceColors: colors)
            PDSSectionHeader("Colors")
            ForEach(PaceColors.Band.allCases, id: \.self) { band in
                SettingsLedgerControlRow(title: band.title) {
                    ColorPicker("\(band.title) color", selection: selection(for: band), supportsOpacity: false)
                        .labelsHidden()
                        .accessibilityIdentifier("general.paceColor.\(band.rawValue)")
                }
            }
            Button("Reset Colors") { colors = .default }
                .buttonStyle(SetupChipButtonStyle(size: .small))
                .disabled(colors == .default)
                .accessibilityIdentifier("general.restorePaceColors")
                .frame(maxWidth: .infinity, alignment: .trailing)
            UsageHistoryRow(onForget: onForgetHistory, hasHistorySinceForget: hasHistorySinceForget,
                            isErasePending: isErasePending)
        }
    }

    private func selection(for band: PaceColors.Band) -> Binding<Color> {
        Binding {
            let fill = colors.fill(for: band, dark: scheme == .dark, increasedContrast: contrast == .increased)
            return Color(nsColor: fill.menuBarColor)
        } set: { selection in
            guard let rgb = NSColor(selection).usingColorSpace(.sRGB),
                  let swatch = PaceColors.Swatch(rgb: .init(red: rgb.redComponent, green: rgb.greenComponent,
                                                           blue: rgb.blueComponent)) else { return }
            colors[band] = swatch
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

/// P3/P4 §1, R13.1 and fix round 1 (A1, S1): the one visible part of the usage history. The
/// sentence says where the history lives and how long; the action erases it and reports
/// success only once the erase is on disk. A failed erase says so and offers to try again
/// (the store also retries on its own). The forgotten state lasts until a new reading is
/// recorded. Laid out like the tolerance example's footer (help text and a small chip) so the
/// sliders keep the card's shared trailing edge and row height.
private struct UsageHistoryRow: View {
    enum Phase { case idle, erasing, forgotten, failed }

    let onForget: @MainActor () async -> Bool
    let hasHistorySinceForget: Bool
    let isErasePending: Bool
    @State private var phase = Phase.idle

    var body: some View {
        // L2: a failed erase that a later retry completed shows as forgotten.
        let settled = phase == .failed && !isErasePending ? Phase.forgotten : phase
        let shown = settled == .forgotten && hasHistorySinceForget ? .idle : settled
        HStack(spacing: PDS.Space.s) {
            PDSHelpText(shown == .failed
                ? "Couldn’t erase usage history. Pacemark will keep trying."
                : "Usage history is kept on this Mac for two cycles.")
            Spacer(minLength: 0)
            Button(title(for: shown)) {
                phase = .erasing
                Task { phase = await onForget() ? .forgotten : .failed }
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .disabled(shown == .erasing || shown == .forgotten)
            .accessibilityIdentifier("general.forgetHistory")
        }
    }

    private func title(for phase: Phase) -> String {
        switch phase {
        case .idle: "Forget History"
        case .erasing: "Forgetting…"
        case .forgotten: "History Forgotten"
        case .failed: "Try Again"
        }
    }
}

private struct PaceToleranceExample: View {
    @Binding var tolerance: PaceTolerance
    let paceColors: PaceColors

    var body: some View {
        let greenStart = 50 - tolerance.greenLimit
        let greenEnd = 50 + tolerance.greenLimit
        VStack(alignment: .leading, spacing: PDS.Space.xs) {
            PaceToleranceDiagram(tolerance: tolerance, paceColors: paceColors)
            HStack(spacing: PDS.Space.s) {
                PDSHelpText("Halfway through a cycle, \(greenStart)–\(greenEnd)% left is on pace.")
                Spacer(minLength: 0)
                Button("Reset to Default") { tolerance = .default }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .disabled(tolerance == .default)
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
            let tiers: [PaceColors.Band] = [.farOffPace, .offPace, .onPace, .offPace, .farOffPace]
            for (index, tier) in tiers.enumerated() {
                let rect = CGRect(x: seams[index], y: bar.minY, width: seams[index + 1] - seams[index], height: bar.height)
                let color = paceColors.fill(for: tier, dark: scheme == .dark, increasedContrast: contrast == .increased)
                bands.fill(Path(rect), with: .color(Color(nsColor: color.menuBarColor)))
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
