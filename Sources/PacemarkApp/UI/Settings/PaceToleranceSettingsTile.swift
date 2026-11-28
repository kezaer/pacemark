#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct PaceToleranceSettingsTile: View {
    @Binding var tolerance: PaceTolerance

    var body: some View {
        SettingsLedgerTile("Pace tolerance") {
            limitRow("On pace within", id: "general.paceGreenLimit", range: PaceTolerance.greenRange,
                     points: Binding(get: { tolerance.greenLimit }, set: { tolerance = tolerance.settingGreenLimit($0) }))
            limitRow("Warn up to", id: "general.paceYellowLimit", range: PaceTolerance.yellowRange,
                     points: Binding(get: { tolerance.yellowLimit }, set: { tolerance = tolerance.settingYellowLimit($0) }),
                     help: "Red beyond \(tolerance.yellowLimit) points.")
            PaceToleranceExample(tolerance: $tolerance)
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
                Slider(
                    value: Binding(get: { Double(points.wrappedValue) }, set: { points.wrappedValue = Int($0.rounded()) }),
                    in: Double(range.lowerBound)...Double(range.upperBound), step: 1
                ) { Text(title) }
                .labelsHidden()
                .accessibilityValue(spokenValue)
                .accessibilityIdentifier(id)
                // Keep both tracks aligned and leave space for row labels at the minimum pane width.
                .frame(width: 160)
                Text(spokenValue)
                    .font(PDS.Typography.body.monospacedDigit())
                    .frame(width: 3 * PDS.Space.xl, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PaceToleranceExample: View {
    @Binding var tolerance: PaceTolerance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let greenStart = 50 - tolerance.greenLimit
        let greenEnd = 50 + tolerance.greenLimit
        let edges = [max(0, 50 - tolerance.yellowLimit), greenStart, greenEnd, min(100, 50 + tolerance.yellowLimit)]
        let bounds = [0] + edges + [100]
        let severities: [UsageSeverity] = [.critical, .low, .healthy, .low, .critical]
        VStack(alignment: .leading, spacing: PDS.Space.xs) {
            GeometryReader { geometry in
                ZStack {
                    HStack(spacing: 0) {
                        ForEach(severities.indices, id: \.self) { index in
                            ProviderStyle.severityFill(for: severities[index], scheme: scheme,
                                                       increasedContrast: contrast == .increased)
                                .frame(width: geometry.size.width * CGFloat(bounds[index + 1] - bounds[index]) / 100)
                        }
                    }
                    .frame(height: PDS.Space.s)
                    .clipShape(Capsule())
                    Capsule().fill(PDS.Ink.ink)
                        .frame(width: PDS.Metrics.dividerSlot, height: PDS.Space.m)
                }
                .frame(height: geometry.size.height)
            }
            .frame(height: PDS.Space.m)
            .accessibilityHidden(true)
            PaceEdgeLabels(edges: edges) {
                ForEach(edges, id: \.self) { edge in
                    Text("\(edge)%").font(PDS.Typography.numberSmall).foregroundStyle(PDS.Ink.inkSecondary)
                }
            }
            .accessibilityHidden(true)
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

/// Keeps the labels aligned to their edges, using a second line when nearby edges crowd together.
private struct PaceEdgeLabels: Layout {
    let edges: [Int]

    private func positions(width: CGFloat, sizes: [CGSize]) -> (centres: [CGFloat], stagger: Bool) {
        let centres = zip(edges, sizes).map { edge, size in
            max(size.width / 2, min(width - size.width / 2, width * CGFloat(edge) / 100))
        }
        let stagger = centres.indices.dropFirst().contains { index in
            centres[index] - centres[index - 1] < (sizes[index].width + sizes[index - 1].width) / 2 + PDS.Space.xs
        }
        return (centres, stagger)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let height = sizes.map(\.height).max() ?? 0
        let stagger = positions(width: width, sizes: sizes).stagger
        return CGSize(width: width, height: stagger ? 2 * height : height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let (centres, stagger) = positions(width: bounds.width, sizes: sizes)
        for index in subviews.indices {
            var x = bounds.minX + centres[index]
            var y = bounds.minY
            if stagger {
                let clearance = (sizes[index].width + PDS.Space.xs) / 2
                x = index < 2 ? min(x, bounds.midX - clearance) : max(x, bounds.midX + clearance)
                if index == 0 || index == 3 { y += bounds.height / 2 }
            }
            subviews[index].place(at: CGPoint(x: x, y: y), anchor: .top, proposal: ProposedViewSize(sizes[index]))
        }
    }
}
