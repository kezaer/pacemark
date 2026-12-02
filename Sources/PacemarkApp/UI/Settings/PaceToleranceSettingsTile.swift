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
    /// P3/P4 R13.1 and A1: erases the shared usage history; true once the erase is durable.
    var onForgetHistory: @MainActor () async -> Bool = { true }
    /// S1: a reading was recorded since the last Forget, so the row offers Forget again.
    var hasHistorySinceForget = true
    /// L2: an erase still waiting for the disk; when an automatic retry succeeds the failed
    /// state turns into "History Forgotten".
    var isErasePending = false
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
                .frame(maxWidth: .infinity, alignment: .trailing)
            UsageHistoryRow(onForget: onForgetHistory, hasHistorySinceForget: hasHistorySinceForget,
                            isErasePending: isErasePending)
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
        }
    }

    private func sideColor(_ title: String, band: PaceColors.Band, side: String) -> some View {
        HStack(spacing: PDS.Space.xs) {
            Text(title).font(PDS.Typography.body).accessibilityHidden(true)
            colorWell("\(side), \(title.lowercased()) color", band: band)
        }
    }

    private func colorWell(_ label: String, band: PaceColors.Band, id: String? = nil) -> some View {
        ColorPicker(label, selection: selection(for: band), supportsOpacity: false)
            .labelsHidden()
            .accessibilityIdentifier("general.paceColor.\(id ?? band.rawValue)")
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
            .fixedSize(horizontal: true, vertical: false)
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
    @State private var confirming = false

    var body: some View {
        // L2: a failed erase that a later retry completed shows as forgotten.
        let settled = phase == .failed && !isErasePending ? Phase.forgotten : phase
        let shown = settled == .forgotten && hasHistorySinceForget ? .idle : settled
        HStack(spacing: PDS.Space.s) {
            if shown == .failed {
                PDSStatusLine("Couldn’t erase usage history. Pacemark will keep trying.")
            } else {
                PDSHelpText("Usage history is kept on this Mac for two cycles.")
            }
            Spacer(minLength: .zero)
            Button(title(for: shown)) {
                if shown == .failed {
                    eraseHistory()
                } else {
                    confirming = true
                }
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .disabled(shown == .erasing || shown == .forgotten)
            .accessibilityIdentifier("general.forgetHistory")
            .popover(isPresented: $confirming) {
                PDSConfirm("Forget usage history?", message: "All usage history stored on this Mac will be erased.",
                           confirmTitle: "Forget History", cancel: { confirming = false }) {
                    confirming = false
                    eraseHistory()
                }
            }
        }
    }

    private func eraseHistory() {
        phase = .erasing
        Task { phase = await onForget() ? .forgotten : .failed }
    }

    private func title(for phase: Phase) -> String {
        switch phase {
        case .idle: "Forget History…"
        case .erasing: "Forgetting…"
        case .forgotten: "History Forgotten"
        case .failed: "Try Again"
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
            var bands = context
            bands.clip(to: Path(roundedRect: bar, cornerRadius: bar.height / 2))
            for (index, tier) in PaceColors.Band.allCases.enumerated() {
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
